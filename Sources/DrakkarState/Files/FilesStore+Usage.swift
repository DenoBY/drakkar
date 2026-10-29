import DrakkarCore
import DrakkarServices
import Foundation

extension FilesStore {
    /// Pause after an edit before the server is asked which members the project uses.
    static let usageDelay = Duration.seconds(1)
    /// Pause after scrolling: the answers for lines seen before are kept.
    static let scrollUsageDelay = Duration.milliseconds(250)

    /// Notes the lines an editor shows; the declarations on them are asked about after a pause.
    package func editorShows(_ document: EditorDocument, lines: ClosedRange<Int>) {
        guard document.visibleLines != lines else { return }
        document.visibleLines = lines
        lookForUnusedMembers(in: document, after: Self.scrollUsageDelay)
    }

    /// Asks again, after `delay`, which members of the file's visible lines the project uses; a
    /// look still pending or under way is cancelled.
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
            document.usage = [:]
            lookForUnusedMembers(in: document, after: Self.scrollUsageDelay)
        }
    }

    /// Forgets the unused members of a file whose server went away.
    func forgetUnusedMembers(of document: EditorDocument) {
        document.usageTask?.cancel()
        document.usage = [:]
        if !document.unusedMembers.isEmpty { document.unusedMembers = [] }
    }

    /// Asks the file's ready server about the declarations on the visible lines it has no answer
    /// for, and marks the ones nothing in the project uses.
    ///
    /// Nothing is marked before the server answers, nothing while it indexes, and nothing by a
    /// server without the index it finds references in: references from a half-read project would
    /// fade members that are used.
    private func findUnusedMembers(of document: EditorDocument) async {
        guard case .ready = document.languageStatus, let lines = document.visibleLines,
            document.server?.findsProjectReferences == true,
            let language = document.language, ProjectUsage.supports(language),
            let server = await runningServer(of: document), server.capabilities.hasReferences,
            server.capabilities.hasDocumentSymbol
        else { return }
        let path = Self.serverPath(of: document)
        do {
            try await server.session.synchronize(path: path, text: document.buffer)
            guard let found = try await server.session.memberDeclarations(path: path) else { return }
            for declaration in found.declarations where declaration.verdict == .check {
                guard lines.contains(declaration.start.line), document.usage[declaration.key] == nil else { continue }
                // Re-check after each await: an edit makes the answers so far stale, and another
                // server may serve the file now.
                guard isCurrent(found, of: document, on: server) else { return }
                let used = try await isUsed(declaration, path: path, on: server)
                guard isCurrent(found, of: document, on: server) else { return }
                document.usage[declaration.key] = used
            }
            guard isCurrent(found, of: document, on: server) else { return }
            let marks = Self.unusedMembers(found.declarations, usage: document.usage)
            if marks != document.unusedMembers { document.unusedMembers = marks }
        } catch is CancellationError {
            return
        } catch {
            Self.log.debug("Uses from \(server.name, privacy: .public) failed: \(String(describing: error))")
        }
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
