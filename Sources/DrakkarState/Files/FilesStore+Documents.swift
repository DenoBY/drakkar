import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The file on disk as the editor can take it.
enum DiskVersion: Equatable {
    case text(String, TextFormat)
    case missing
    case unreadable(String)
}

extension DiskSnapshot {
    /// Size of the file in bytes; `nil` when it is not there.
    var size: Int? {
        switch self {
        case .missing: nil
        case .bytes(let data): data.count
        case .tooLarge(let bytes): bytes
        }
    }
}

/// What decides a tab's change base: the file, the commit of its copy, the main checkout's commit
/// for a workspace (the fork point follows it) and whether git knows the file.
struct ChangeBaseCommits: Equatable {
    var path: String
    var head: String
    var mainHead: String?
    var isUntracked: Bool
}

extension FilesStore {
    /// Pause in typing after which unsaved edits go to disk on their own, with no ⌘S.
    static let autosaveDelay = Duration.milliseconds(1200)
    /// Pause that folds a burst of keystrokes into one diff of the buffer.
    static let changesDelay = Duration.milliseconds(30)

    // MARK: - One disk operation at a time

    /// Runs a save or a disk check after the one in flight, so two never interleave: an older
    /// write cannot land after a newer one, and a reload cannot undo a save.
    func serialized(_ document: EditorDocument, _ work: @escaping @MainActor () async -> Void) async {
        await serialized([document], work)
    }

    /// Runs work that needs several documents at rest: after what is in flight in any of them, and before
    /// whatever comes for any of them next.
    func serialized<Value: Sendable>(
        _ documents: [EditorDocument],
        _ work: @escaping @MainActor () async -> Value
    ) async -> Value {
        let previous = documents.compactMap(\.operation)
        let task = Task { @MainActor in
            for operation in previous { await operation.value }
            return await work()
        }
        let done = Task { _ = await task.value }
        for document in documents { document.operation = done }
        return await task.value
    }

    // MARK: - Loading

    func load(_ document: EditorDocument) async {
        switch document.readsAs {
        case .picture:
            await readBytes(document, showing: .picture)
            return
        case .viewer(let kind):
            await readViewed(document, kind: kind)
            return
        case .text:
            break
        }
        let settings = await filesServices.files.editorConfig(for: document.url)
        let snapshot: DiskSnapshot
        do {
            snapshot = try await filesServices.files.snapshot(document.url, readingAtMost: TextFormat.maximumBytes)
        } catch {
            document.content = .unreadable(cannotOpen(document, error))
            return
        }
        document.fileSize = snapshot.size
        switch Self.version(of: snapshot, name: document.name) {
        case .text(let text, var format):
            if settings.asksForOtherCharset {
                Self.log.notice(
                    "A document is asked to be in another charset, but is kept in UTF-8",
                    detail: "\(document.name): \(settings.charset ?? "")"
                )
            }
            format.indentUnit = settings.indentUnit(guessed: format.indentUnit)
            document.editorConfig = settings
            document.format = format
            document.savedText = text
            document.savedSnapshot = snapshot
            document.replace(with: text)
            document.content = .text
            countConflicts(in: document)
        case .missing:
            document.content = .unreadable("\(document.name) is not on disk")
            return
        case .unreadable(let reason):
            document.isBinary = Self.isBinary(snapshot)
            document.content = .unreadable(reason)
            return
        }
        await refreshChanges(document)
        await openLanguageServer(for: document)
    }

    /// Reads the bytes of a file a viewer shows and shows them as `content`.
    ///
    /// That is an image, a PDF, a workbook, a video on a server. A missing, too large or unreadable file gets
    /// words instead.
    func readBytes(_ document: EditorDocument, showing content: EditorDocument.Content) async {
        let snapshot: DiskSnapshot
        do {
            snapshot = try await filesServices.files.snapshot(document.url, readingAtMost: PictureKind.largestRead)
        } catch {
            document.content = .unreadable(cannotOpen(document, error))
            return
        }
        showBytes(snapshot, in: document, as: content)
    }

    /// Shows what is on disk in the viewer, as `content`.
    ///
    /// Nothing can be edited there, so a change on disk is shown at once, never held as a conflict.
    func showBytes(_ snapshot: DiskSnapshot, in document: EditorDocument, as content: EditorDocument.Content) {
        document.savedSnapshot = snapshot
        document.fileSize = snapshot.size
        switch snapshot {
        case .bytes(let data):
            document.pictureReads += 1
            document.picture = PictureBytes(data: data, version: document.pictureReads)
            if content == .viewer(.video) { document.videoVersion += 1 }
            document.content = content
        case .missing:
            document.picture = nil
            document.forgetViewerFacts()
            document.content = .unreadable("\(document.name) is not on disk")
        case .tooLarge(let bytes):
            document.picture = nil
            document.forgetViewerFacts()
            let reason = UnreadableText.tooLarge(bytes: bytes).sentence(name: document.name, use: "show")
            document.content = .unreadable(reason)
        }
    }

    /// Reads a renamed file again when its new name shows it another way: as text, a picture, a workbook or a video.
    ///
    /// A tab with edits not on disk keeps its text: reading the file again would lose them.
    ///
    /// - Parameters:
    ///   - document: The file renamed, under its new name.
    ///   - old: How its old name had it read.
    /// - Returns: Whether the file is read again, which puts it on its new name's language server too.
    @discardableResult
    func renamed(_ document: EditorDocument, from old: ReadKind) -> Bool {
        guard document.readsAs != old, !document.isDirty, document.conflict == nil, document.diskMerge == nil
        else { return false }
        Task {
            await serialized(document) {
                guard self.tabs.contains(where: { $0 === document }) else { return }
                let changedSinceRename = document.isDirty || document.conflict != nil || document.diskMerge != nil
                guard !changedSinceRename else {
                    return await self.reopenLanguageServer(of: document)
                }
                await self.closeLanguageServer(of: document)
                document.content = .loading
                document.picture = nil
                document.measured = nil
                document.forgetViewerFacts()
                document.changes = nil
                document.diagnostics = []
                await self.load(document)
            }
        }
        return true
    }

    /// True for bytes that read as a binary file, not as text in another encoding or too large.
    static func isBinary(_ snapshot: DiskSnapshot) -> Bool {
        guard case .bytes(let data) = snapshot else { return false }
        do {
            _ = try TextFormat.decode(data)
            return false
        } catch {
            return error == .binary
        }
    }

    static func version(of snapshot: DiskSnapshot, name: String) -> DiskVersion {
        let data: Data
        switch snapshot {
        case .missing: return .missing
        case .tooLarge(let bytes):
            return .unreadable(UnreadableText.tooLarge(bytes: bytes).sentence(name: name, use: "edit"))
        case .bytes(let read): data = read
        }
        do {
            let decoded = try TextFormat.decode(data)
            return .text(decoded.text, decoded.format)
        } catch {
            return .unreadable(error.sentence(name: name, use: "edit"))
        }
    }

    // MARK: - Editing and saving

    /// Whether edits go to disk by themselves after a pause in typing (Settings › autosave).
    var autosaves: Bool {
        project?.app?.settings.autosave ?? true
    }

    /// Takes the editor's text after an edit; it is saved after a pause in typing.
    ///
    /// - Parameters:
    ///   - document: The file edited.
    ///   - text: The whole text now.
    ///   - fromHistory: True when Undo or Redo made the edit.
    package func edited(_ document: EditorDocument, text: String, fromHistory: Bool = false) {
        if fromHistory { document.savesAsIs = true }
        // Text the store put in the editor itself, as a reload from disk: its state is set already and
        // only a running server was told, which the typing path below would not respect.
        guard text != document.buffer else { return }
        if !fromHistory { document.savesAsIs = false }
        moveDiagnostics(of: document, to: text)
        document.moveSemanticTokens(to: text)
        document.moveUnusedMembers(to: text)
        document.buffer = text
        countConflicts(in: document)
        let dirty = text != document.savedText
        if document.isDirty != dirty { document.isDirty = dirty }
        let state: EditorDocument.SaveState
        if !dirty {
            state = .saved
        } else if document.saveState.staysWhileTyping {
            state = document.saveState
        } else {
            state = .unsaved
        }
        if document.saveState != state, document.conflict == nil { document.saveState = state }
        textChanged(document)
        bufferChanged(document)
        document.saveTask?.cancel()
        guard dirty, document.conflict == nil, autosaves else { return }
        document.saveTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled, let self, let document else { return }
            await self.save(document)
        }
    }

    /// Writes the editor's text to disk (⌘S, a pause in typing, closing the tab).
    ///
    /// The write goes through only while the disk holds what was last read or written; any
    /// other content, a deleted file or an unreadable one raises the banner and nothing is
    /// written, so an agent's edit is never overwritten.
    package func save(_ document: EditorDocument) async {
        document.saveTask?.cancel()
        await serialized(document) { [weak self] in
            await self?.write(document, over: document.savedSnapshot)
        }
    }

    /// Writes the buffer if the disk holds `expected`; anything else raises the banner.
    private func write(_ document: EditorDocument, over expected: DiskSnapshot) async {
        guard canWrite(document), !isOnDisk(document, over: expected) else { return }
        guard !isPlaceOffline else {
            // Saved once the server answers again (``placeAnswers()``), over what it had: an agent's edit there
            // meanwhile raises the banner, as always.
            document.saveState = .offline
            return
        }
        let settings = await filesServices.files.editorConfig(for: document.url)
        // Re-check after await: Merge… may have opened, or an edit undone.
        guard canWrite(document) else { return }
        document.editorConfig = settings
        cleanUp(document, by: settings)
        guard !isOnDisk(document, over: expected) else { return }
        document.format.followForSave(settings)
        let text = document.buffer
        let encoded = document.format.encode(text, previous: document.savedText)
        let slow = showSavingIfSlow(document)
        let outcome: WriteOutcome
        do {
            outcome = try await filesServices.files.write(encoded.data, to: document.url, ifUnchangedFrom: expected)
        } catch {
            slow.cancel()
            if case HostError.offline = error {
                document.saveState = .offline
            } else {
                document.saveState = .failed(Self.describe(error))
            }
            return
        }
        slow.cancel()
        switch outcome {
        case .written:
            document.savedText = text
            document.savedSnapshot = .bytes(encoded.data)
            document.format = encoded.format
            document.conflict = nil
            // Typing during the write leaves the newer edits unsaved.
            document.isDirty = document.buffer != text
            document.saveState = document.isDirty ? .unsaved : .saved
            await languageServerSaved(document)
        case .changed(let snapshot):
            if document.saveState == .saving { document.saveState = .unsaved }
            raiseConflict(document, snapshot: snapshot)
        }
    }

    private func canWrite(_ document: EditorDocument) -> Bool {
        document.content == .text && document.diskMerge == nil
    }

    /// Returns whether a write would change nothing, and marks the tab saved when so.
    private func isOnDisk(_ document: EditorDocument, over expected: DiskSnapshot) -> Bool {
        guard document.buffer == document.savedText, expected == document.savedSnapshot else { return false }
        document.isDirty = false
        document.saveState = .saved
        return true
    }

    /// Makes the changes `.editorconfig` asks of a save in the buffer and the editor, so the file on disk and the
    /// text on screen stay the same.
    private func cleanUp(_ document: EditorDocument, by settings: EditorConfigSettings) {
        guard !document.savesAsIs,
            let cleanup = TextCleanup(
                of: document.buffer,
                trimsTrailingWhitespace: settings.trimsTrailingWhitespace == true,
                endsWithLineBreak: settings.insertsFinalNewline == true,
                caret: document.caret,
                selectionLength: document.selectionLength
            )
        else { return }
        moveDiagnostics(of: document, to: cleanup.text)
        document.replace(with: cleanup)
        countConflicts(in: document)
        textChanged(document, startingServer: false)
        bufferChanged(document)
    }

    /// Says Saving… once a write has run for ``savingIndicatorDelay``; the caller cancels the
    /// task when the write ends.
    private func showSavingIfSlow(_ document: EditorDocument) -> Task<Void, Never> {
        let delay = savingIndicatorDelay
        return Task { [weak document] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let document else { return }
            document.saveState = .saving
        }
    }

    /// True while the files are on a server that does not answer.
    var isPlaceOffline: Bool {
        guard let project else { return false }
        return project.isServerPlace && !project.isPlaceLive
    }

    /// The place's server answers again: the files that did not open are read, and the edits that waited for it are
    /// saved there, through the usual check of what is on disk.
    func placeAnswers() async {
        for document in tabs where document.waitsForMachine {
            // Re-check after await: the server may have gone again.
            guard !isPlaceOffline else { return }
            document.waitsForMachine = false
            document.content = .loading
            await load(document)
        }
        for document in tabs where document.saveState == .offline && document.isDirty && document.conflict == nil {
            // Re-check after await: the server may have gone again.
            guard !isPlaceOffline else { return }
            await save(document)
        }
    }

    /// Saves every tab with unsaved edits, one after another.
    package func saveAll() async {
        for document in tabs where document.isDirty && document.conflict == nil {
            await save(document)
        }
    }

    /// Writes `documents` as Save of the question on closing a project does: also over a version written on disk since,
    /// a file that is no longer text left to Keep mine in its own tab.
    package func saveOverDisk(_ documents: [EditorDocument]) async {
        for document in documents where tabs.contains(where: { $0 === document }) {
            if let conflict = document.conflict {
                if !conflict.kind.isUnreadable { await keepMyVersion(document) }
            } else if document.isDirty || document.diskMerge != nil {
                await save(document)
            }
        }
    }

    /// Tabs whose edits are not on disk: unsaved, failed to save, or in Merge… with the version on disk.
    ///
    /// A tab at the banner without edits is not one: its text is what was last read or
    /// written, so closing it loses nothing, also when the agent deleted the file.
    package var unsavedTabs: [EditorDocument] {
        tabs.filter { $0.isDirty || $0.diskMerge != nil }
    }

    // MARK: - Changes on disk

    /// Reads the file after a change on disk: a clean buffer reloads, anything else gets the banner.
    func checkDisk(_ document: EditorDocument) async {
        await serialized(document) { [weak self] in
            await self?.compareWithDiskNow(document)
        }
    }

    private func compareWithDiskNow(_ document: EditorDocument) async {
        if document.content != .text {
            switch document.readsAs {
            case .picture:
                await compareBytesWithDisk(document, showing: .picture)
                return
            case .viewer(let kind):
                await compareViewedWithDisk(document, kind: kind)
                return
            case .text:
                break
            }
        }
        guard document.content == .text else { return }
        let snapshot: DiskSnapshot
        do {
            snapshot = try await filesServices.files.snapshot(document.url, readingAtMost: TextFormat.maximumBytes)
        } catch {
            Self.log.error("Reading a document after a change failed", error: error, context: document.name)
            return
        }
        // The app's own write, or a write that changed nothing.
        if snapshot == document.savedSnapshot { return }
        if snapshot == document.conflict?.snapshot { return }
        guard !document.isDirty, document.diskMerge == nil, document.conflict == nil,
            case .text(let text, let format) = Self.version(of: snapshot, name: document.name)
        else {
            raiseConflict(document, snapshot: snapshot)
            return
        }
        document.savedText = text
        document.savedSnapshot = snapshot
        document.format = format
        document.format.indentUnit = document.editorConfig.indentUnit(guessed: format.indentUnit)
        document.replace(with: text)
        countConflicts(in: document)
        document.saveState = .saved
        textChanged(document, startingServer: false)
        await refreshChanges(document)
    }

    /// Shows a file the viewer has the bytes of again after a change on disk: rewritten, deleted, brought back, grown
    /// or shrunk past the limit.
    func compareBytesWithDisk(_ document: EditorDocument, showing content: EditorDocument.Content) async {
        guard document.content != .loading else { return }
        let snapshot: DiskSnapshot
        do {
            snapshot = try await filesServices.files.snapshot(document.url, readingAtMost: PictureKind.largestRead)
        } catch {
            Self.log.error("Reading a document after a change failed", error: error, context: document.name)
            return
        }
        if snapshot == document.savedSnapshot { return }
        showBytes(snapshot, in: document, as: content)
    }

    private func raiseConflict(_ document: EditorDocument, snapshot: DiskSnapshot) {
        document.saveTask?.cancel()
        let kind: ExternalChange.Kind =
            switch Self.version(of: snapshot, name: document.name) {
            case .text(let text, _): .changed(text)
            case .missing: .deleted
            case .unreadable(let reason): .unreadable(reason)
            }
        // An open Merge… keeps the versions it opened with: its Apply writes only over the snapshot it saw.
        document.conflict = ExternalChange(kind: kind, snapshot: snapshot, date: .now, agent: agent(in: document.copy))
    }

    /// Drops unsaved edits and loads the version on disk (Take the agent's).
    package func takeDiskVersion(_ document: EditorDocument) {
        guard let conflict = document.conflict, case .changed(let text) = conflict.kind else { return }
        document.savedText = text
        document.savedSnapshot = conflict.snapshot
        if case .text(_, var format) = Self.version(of: conflict.snapshot, name: document.name) {
            format.indentUnit = document.editorConfig.indentUnit(guessed: format.indentUnit)
            document.format = format
        }
        document.replace(with: text, undoable: true)
        countConflicts(in: document)
        resolve(document)
    }

    /// Writes the editor's version over the one on disk (Keep mine).
    ///
    /// It also brings back a file the agent deleted. If the disk changed again meanwhile, the
    /// banner stays with the newer version.
    package func keepMyVersion(_ document: EditorDocument) async {
        guard let conflict = document.conflict, conflict.canKeepMine else { return }
        document.saveTask?.cancel()
        adoptDiskBase(conflict.snapshot, in: document)
        document.diskMerge = nil
        await serialized(document) { [weak self] in
            await self?.write(document, over: conflict.snapshot)
        }
    }

    /// Closes a tab whose file is gone or unreadable without writing it (the banner's Close).
    package func closeWithoutSaving(_ document: EditorDocument) {
        removeTab(document)
    }

    /// Opens Merge… on the buffer and the version on disk (Show difference).
    ///
    /// - Returns: The versions Merge… compares; `nil` when there is no text on disk or Merge… is open already.
    package func openDiskMerge(_ document: EditorDocument) -> DiskMerge? {
        guard document.diskMerge == nil, let conflict = document.conflict, case .changed(let text) = conflict.kind
        else { return nil }
        let merge = DiskMerge(
            base: document.savedText,
            mine: document.buffer,
            theirs: text,
            snapshot: conflict.snapshot,
            agent: conflict.agent,
            date: conflict.date
        )
        document.diskMerge = merge
        return merge
    }

    /// Puts Merge…'s result in the tab and writes it over the version on disk Merge… opened with (Apply).
    ///
    /// If the disk changed again meanwhile, nothing is written: the result stays in the tab and the banner comes
    /// back with the newer version.
    ///
    /// - Parameters:
    ///   - document: The tab Merge… was opened on.
    ///   - merge: The versions Merge… opened with.
    ///   - text: Merge…'s result.
    package func applyDiskMerge(_ document: EditorDocument, _ merge: DiskMerge, text: String) async {
        guard tabs.contains(where: { $0 === document }), document.diskMerge == merge else { return }
        adoptDiskBase(merge.snapshot, in: document)
        document.diskMerge = nil
        document.replace(with: text, undoable: true)
        countConflicts(in: document)
        document.isDirty = text != document.savedText
        textChanged(document, startingServer: false)
        bufferChanged(document)
        await serialized(document) { [weak self] in
            await self?.write(document, over: merge.snapshot)
        }
    }

    /// Closes Merge… on the version on disk; the banner stays and nothing is saved.
    package func cancelDiskMerge(_ document: EditorDocument) {
        document.diskMerge = nil
    }

    /// Takes a version on disk as the base of the next write: its text, and its
    /// line endings and byte order mark, so the write changes only what the user edited.
    private func adoptDiskBase(_ snapshot: DiskSnapshot, in document: EditorDocument) {
        guard case .text(let text, let format) = Self.version(of: snapshot, name: document.name) else {
            return
        }
        document.savedText = text
        var adopted = format
        adopted.indentUnit = document.format.indentUnit
        document.format = adopted
    }

    private func resolve(_ document: EditorDocument) {
        document.conflict = nil
        document.diskMerge = nil
        document.isDirty = document.buffer != document.savedText
        document.saveState = document.isDirty ? .unsaved : .saved
        textChanged(document, startingServer: false)
        Task { await refreshChanges(document) }
    }

    /// Lines of a text; the last line keeps no terminator, so joining with `\n` gives it back.
    nonisolated static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    // MARK: - Git changes of the file

    /// Re-reads the version the copy is compared with, after the file opened or git state
    /// changed (commit, checkout, rollback, a change on disk), and diffs the buffer against it.
    func refreshChanges(_ document: EditorDocument) async {
        guard let project, let place = place(of: document.path, in: document.copy) else { return }
        let read = document.changeBaseReads.start()
        // Taken with every read, the one at open too: a tree refresh that comes after it has
        // nothing to read again, whichever of the two ran first.
        let commits = changeBaseCommits(of: document)
        let base = await changeBase(of: document, at: place, in: project)
        // A newer read started while git ran; its base wins.
        guard document.changeBaseReads.isNewest(read) else { return }
        document.changeBase = base
        document.changeBaseCommits = commits
        document.changesTask?.cancel()
        await updateChanges(document)
    }

    /// Diffs the buffer against its base after a burst of typing settles: the gutter bars follow
    /// the text without a save or a git run.
    func bufferChanged(_ document: EditorDocument) {
        document.changesTask?.cancel()
        guard document.changeBase != nil else { return }
        document.changesTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: Self.changesDelay)
            guard !Task.isCancelled, let self, let document else { return }
            await self.updateChanges(document)
        }
    }

    func updateChanges(_ document: EditorDocument) async {
        guard let base = document.changeBase, base != .ignored else {
            document.changes = nil
            return
        }
        let run = document.changeRuns.start()
        let summary = await LineChanges.computed(base, buffer: document.buffer)
        // A later edit or base started its own run, or this one was cancelled: the result is stale.
        guard !Task.isCancelled, document.changeRuns.isNewest(run) else { return }
        if document.changes != summary { document.changes = summary }
    }

    /// The file at the revision the copy is compared with: HEAD for the main copy, the fork
    /// point from the main branch for a workspace, as ``DiffTarget`` has it; in a folder of several
    /// repositories, HEAD of the project the file is in.
    private func changeBase(
        of document: EditorDocument,
        at place: RepositoryPlace,
        in project: ProjectStore
    ) async -> ChangeBase? {
        if listings[document.copy]?.marks[document.path] == .untracked { return .untracked }
        if isIgnored(document.path, in: document.copy) { return .ignored }
        let isMain = document.copy == project.main.path
        let against = isMain ? "uncommitted" : "vs \(project.mainName)"
        let git = services.git
        let revision: String
        if isMain {
            revision = "HEAD"
        } else {
            // A project of a workspace of several forks from its own base, in its own repository.
            let member = groupMember(of: place, in: document.copy)
            let branch = member?.base ?? project.main.branch ?? "HEAD"
            guard let fork = try? await git.mergeBase(branch, "HEAD", in: place.repository.folder) else { return nil }
            revision = fork
        }
        // `./` makes the path relative to the copy, as the editor's path is, not to the repository root.
        let blob: Data?
        do {
            blob = try await git.fileContents("./\(place.path)", at: .ref(revision), in: place.repository.folder)
        } catch {
            return nil
        }
        // A file the revision does not hold (or a repository without commits) is all new.
        guard let data = blob else { return .text(lines: [], against: against) }
        guard let text = try? TextFormat.decode(data).text else { return nil }
        return .text(text, against: against)
    }

    /// Why `document` did not open: the server of its place does not answer, or what its read said.
    func cannotOpen(_ document: EditorDocument, _ error: any Error) -> String {
        if case HostError.offline = error, let project, project.isServerPlace,
            let machine = project.app?.machines.serverName(of: project.place.hostId)
        {
            document.waitsForMachine = true
            return "Can't open: \(machine) is offline"
        }
        return "Cannot read \(document.name): \(Self.describe(error))"
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case ProjectFilesError.failed(let message), ProjectFilesError.searchFailed(let message): message
        case ProjectFilesError.alreadyExists(let name): "\(name) already exists"
        case ProjectFilesError.notFound: "No such file or directory"
        case ProjectFilesError.permissionDenied: "Permission denied"
        case let error as GitError: String(describing: error)
        case let error as HostError: HostErrorText.phrase(error)
        default: error.localizedDescription
        }
    }
}
