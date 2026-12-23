import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// A file Review shows, with its text on disk: what the ⌘-hover link and Go to definition of its
/// diff ask the language server about, without a tab.
package struct ReviewedFile: Sendable, Hashable {
    /// Root of the copy Review compares.
    package var copy: URL
    /// Path relative to the copy's root.
    package var path: String
    package var text: String

    package init(copy: URL, path: String, text: String) {
        self.copy = copy
        self.path = path
        self.text = text
    }

    package func isSameFile(as other: ReviewedFile) -> Bool {
        url == other.url
    }

    /// The file on disk.
    var url: URL {
        copy.appending(path: path, directoryHint: .notDirectory)
    }

    var serverPath: String {
        url.path(percentEncoded: false)
    }

    var serverCopy: String {
        copy.path(percentEncoded: false)
    }

    var firstLine: String {
        String(text.prefix { $0 != "\n" })
    }
}

/// Where a language server says a symbol is defined, inside the project.
package struct DefinitionTarget: Sendable, Hashable {
    /// Root of the copy the file is in.
    package var copy: URL
    /// Path relative to the copy's root.
    package var path: String
    /// Zero-based line, and column in the server's encoding.
    package var start: LSPPosition
    package var encoding: PositionEncoding
}

/// Why a ⌘-click in a diff cannot go to a definition now.
package enum DefinitionRefusal: Sendable, Hashable {
    /// The server starts or indexes; `server` is its short name: `intelephense`.
    case waits(server: String, isIndexing: Bool)
    /// No server of the file's language is installed.
    case noServer(server: String, language: String)
    /// The server failed, crashed or was stopped, and only the user's own action starts it again.
    case stopped(server: String)
    /// A tab of the file, named so, holds edits not saved: the server has them, not the lines of the diff.
    case unsaved(file: String)

    /// `intelephense is still indexing`, `No language server for Swift`.
    package var title: String {
        switch self {
        case .waits(let server, let isIndexing): "\(server) is still \(isIndexing ? "indexing" : "starting")"
        case .noServer(_, let language): "No language server for \(language)"
        case .stopped(let server): "\(server) stopped"
        case .unsaved(let file): "Save \(file) first"
        }
    }

    /// What to do about it.
    package var detail: String {
        switch self {
        case .waits: "Go to definition works once it is ready"
        case .noServer(let server, _): "Install \(server): Settings › Languages"
        case .stopped: "Go to definition in the line menu starts it again"
        case .unsaved: "It has edits not saved yet"
        }
    }

    /// True while waiting is all there is to do.
    package var passes: Bool {
        if case .waits = self { true } else { false }
    }
}

/// The file Review holds on a language server.
struct ReviewHold {
    /// Tells this hold from a later one of the same file.
    let id = UUID()
    var file: ReviewedFile
    var server: DocumentServer?
    /// Starts of the server under way.
    var starts = 0
    /// The server Review opened the file on itself, which closes it there when Review lets go.
    var opened: (any LanguageServerSession)?
}

extension FileLanguageServers {
    /// True while Review asks whether the project's language servers may start: the server of the
    /// file it shows waits for them and the user has not answered.
    package var reviewAsksToStartServers: Bool {
        project?.languageServerTrust == .undecided && reviewServerStatus.isOff
    }

    /// Holds the file Review shows on its language server, starting the server as a tab does when it
    /// opens; another file lets go of the one before, and the same file with new text sends the text.
    package func holdInReview(_ file: ReviewedFile) async {
        if let hold = reviewHold, hold.file.url == file.url {
            guard hold.file.text != file.text else { return }
            reviewHold?.file = file
            // A tab of the file keeps its own text on the server.
            guard let session = hold.opened, tab(showing: file) == nil else { return }
            try? await session.synchronize(path: file.serverPath, text: file.text)
            return
        }
        let previous = reviewHold
        reviewHold = ReviewHold(file: file)
        if let previous { await close(previous) }
        await startReviewedServer()
    }

    /// Lets go of the file Review showed: it is closed on its server unless a tab has it open.
    ///
    /// Another file held meanwhile stays: the diff that comes forward holds its own before this one lets go.
    package func releaseReviewedFile(_ file: ReviewedFile) async {
        guard let hold = reviewHold, hold.file.url == file.url else { return }
        reviewHold = nil
        reviewServerStatus = .none
        await close(hold)
    }

    /// Whether the ⌘-hover link of Review's file can ask a server now: the ready server of a tab of
    /// the file without edits not saved, or the ready server Review holds the file on.
    package func canAskDefinitions(in file: ReviewedFile) -> Bool {
        if let shown = tabs(showing: file) {
            guard let tab = shown.clean, case .ready = tab.languageServer.status else { return false }
            return languageFeatures(of: tab)?.hasDefinition == true
        }
        guard reviewHold?.file.url == file.url, case .ready = reviewServerStatus else { return false }
        return reviewHold?.server?.capabilities.hasDefinition == true
    }

    /// Why a ⌘-click in Review's file cannot ask a server; `nil` when it can, when the file has no server to install,
    /// and while the project has not allowed its servers, which the question over the diff asks.
    package func definitionRefusal(in file: ReviewedFile) -> DefinitionRefusal? {
        let status: LanguageStatus
        if let shown = tabs(showing: file) {
            guard let tab = shown.clean else { return .unsaved(file: shown.tabs[0].name) }
            status = tab.languageServer.status
        } else {
            guard reviewHold?.file.url == file.url else { return nil }
            status = reviewServerStatus
        }
        switch status {
        case .starting(let name): return .waits(server: name, isIndexing: false)
        case .indexing(let name): return .waits(server: name, isIndexing: true)
        case .notInstalled(let name, _):
            return .noServer(server: name, language: SyntaxLanguage.forPath(file.path)?.displayName ?? name)
        case .failed(let name, _), .crashedRepeatedly(let name, _), .stoppedByPool(let name):
            return .stopped(server: name)
        case .none, .ready, .off: return nil
        }
    }

    /// Whether the server has a definition for the symbol at a position of Review's file, for the
    /// ⌘-hover link.
    ///
    /// Asks through a tab of the file when it has no edits, and not at all when it has: the diff's
    /// lines are not the text the server has then. Without a tab only a ready server that runs is
    /// asked, never one that has to start; failures read as no target.
    package func hasDefinition(in file: ReviewedFile, at position: BufferPosition) async -> Bool {
        if let shown = tabs(showing: file) {
            guard let tab = shown.clean else { return false }
            return await hasDefinition(in: tab, at: position)
        }
        guard serversAllowed, reviewHold?.file.url == file.url else { return false }
        let servers = servers
        guard
            let session = await servers.runningSession(
                forFile: file.serverPath,
                in: file.serverCopy,
                firstLine: file.firstLine
            ),
            serverRestarts[session.key] == nil,
            case .ready = await session.state(), await session.capabilities().hasDefinition
        else { return false }
        await servers.markUsed(session.key)
        // Re-check after await: Review may have left the file, or a tab opened it with its own text.
        guard reviewHold?.file.url == file.url, tabs(showing: file) == nil else { return false }
        reviewHold?.opened = session
        do {
            try await session.synchronize(path: file.serverPath, text: file.text)
            return try await !session.definition(path: file.serverPath, at: position).isEmpty
        } catch {
            return false
        }
    }

    /// Where the symbol at a position of Review's file is defined (⌘-click, the context menu); `nil`
    /// when nowhere in the project, after a notice that says why unless `quietly`.
    ///
    /// Starts a server the pool stopped, and one that failed or crashed too often unless `quietly`.
    package func definition(in file: ReviewedFile, at position: BufferPosition, quietly: Bool) async
        -> DefinitionTarget?
    {
        if let shown = tabs(showing: file) {
            let target = await definition(in: shown, at: position, quietly: quietly)
            // Re-check after await: Review may have left the file.
            return reviewHold?.file.isSameFile(as: file) == true ? target : nil
        }
        if !quietly { await forgetReviewedCrashes() }
        guard reviewHold?.file.url == file.url, let server = await liveReviewedServer(restartingFailed: !quietly),
            server.capabilities.hasDefinition
        else {
            if !quietly {
                let name = (file.path as NSString).lastPathComponent
                delegate?.fail("No definition found", ProjectFilesError.failed("No language server serves \(name)"))
            }
            return nil
        }
        // Re-check after await: Review may have left the file, or a tab opened it with its own text.
        guard reviewHold?.file.url == file.url, tabs(showing: file) == nil else { return nil }
        reviewHold?.opened = server.session
        let locations: [LSPLocation]
        do {
            try await server.session.synchronize(path: file.serverPath, text: file.text)
            locations = try await server.session.definition(path: file.serverPath, at: position)
        } catch {
            if !quietly { delegate?.fail("Go to definition failed", error) }
            return nil
        }
        guard reviewHold?.file.url == file.url else { return nil }
        return target(of: locations, encoding: server.capabilities.positionEncoding, quietly: quietly)
    }

    /// ``definition(in:at:quietly:)`` of a file open in `tabs`, asked through one without edits.
    private func definition(in tabs: TabsOfFile, at position: BufferPosition, quietly: Bool) async
        -> DefinitionTarget?
    {
        guard let tab = tabs.clean else {
            if !quietly {
                project?.notice = .done(
                    title: "No definition found",
                    detail: "\(tabs.tabs[0].name) has edits not saved yet"
                )
            }
            return nil
        }
        if !quietly, case .crashedRepeatedly = tab.languageServer.status { await startServer(of: tab) }
        return await definition(in: tab, at: position, quietly: quietly)
    }

    // MARK: - Server of Review's file

    /// Starts the server of Review's file and opens the file on it, unless a tab has it open.
    func startReviewedServer() async {
        guard let hold = reviewHold else { return }
        let id = hold.id
        reviewHold?.starts += 1
        defer { if reviewHold?.id == id { reviewHold?.starts -= 1 } }
        let file = hold.file
        let availability = await availability(of: file)
        // Re-check after await: Review may have left the file.
        guard reviewHold?.id == id else { return }
        switch availability {
        case .unsupported:
            reviewServerStatus = .none
        case .notInstalled(let language, let message):
            reviewServerStatus = .notInstalled(Self.serverName(message: message, language: language), message: message)
        case .available(let language, let executable):
            let name = nameServer(executable, of: language)
            // A server can run the repository's code, so it waits for the project's Start.
            guard serversAllowed else {
                reviewServerStatus = .off(name)
                return
            }
            await startInstalledServer(name, forReviewHold: id)
        }
    }

    private func startInstalledServer(_ name: String, forReviewHold id: UUID) async {
        guard let file = reviewHold?.file else { return }
        reviewServerStatus = .starting(name)
        do {
            let session = try await servers.session(
                forFile: file.serverPath,
                in: file.serverCopy,
                firstLine: file.firstLine
            )
            let capabilities = await session.capabilities()
            // Re-check after await: Review may have left the file while the server started.
            guard reviewHold?.id == id else { return }
            // Re-check after await: Revoke stops the servers; the pool may have started this one after.
            guard serversAllowed else {
                reviewServerStatus = .off(name)
                await servers.stopAll()
                return
            }
            let server = DocumentServer(
                session: session,
                key: session.key,
                name: name,
                capabilities: capabilities,
                findsProjectReferences: false
            )
            reviewHold?.server = server
            if let text = reviewHold?.file.text, tabs(showing: file) == nil {
                reviewHold?.opened = session
                try await session.synchronize(path: file.serverPath, text: text)
            }
            // Re-check after await: Review may have left the file, or a restart took its server.
            guard reviewHold?.server?.id == server.id else { return }
            let status = Self.status(await session.state(), name: name)
            guard reviewHold?.server?.id == server.id else { return }
            reviewServerStatus = status
        } catch {
            reviewedServerFailed(name, error: error, hold: id)
        }
    }

    /// Says why the server of Review's file did not start.
    private func reviewedServerFailed(_ name: String, error: any Error, hold id: UUID) {
        // Revoke cancels a start in flight, which ends in an error of the server, not a failure.
        guard serversAllowed else {
            if reviewHold?.id == id { reviewServerStatus = .off(name) }
            return
        }
        guard reviewHold?.id == id, !(error is CancellationError) else { return }
        // A crash during a restart has its next restart waiting already: it is still starting.
        if let key = reviewHold?.server?.key, serverRestarts[key] != nil {
            reviewServerStatus = .starting(name)
        } else {
            reviewServerStatus = .failed(name, reason: FilesStore.describe(error))
        }
    }

    /// The server of Review's file for Go to definition, as ``liveServer(of:restartingFailed:)`` is
    /// a tab's: a new one when the pool stopped the old, none while a restart waits out its pause.
    private func liveReviewedServer(restartingFailed: Bool) async -> DocumentServer? {
        guard let hold = reviewHold else { return nil }
        if case .crashedRepeatedly = reviewServerStatus { return nil }
        if let key = hold.server?.key, serverRestarts[key] != nil { return nil }
        let failed: Bool
        if case .failed = reviewServerStatus { failed = true } else { failed = false }
        guard let server = hold.server else {
            guard restartingFailed, failed, hold.starts == 0 else { return nil }
            await startReviewedServer()
            return reviewHold?.id == hold.id ? reviewHold?.server : nil
        }
        if await server.session.isAlive() {
            await servers.markUsed(server.key)
            return server
        }
        guard !failed || restartingFailed else { return nil }
        // Re-check after await: another request may have bound a new server already, or a start
        // may be under way.
        guard reviewHold?.id == hold.id, reviewHold?.server?.id == server.id else { return nil }
        guard reviewHold?.starts == 0 else { return nil }
        await startReviewedServer()
        return reviewHold?.id == hold.id ? reviewHold?.server : nil
    }

    /// Starts the server of Review's file that crashed too often, its crashes forgotten, as a click on the status of a
    /// tab does.
    private func forgetReviewedCrashes() async {
        guard case .crashedRepeatedly = reviewServerStatus else { return }
        if let key = reviewHold?.server?.key { serverCrashes.reset(key) }
        await startReviewedServer()
    }

    /// Starts the crashed server of Review's file again after its pause, as a tab's.
    ///
    /// - Returns: False when the start failed: the tabs wait for the restart its crash report brings.
    func restartReviewedServer(after key: LanguageServerKey) async -> Bool {
        guard reviewHold?.server?.key == key else { return true }
        switch reviewServerStatus {
        case .starting, .failed: await startReviewedServer()
        default: break
        }
        if case .failed = reviewServerStatus { return false }
        return true
    }

    /// Starts the server of Review's file after the project's Start.
    func startWaitingReviewedServer() {
        guard reviewHold != nil, case .off(let name) = reviewServerStatus else { return }
        reviewServerStatus = .starting(name)
        Task { await startReviewedServer() }
    }

    /// Looks again for a server Review's file found missing.
    func recheckReviewedServer() {
        serverAvailability = serverAvailability.filter { _, availability in
            if case .notInstalled = availability { return false }
            return true
        }
        guard reviewHold != nil, case .notInstalled = reviewServerStatus else { return }
        Task { await startReviewedServer() }
    }

    /// Takes Review's file off its server after Revoke.
    func reviewedServersRevoked() {
        guard reviewHold != nil, let name = reviewServerStatus.runningServerName else { return }
        reviewHold?.server = nil
        reviewHold?.opened = nil
        reviewServerStatus = .off(name)
    }

    /// Marks Review's file when the pool stopped its server; Go to definition takes a new one.
    func reviewedServerStopped(_ key: LanguageServerKey) {
        guard let hold = reviewHold, let server = hold.server, server.key == key else { return }
        let status = reviewServerStatus
        switch status {
        case .failed, .starting: return
        default: break
        }
        Task {
            // Re-check after await: a request may have bound a new server with the same key.
            guard await !server.session.isAlive(), reviewHold?.server?.id == server.id, reviewServerStatus == status
            else { return }
            reviewServerStatus = .stoppedByPool(server.name)
        }
    }

    // MARK: - Helpers

    /// Whether the server of a file's language is installed, looked for once per language and copy: a command with
    /// `${ROOT}` or a copy's own `lsp.json` finds it in one copy and not in another.
    private func availability(of file: ReviewedFile) async -> LanguageServerAvailability {
        let servers = servers
        guard let language = await servers.language(forFile: file.serverPath, firstLine: file.firstLine) else {
            return .unsupported
        }
        let key = LanguageServerKey(language: language, root: file.serverCopy)
        if let known = serverAvailability[key] { return known }
        let found = await servers.availability(forFile: file.serverPath, in: file.serverCopy, firstLine: file.firstLine)
        serverAvailability[key] = found
        return found
    }

    /// Closes a file Review let go of on the server it opened it on, unless a tab has it open.
    private func close(_ hold: ReviewHold) async {
        guard let session = hold.opened, tabs(showing: hold.file) == nil else { return }
        try? await session.close(path: hold.file.serverPath)
    }

    /// The tabs of a file, `nil` when none shows it.
    private func tabs(showing file: ReviewedFile) -> TabsOfFile? {
        let path = file.serverPath
        let shown = tabs.filter { Self.serverPath(of: $0) == path }
        return shown.isEmpty ? nil : TabsOfFile(tabs: shown)
    }

    private func tab(showing file: ReviewedFile) -> EditorDocument? {
        tabs(showing: file)?.tabs.first
    }
}

/// The tabs that show one file.
private struct TabsOfFile {
    let tabs: [EditorDocument]

    /// A tab to ask through; `nil` when one of them has edits not saved, which the server has.
    @MainActor var clean: EditorDocument? {
        tabs.contains(where: \.isDirty) ? nil : tabs.first
    }
}
