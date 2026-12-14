import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// A language server a rename can ask.
struct ReferenceServer {
    /// Where its session comes from.
    enum Source {
        case running(any LanguageServerSession)
        /// Not running yet: it starts with the question, which needs the file's first line.
        case cold(firstLine: String)
        /// Not running, and no request may start it: it crashed too often, or its restart waits out a pause.
        case heldBack
    }

    /// Short name: `pyright`.
    var name: String
    var source: Source
}

/// Whom a rename can ask about its references.
enum ReferenceServers {
    /// Nobody, and the words that say why under the form's box.
    case unavailable(String)
    case servers([ReferenceServer])
}

/// A server's edit for a rename, and what the server knew when it was asked.
struct ReferenceEdit {
    var edit: WorkspaceEdit
    var askedAt: Date
    /// The text each open tab sent the server, by tab.
    var sent: [UUID: String]
    var encoding: PositionEncoding
}

/// How a server's question about a rename ended.
enum ReferenceAnswer {
    case edit(ReferenceEdit)
    /// It started and has no filter for what is renamed.
    case cannot
    case notStarted
    /// It failed or refused to answer before the time was up.
    case failed
}

/// A server asked about a rename, as it stood when the wait ended.
struct AskedServer {
    var name: String
    var session: (any LanguageServerSession)?
    /// `nil` when the time ran out.
    var answer: ReferenceAnswer?

    var edit: ReferenceEdit? {
        if case .edit(let edit) = answer { edit } else { nil }
    }

    /// Why it has no part in the outcome.
    var note: String? {
        switch answer {
        case nil: "\(name) did not answer in 5 s"
        case .edit: nil
        case .cannot: FilesStore.cannotUpdate(name)
        case .notStarted: "\(name) did not start"
        case .failed: "\(name) did not answer"
        }
    }
}

/// One server's question while it runs; the wait takes what it has so far when the time is up.
private final class ServerQuestion {
    let server: ReferenceServer
    var session: (any LanguageServerSession)?
    var answer: ReferenceAnswer?

    init(_ server: ReferenceServer) {
        self.server = server
    }
}

/// A server's edit with its paths found in the copy, ready to apply in order.
struct PreparedEdit {
    /// A file the server wants moved, by paths in the copy.
    struct Rename {
        var from: String
        var to: String
        var overwrite: Bool
        var ignoreIfExists: Bool

        /// True when one holds the other, in any case as the Mac's disk goes: neither can replace the other.
        var overlaps: Bool {
            let source = from.lowercased()
            let target = to.lowercased()
            return source.hasPrefix(target + "/") || target.hasPrefix(source + "/")
        }
    }

    /// One step of the edit.
    enum Step {
        case text(path: String, edits: [LSPTextEdit])
        case rename(Rename)
        /// A step that is not applied, the file it is about and why.
        case refused(file: String, reason: String)
    }

    var steps: [Step]
    var askedAt: Date
    var sent: [UUID: String]
    var encoding: PositionEncoding
}

/// What the steps of one server's edit left for its later steps.
struct EditProgress {
    /// The text the server knows of each tab, its own earlier steps counted.
    var known: [UUID: String]
    /// The closed files its earlier steps wrote: their dates say nothing about anyone else's change.
    var written = Set<String>()
}

/// What became of a rename's references.
struct ReferenceUpdates {
    /// A file a server's edit could not reach.
    struct Failure {
        var file: String
        var reason: String
    }

    /// The failures named at most: a server that touches hundreds of files must not fill the window.
    static let shownFailures = 5

    var references = 0
    var files = Set<String>()
    var failures: [Failure] = []
    /// Why a server had no part in it, a line each.
    var notes: [String]

    mutating func applied(_ edits: Int, in file: String) {
        references += edits
        files.insert(file)
    }

    mutating func failed(_ file: String, _ reason: String) {
        guard !failures.contains(where: { $0.file == file }) else { return }
        failures.append(Failure(file: file, reason: reason))
    }

    /// What to tell the user; `nil` when there is nothing to tell.
    func outcome(of plan: RenamePlan) -> FileRenameOutcome? {
        let text = "\(plan.oldName) → \(plan.newName)"
        let notUpdated = "Renamed \(plan.oldName), references not updated"
        let refs = ReviewNaming.plural(references, "reference", "references")
        let updated = "Updated \(refs) in \(ReviewNaming.plural(files.count, "file", "files"))"
        let note = notes.isEmpty ? nil : notes.joined(separator: "\n")
        if !failures.isEmpty {
            let failed = ReviewNaming.plural(failures.count, "file", "files") + " failed"
            let title = references > 0 ? "\(updated), \(failed)" : notUpdated
            return FileRenameOutcome(tone: .error, title: title, text: text, note: note, alert: alert)
        }
        if !notes.isEmpty {
            return FileRenameOutcome(
                tone: .waiting,
                title: references > 0 ? updated : notUpdated,
                text: text,
                note: note
            )
        }
        return references > 0 ? FileRenameOutcome(tone: .done, title: updated, text: text) : nil
    }

    /// The failures as red lines: `tests/test_conn.py: changed on disk`; when nothing went through, one that
    /// says so comes first.
    private var alert: String {
        var lines = failures.prefix(Self.shownFailures).map { "\($0.file): \($0.reason)" }
        if failures.count > Self.shownFailures { lines.append("and \(failures.count - Self.shownFailures) more") }
        guard references == 0 else { return lines.joined(separator: "\n") }
        if failures.count == 1, let only = failures.first {
            return "Could not apply the edits: \(only.file) \(only.reason)"
        }
        return (["Could not apply the edits:"] + lines).joined(separator: "\n")
    }
}

/// Why a rename's edit did not reach a file, after its name.
private enum EditRefusal {
    static let changedOnDisk = "changed on disk"
    static let changedInTab = "changed in its tab"
    static let inConflict = "has a conflict to resolve"
    static let notText = "could not be read"
    static let notOnDisk = "is not on disk"
    static let outside = "is outside this copy"
    static let doesNotFit = "does not match the server's edits"
    static let taken = "already exists"
}

/// The references of a rename: which language servers to ask, their answers within the time, their edits.
extension FilesStore {
    /// The longest a rename waits for its servers, a start included.
    static let referencesBudget = Duration.seconds(5)
    /// How long the wait runs before the form says `Updating references…`; a quick answer shows nothing.
    static let updatingReferencesDelay = Duration.milliseconds(300)
    /// How often a server still indexing is looked at again: it answers incompletely until it is ready.
    static let readinessCheck = Duration.milliseconds(50)
    static let serversNotStarted = "Language servers are not started for this project"

    static func cannotUpdate(_ name: String) -> String {
        "\(name) cannot update references on rename"
    }

    // MARK: - Whom to ask

    /// Finds whom a rename can ask, before any server starts.
    ///
    /// A file's own server is asked, which starts if it does not run. A folder has no server of its own: the
    /// running servers of the copy's tabs are asked, and none starts. What a server that still has to start can
    /// do is known only after the start.
    func referenceServers(of plan: RenamePlan) async -> ReferenceServers {
        guard serversAllowed else { return .unavailable(Self.serversNotStarted) }
        if plan.isFolder { return await referenceServers(ofFolder: plan) }
        let firstLine = await firstLine(of: plan)
        let availability = await servers.availability(forFile: plan.oldPath, in: plan.serverCopy, firstLine: firstLine)
        guard case .available(let language, let executable) = availability else {
            return .unavailable("No language server for this file")
        }
        let name = nameServer(executable, of: language)
        guard
            let session = await servers.runningSession(
                forFile: plan.oldPath,
                in: plan.serverCopy,
                firstLine: firstLine
            )
        else {
            let language = await servers.language(forFile: plan.oldPath, firstLine: firstLine)
            let source: ReferenceServer.Source =
                isHeldBack(language, of: plan) ? .heldBack : .cold(firstLine: firstLine)
            return .servers([ReferenceServer(name: name, source: source)])
        }
        guard await Self.wantsQuestion(session, about: plan) else { return .unavailable(Self.cannotUpdate(name)) }
        return .servers([ReferenceServer(name: name, source: .running(session))])
    }

    /// Whether a tab of the copy shows that no request may start the server of `language` over what is renamed:
    /// only the user's click on the status starts one that crashed too often, and no request cuts a restart's
    /// pause short.
    private func isHeldBack(_ language: String?, of plan: RenamePlan) -> Bool {
        tabs.contains { document in
            guard document.copy == plan.copy, let key = document.server?.key, key.language == language,
                plan.oldPath.hasPrefix(key.root.hasSuffix("/") ? key.root : key.root + "/")
            else { return false }
            if case .crashedRepeatedly = document.languageStatus { return true }
            return serverRestarts[key] != nil
        }
    }

    private func referenceServers(ofFolder plan: RenamePlan) async -> ReferenceServers {
        let running = await runningTabServers(in: plan.copy)
        guard !running.isEmpty else { return .unavailable("No running language server for this folder") }
        var able: [ReferenceServer] = []
        for server in running where await Self.wantsQuestion(server.session, about: plan) {
            able.append(ReferenceServer(name: server.name, source: .running(server.session)))
        }
        guard able.isEmpty else { return .servers(able) }
        return .unavailable(Self.cannotUpdate(running.map(\.name).joined(separator: ", ")))
    }

    private static func wantsQuestion(_ session: any LanguageServerSession, about plan: RenamePlan) async -> Bool {
        await session.capabilities().willRenameFilters.contains {
            $0.matches(path: plan.oldPath, isFolder: plan.isFolder)
        }
    }

    // MARK: - Asking

    /// Asks the servers together and waits for them within ``referencesBudget``.
    ///
    /// Cancelling the calling task, as Esc does, stops the wait and sends the questions' cancels. Revoke ends the
    /// wait too, through ``renameWait``. A start goes on either way.
    ///
    /// - Returns: The servers as they stood when the wait ended.
    func ask(_ servers: [ReferenceServer], about plan: RenamePlan, form: FileNameForm) async -> [AskedServer] {
        let pause = filesServices.waitDuringRename
        let indicator = Task { [weak form] in
            await pause(Self.updatingReferencesDelay)
            guard !Task.isCancelled else { return }
            form?.showsUpdatingReferences = true
        }
        let questions = servers.map(ServerQuestion.init)
        let (ends, end) = AsyncStream.makeStream(of: Void.self)
        renameWait = end
        let workers = questions.map { question in
            Task { [weak self] in
                guard let self else { return }
                question.answer = await self.answer(of: question, about: plan)
                end.yield()
            }
        }
        let budget = Task {
            await pause(Self.referencesBudget)
            end.finish()
        }
        var left = questions.count
        for await _ in ends {
            left -= 1
            if left == 0 { break }
        }
        indicator.cancel()
        budget.cancel()
        workers.forEach { $0.cancel() }
        renameWait = nil
        return questions.map { AskedServer(name: $0.server.name, session: $0.session, answer: $0.answer) }
    }

    private func answer(of question: ServerQuestion, about plan: RenamePlan) async -> ReferenceAnswer {
        let session: any LanguageServerSession
        switch question.server.source {
        case .running(let running):
            session = running
        case .heldBack:
            return .notStarted
        case .cold(let firstLine):
            // Re-check after await: Revoke may have come since the servers were picked.
            guard serversAllowed else { return .notStarted }
            let servers = servers
            let path = plan.oldPath
            let copy = plan.serverCopy
            // A task of its own, not cancelled with the wait: the pool stops a start cancelled halfway, and the
            // next rename finds the server running.
            let start = Task { try await servers.session(forFile: path, in: copy, firstLine: firstLine) }
            do {
                session = try await start.value
            } catch {
                return .notStarted
            }
            // Re-check after await: the pool may have started this one after Revoke's stop, so it stops again.
            guard serversAllowed else {
                await servers.stopAll()
                return .notStarted
            }
        }
        question.session = session
        guard await Self.wantsQuestion(session, about: plan) else { return .cannot }
        // Asked while it indexes, a server misses what it has not read yet.
        guard await isReady(session) else { return .failed }
        await servers.markUsed(session.key)
        do {
            let sent = try await synchronizeTabs(of: session)
            try Task.checkCancellation()
            let askedAt = Date.now
            let edit = try await session.willRenameFiles([plan.rename])
            let encoding = await session.capabilities().positionEncoding
            return .edit(ReferenceEdit(edit: edit, askedAt: askedAt, sent: sent, encoding: encoding))
        } catch {
            return .failed
        }
    }

    /// Waits until a server is ready; false when it failed or the wait was cancelled.
    private func isReady(_ session: any LanguageServerSession) async -> Bool {
        while !Task.isCancelled {
            switch await session.state() {
            case .ready: return true
            case .failed, .notInstalled: return false
            case .starting, .indexing: try? await Task.sleep(for: Self.readinessCheck)
            }
        }
        return false
    }

    /// Sends a session the open text of its tabs, the first tab of a file for that file.
    ///
    /// - Returns: The text sent, by tab.
    private func synchronizeTabs(of session: any LanguageServerSession) async throws -> [UUID: String] {
        var sent: [UUID: String] = [:]
        var paths = Set<String>()
        for document in tabs {
            // The wait is over: the rename may have closed these paths on the server already.
            try Task.checkCancellation()
            guard let server = document.server, server.key == session.key, server.session.serial == session.serial,
                document.content == .text
            else { continue }
            let path = Self.serverPath(of: document)
            guard paths.insert(path).inserted else { continue }
            document.syncTask?.cancel()
            let text = document.buffer
            sent[document.id] = text
            try await session.synchronize(path: path, text: text)
        }
        return sent
    }

    // MARK: - Preparing the edits

    /// Finds the paths of a server's edit in the copy, new names in place of the renamed ones.
    ///
    /// A path counts by where its links lead, so a link out of the copy, such as a copy's `.claude`, is refused.
    func prepared(_ answer: ReferenceEdit, of plan: RenamePlan) -> PreparedEdit {
        // Its folder goes by where links lead, itself by its name: a link that is renamed stays a link to the same
        // file, whose edits stay that file's. A folder at the copy's root is no place inside the copy.
        let folder = (plan.oldPath as NSString).deletingLastPathComponent
        let parent = locate(URL(filePath: normalizedAsFarAsItExists(folder)))
        let old = parent.map { $0.path + "/" + plan.oldName } ?? plan.path
        let place = { [self] (uri: DocumentURI) -> String? in
            guard let path = uri.path else { return nil }
            let found = locate(URL(filePath: normalizedAsFarAsItExists(path)))
            guard let found, found.copy == plan.copy else { return nil }
            if found.path == old { return plan.target }
            return found.path.hasPrefix(old + "/") ? plan.target + found.path.dropFirst(old.count) : found.path
        }
        let steps = answer.edit.changes.map { change -> PreparedEdit.Step in
            switch change {
            case .text(let uri, let edits):
                guard let path = place(uri) else {
                    return .refused(file: Self.shownName(of: uri, in: plan.copy), reason: EditRefusal.outside)
                }
                return .text(path: path, edits: edits)
            case .rename(let rename, let overwrite, let ignoreIfExists):
                guard let from = place(rename.oldUri) else {
                    return .refused(file: Self.shownName(of: rename.oldUri, in: plan.copy), reason: EditRefusal.outside)
                }
                guard let to = place(rename.newUri) else {
                    return .refused(file: Self.shownName(of: rename.newUri, in: plan.copy), reason: EditRefusal.outside)
                }
                return .rename(
                    PreparedEdit.Rename(from: from, to: to, overwrite: overwrite, ignoreIfExists: ignoreIfExists)
                )
            case .unsupported(let kind, let uri):
                let file = uri.map { Self.shownName(of: $0, in: plan.copy) } ?? "A file"
                let reason =
                    kind == "edit" ? "has edits that could not be read" : "needs a \(kind), which is not supported"
                return .refused(file: file, reason: reason)
            }
        }
        return PreparedEdit(steps: steps, askedAt: answer.askedAt, sent: answer.sent, encoding: answer.encoding)
    }

    /// A path with its links resolved as far as it exists.
    ///
    /// ``normalized(_:onThisMac:)`` leaves a path that does not exist yet as written, links and all. A server's path is
    /// only spelled plainly: this Mac cannot see its links.
    func normalizedAsFarAsItExists(_ path: String) -> String {
        guard !isServerPlace else { return normalized(path) }
        return path.split(separator: "/").reduce("") { Self.normalized($0 + "/" + $1, onThisMac: true) }
    }

    /// A URI's path relative to the copy where it reads so, for the words of a notice.
    private static func shownName(of uri: DocumentURI, in copy: URL) -> String {
        guard let path = uri.path else { return uri.rawValue }
        let root = copy.path(percentEncoded: false)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    // MARK: - Applying the edits

    /// Applies the servers' edits in order, each server's steps as it listed them.
    func applyEdits(
        _ edits: [PreparedEdit],
        of plan: RenamePlan,
        moves: inout RenameMoves,
        updates: inout ReferenceUpdates
    ) async {
        for edit in edits {
            var progress = EditProgress(known: edit.sent)
            for step in edit.steps {
                switch step {
                case .refused(let file, let reason):
                    updates.failed(file, reason)
                case .text(let path, let changes):
                    let refusal = await applyText(changes, to: path, of: edit, in: plan.copy, progress: &progress)
                    if let refusal { updates.failed(path, refusal) } else { updates.applied(changes.count, in: path) }
                case .rename(let rename):
                    let refusal = await applyRename(rename, in: plan.copy, moves: &moves)
                    if let refusal { updates.failed(refusal.file, refusal.reason) }
                }
            }
        }
    }

    /// Applies one document's replacements.
    ///
    /// - Returns: Why nothing was applied; `nil` when it was.
    private func applyText(
        _ changes: [LSPTextEdit],
        to path: String,
        of edit: PreparedEdit,
        in copy: URL,
        progress: inout EditProgress
    ) async -> String? {
        // The editor's text and a file read for it have line feeds only.
        let changes = changes.map { change in
            var change = change
            change.newText = change.newText.replacingOccurrences(of: "\r\n", with: "\n")
            return change
        }
        guard let document = tabs.first(where: { $0.copy == copy && $0.path == path }) else {
            return await applyText(changes, toClosed: path, of: edit, in: copy, written: &progress.written)
        }
        guard document.content == .text else { return EditRefusal.notText }
        guard document.conflict == nil, document.diskMerge == nil else { return EditRefusal.inConflict }
        let base = progress.known[document.id] ?? document.savedText
        guard document.buffer.utf8.elementsEqual(base.utf8) else { return EditRefusal.changedInTab }
        guard let text = try? TextEditApplication.apply(changes, to: base, encoding: edit.encoding) else {
            return EditRefusal.doesNotFit
        }
        progress.known[document.id] = text
        await take(text, in: document)
        return nil
    }

    /// Puts a server's text in a tab as the user's own change, one undo step, on its way to disk as any edit.
    private func take(_ text: String, in document: EditorDocument) async {
        document.saveTask?.cancel()
        moveDiagnostics(of: document, to: text)
        document.replace(with: text, undoable: true)
        countConflicts(in: document)
        document.isDirty = text != document.savedText
        if document.isDirty, document.saveState == .saved { document.saveState = .unsaved }
        textChanged(document, startingServer: false)
        bufferChanged(document)
        if document.isDirty, autosaves { await save(document) }
    }

    private func applyText(
        _ changes: [LSPTextEdit],
        toClosed path: String,
        of edit: PreparedEdit,
        in copy: URL,
        written: inout Set<String>
    ) async -> String? {
        let file = copy.appending(path: path)
        let files = filesServices.files
        do {
            // The date catches a change since the question; the snapshot one since the read below.
            if !written.contains(path), let date = try await files.modificationDate(of: file), date > edit.askedAt {
                return EditRefusal.changedOnDisk
            }
            let snapshot = try await files.snapshot(file, readingAtMost: TextFormat.maximumBytes)
            switch Self.version(of: snapshot, name: file.lastPathComponent) {
            case .missing:
                return EditRefusal.notOnDisk
            case .unreadable:
                return EditRefusal.notText
            case .text(let text, let format):
                guard let changed = try? TextEditApplication.apply(changes, to: text, encoding: edit.encoding) else {
                    return EditRefusal.doesNotFit
                }
                let encoded = format.encode(changed, previous: text)
                guard case .written = try await files.write(encoded.data, to: file, ifUnchangedFrom: snapshot) else {
                    return EditRefusal.changedOnDisk
                }
                written.insert(path)
                return nil
            }
        } catch {
            return "could not be written: \(Self.describe(error))"
        }
    }

    /// Carries out a server's rename step the way a rename of the user moves the file.
    ///
    /// - Returns: The file and why it did not move; `nil` when it did, or stayed as the server allowed.
    private func applyRename(
        _ rename: PreparedEdit.Rename,
        in copy: URL,
        moves: inout RenameMoves
    ) async -> (file: String, reason: String)? {
        do {
            let isFolder = try await self.isFolder(rename.from, in: copy)
            do {
                try await moveItem(rename.from, to: rename.to, isFolder: isFolder, in: copy, moves: &moves)
            } catch ProjectFilesError.alreadyExists where rename.overwrite {
                // The Trash would take the source with its folder, or a part of the source away from it.
                guard !rename.overlaps else { return (rename.to, EditRefusal.taken) }
                try await filesServices.files.trash(copy.appending(path: rename.to))
                try await moveItem(rename.from, to: rename.to, isFolder: isFolder, in: copy, moves: &moves)
            }
            return nil
        } catch ProjectFilesError.alreadyExists {
            return rename.ignoreIfExists ? nil : (rename.to, EditRefusal.taken)
        } catch {
            return (rename.from, "could not be renamed: \(Self.describe(error))")
        }
    }
}
