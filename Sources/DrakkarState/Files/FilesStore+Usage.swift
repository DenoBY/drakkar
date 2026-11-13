import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

extension FilesStore {
    /// Pause after an edit before the server is asked which members the project uses.
    static let usageDelay = Duration.seconds(1)
    /// Pause after scrolling: the answers for lines seen before are kept.
    static let scrollUsageDelay = Duration.milliseconds(250)
    /// Reference requests one look keeps in flight: enough that the server never waits for the next
    /// one, few enough that a completion asked meanwhile queues behind no more than these.
    static let usageRequestLimit = 4

    /// Notes the lines an editor shows; the declarations on them are asked about first.
    package func editorShows(_ document: EditorDocument, lines: ClosedRange<Int>) {
        guard document.visibleLines != lines else { return }
        document.visibleLines = lines
        // A look under way picks its next declarations by the lines shown now.
        guard !document.isLookingForUnusedMembers else { return }
        lookForUnusedMembers(in: document, after: Self.scrollUsageDelay)
    }

    /// Asks again, after `delay`, which members of the file the project uses; a look still pending
    /// or under way is cancelled.
    func lookForUnusedMembers(in document: EditorDocument, after delay: Duration = .zero) {
        guard document.server != nil else { return }
        document.usageTask?.cancel()
        document.usageTask = Task { [weak self, weak document] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let document else { return }
            await self.findUnusedMembers(of: document)
        }
    }

    /// Forgets every answer and asks again after code changed on disk: an agent's edit may add or
    /// remove a use anywhere.
    ///
    /// Only files of a language whose members are checked count: a build's output or a change in
    /// `.git` asks nothing again.
    func projectFilesChanged(_ events: [FileEvent]) {
        guard tabs.contains(where: { $0.server != nil }) else { return }
        let code = events.contains { event in
            if event.flags.contains(.mustRescan) { return true }
            guard !event.flags.contains(.isDirectory), !event.path.split(separator: "/").contains(".git"),
                let language = SyntaxLanguage.forPath(event.path)
            else { return false }
            return ProjectUsage.supports(language)
        }
        if code { projectFileSaved() }
    }

    /// Forgets every answer of the project's files after a save, which may add or remove a use
    /// anywhere, and asks again.
    func projectFileSaved() {
        for document in tabs where document.server != nil {
            document.outdateUsage()
            lookForUnusedMembers(in: document, after: Self.scrollUsageDelay)
        }
    }

    /// Forgets the unused members of a file whose server went away.
    func forgetUnusedMembers(of document: EditorDocument) {
        document.usageTask?.cancel()
        document.usage = [:]
        document.freshUsage = []
        document.editedWords = []
        document.rechecksAllUsage = false
        if !document.unusedMembers.isEmpty { document.unusedMembers = [] }
    }

    /// Asks the file's ready server about its declarations without a current answer, and marks the
    /// ones nothing in the project uses.
    ///
    /// The declarations on screen go first, then the nearest ones off screen that have no answer or
    /// whose answer the file's own edits may have changed, so a scroll finds their marks ready.
    /// Until a declaration is answered again, its last answer marks it; one never answered is not
    /// marked.
    ///
    /// Nothing is marked before the server answers, nothing while it indexes, and nothing by a
    /// server without the index it finds references in: references from a half-read project would
    /// fade members that are used.
    private func findUnusedMembers(of document: EditorDocument) async {
        guard case .ready = document.languageStatus, document.visibleLines != nil,
            document.server?.findsProjectReferences == true,
            let language = document.language, ProjectUsage.supports(language),
            let server = await runningServer(of: document), server.capabilities.hasReferences,
            server.capabilities.hasDocumentSymbol
        else { return }
        let look = document.usageLooks.start()
        document.isLookingForUnusedMembers = true
        defer { if document.usageLooks.isNewest(look) { document.isLookingForUnusedMembers = false } }
        let path = Self.serverPath(of: document)
        do {
            try await server.session.synchronize(path: path, text: document.buffer)
            guard let found = try await server.session.memberDeclarations(path: path) else { return }
            // Re-check after each await: an edit makes the answers so far stale, and another
            // server may serve the file now.
            guard isCurrent(found, of: document, on: server) else { return }
            let keys = Set(found.declarations.map(\.key))
            document.usage = document.usage.filter { keys.contains($0.key) }
            showUnusedMembers(found, in: document)
            try await ask(about: found, of: document, on: server, path: path)
        } catch is CancellationError {
            return
        } catch {
            Self.log.debug("Uses from \(server.name, privacy: .public) failed: \(String(describing: error))")
        }
    }

    /// Asks about the declarations ``nextToAsk(_:in:skipping:)`` picks, a few at a time, and marks
    /// each answer as it comes; stops at an edit or a change of server.
    ///
    /// Once none is left to ask, the edits so far count as checked in the same turn as the last answer:
    /// an edit that comes after it then asks only about its own words.
    private func ask(
        about found: MemberDeclarationsResult,
        of document: EditorDocument,
        on server: DocumentServer,
        path: String
    ) async throws {
        try await withThrowingTaskGroup(of: (key: String, used: Bool).self) { group in
            var asking: Set<String> = []
            while true {
                while asking.count < Self.usageRequestLimit,
                    let next = Self.nextToAsk(found.declarations, in: document, skipping: asking)
                {
                    asking.insert(next.key)
                    group.addTask { @Sendable @MainActor [next, path, server] in
                        (next.key, try await self.isUsed(next, path: path, on: server))
                    }
                }
                if asking.isEmpty {
                    document.editedWords = []
                    document.rechecksAllUsage = false
                    return
                }
                guard let answer = try await group.next() else { return }
                guard isCurrent(found, of: document, on: server) else {
                    group.cancelAll()
                    return
                }
                asking.remove(answer.key)
                document.usage[answer.key] = answer.used
                document.freshUsage.insert(answer.key)
                showUnusedMembers(found, in: document)
            }
        }
    }

    /// Picks the declaration to ask about next: the first one on screen, then the nearest one off
    /// screen that has no answer or may have a changed one.
    ///
    /// - Parameters:
    ///   - declarations: The file's declarations.
    ///   - document: The tab whose lines on screen and answers decide.
    ///   - asking: Keys of the declarations being asked about now.
    /// - Returns: That declaration; `nil` when none needs asking.
    static func nextToAsk(
        _ declarations: [MemberDeclaration],
        in document: EditorDocument,
        skipping asking: Set<String>
    ) -> MemberDeclaration? {
        guard let lines = document.visibleLines else { return nil }
        var best: (declaration: MemberDeclaration, distance: Int)?
        for declaration in declarations where declaration.verdict == .check {
            let key = declaration.key
            guard !asking.contains(key), !document.freshUsage.contains(key) else { continue }
            let line = declaration.start.line
            let distance = line < lines.lowerBound ? lines.lowerBound - line : max(0, line - lines.upperBound)
            let due =
                distance == 0 || document.usage[key] == nil || document.rechecksAllUsage
                || document.editedWords.contains(declaration.bareName)
            guard due, distance < best?.distance ?? .max else { continue }
            best = (declaration, distance)
        }
        return best?.declaration
    }

    /// The words of the lines an edit from `old` to `new` took away and wrote.
    static func words(changedFrom old: String, to new: String) -> Set<String> {
        let oldLines = old.split(separator: "\n", omittingEmptySubsequences: false)
        let newLines = new.split(separator: "\n", omittingEmptySubsequences: false)
        let splice = LineSplice(old: oldLines, new: newLines)
        let changed =
            oldLines[splice.start..<splice.start + splice.removed]
            + newLines[splice.start..<splice.start + splice.inserted]
        var words: Set<String> = []
        for line in changed {
            var word = ""
            for scalar in line.unicodeScalars {
                if scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                    word.unicodeScalars.append(scalar)
                } else if !word.isEmpty {
                    words.insert(word)
                    word = ""
                }
            }
            if !word.isEmpty { words.insert(word) }
        }
        return words
    }

    /// Marks the declarations whose last answer found no uses.
    private func showUnusedMembers(_ found: MemberDeclarationsResult, in document: EditorDocument) {
        let marks = Self.unusedMembers(found.declarations, usage: document.usage)
        if marks != document.unusedMembers { document.unusedMembers = marks }
    }

    private func isCurrent(_ found: MemberDeclarationsResult, of document: EditorDocument, on server: DocumentServer)
        -> Bool
    {
        !Task.isCancelled && document.server?.id == server.id && document.buffer == found.text
    }

    /// Whether anything in the project may use `declaration`: references to it, or something it
    /// overrides or implements, which callers reach instead of it.
    private func isUsed(_ declaration: MemberDeclaration, path: String, on server: DocumentServer) async throws
        -> Bool
    {
        if try await !server.session.references(path: path, at: declaration.start).isEmpty { return true }
        guard declaration.mayOverride else { return false }
        // Implementations reach down the hierarchy, not up to what the member overrides, so a
        // member of the same name in another type is asked about too; one neither answer can tell
        // about is not faded on a guess.
        var asked = false
        if declaration.kind == .method,
            let related = try await server.session.implementations(path: path, at: declaration.start)
        {
            asked = true
            let uri = DocumentURI(path: path)
            if related.contains(where: { $0.uri != uri || $0.range.start.line != declaration.start.line }) {
                return true
            }
        }
        if let symbols = try await server.session.workspaceSymbols(matching: declaration.bareName) {
            asked = true
            if symbols.contains(where: { ProjectUsage.mayBeOverridden(by: declaration, symbol: $0) }) { return true }
        }
        return !asked
    }

    /// The marks of the declarations the server found no uses of.
    ///
    /// A server that found no uses of a name the file itself writes elsewhere has not read the
    /// project: that declaration is not marked, and when the server found no uses of anything,
    /// nothing is.
    static func unusedMembers(_ declarations: [MemberDeclaration], usage: [String: Bool]) -> [EditorDiagnostic] {
        let unused = declarations.filter { $0.verdict == .check && usage[$0.key] == false }
        let blind = !usage.values.contains(true) && unused.contains(where: \.isNamedElsewhere)
        guard !blind else { return [] }
        return unused.filter { !$0.isNamedElsewhere }.map { declaration in
            EditorDiagnostic(
                start: declaration.start,
                end: declaration.end,
                severity: .hint,
                tags: [.unnecessary],
                message: declaration.unusedMessage
            )
        }
    }
}
