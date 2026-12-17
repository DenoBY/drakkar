import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The language server of one open file.
struct DocumentServer: Sendable {
    /// Tells a server bound again under the same key from the one before it.
    let id = UUID()
    var session: any LanguageServerSession
    var key: LanguageServerKey
    /// Short name for the status bar: `pyright`.
    var name: String
    var capabilities: ServerCapabilities
    /// Whether its answers tell which members the project uses: sourcekit-lsp's do only once a
    /// build has indexed the project.
    var findsProjectReferences: Bool
}

/// What a language server offers an editor, for the completion and signature popups.
package struct LanguageFeatures: Sendable, Hashable {
    package var encoding: PositionEncoding
    package var completionTriggers: [String]
    package var signatureTriggers: [String]
    package var signatureRetriggers: [String]
    package var resolvesCompletion: Bool
    package var hasCompletion: Bool
    package var hasSignatureHelp: Bool
    package var hasDefinition: Bool
    /// Short name of the server: `pyright`.
    package var name: String
}

// `@MainActor` is spelled out for the isolated deinit, as on `FilesStore`.
/// The language servers of a project's file tabs and of the file Review shows: their starts, crashes and
/// restarts, what they say of the text and the questions of a rename.
@MainActor
@Observable
package final class FileLanguageServers {
    /// The files whose tabs the servers serve.
    @ObservationIgnored weak var store: FilesStore?
    @ObservationIgnored let services: FilesServices
    @ObservationIgnored var languageServers: (any LanguageServerProvider)?
    @ObservationIgnored var languageEventsTask: Task<Void, Never>?
    /// Recent crashes of the language servers, for the restart after a crash.
    @ObservationIgnored var serverCrashes = RestartPolicy.Crashes<LanguageServerKey>()
    /// Restarts of crashed servers waiting out their pause, by server.
    @ObservationIgnored var serverRestarts: [LanguageServerKey: Task<Void, Never>] = [:]
    /// The serial of the server whose crash was counted last, by key: a process that reports its
    /// exit twice counts once.
    @ObservationIgnored var countedCrashes: [LanguageServerKey: Int] = [:]
    /// The file Review shows, held on its language server while Review is on it.
    @ObservationIgnored var reviewHold: ReviewHold?
    /// What the language server of the file Review shows does, as a tab's status says.
    package internal(set) var reviewServerStatus = LanguageStatus.none
    /// Whether each language's server is installed, for the files Review shows: on a server the
    /// look is a search of its disk.
    @ObservationIgnored var serverAvailability: [String: LanguageServerAvailability] = [:]
    /// Ends the wait of a rename for its language servers early, as Revoke does.
    @ObservationIgnored var renameWait: AsyncStream<Void>.Continuation?
    /// The starts of the language servers not ready yet, which the corner of the status bar shows, by server.
    @ObservationIgnored var serverStarts: [LanguageServerKey: ServerStart] = [:]
    /// The short name of each language's server, `intelephense` for `php`, as its tabs name it.
    @ObservationIgnored var serverNames: [String: String] = [:]
    /// How long a server starts before its start counts as an activity, unless it tells its progress sooner: one
    /// without progress is ready only once a probe a second after `initialize` answers, past the corner's threshold.
    @ObservationIgnored var serverStartQuiet = Duration.seconds(2)

    nonisolated static let log = DrakkarLog(.editor)
    /// Pause in typing before the server hears about the new text.
    static let syncDelay = Duration.milliseconds(150)

    /// Language servers a project runs at once; the status bar names it for a server the pool stopped.
    package static var maximumServers: Int { LanguageServerPool.maximumServers }

    /// Crashes within three minutes after which a server is no longer started by itself.
    package static var crashLimit: Int { RestartPolicy.limit }

    init(services: FilesServices) {
        self.services = services
    }

    isolated deinit {
        languageEventsTask?.cancel()
        endServerStarts { _ in true }
    }

    /// The open file tabs of the store.
    var tabs: [EditorDocument] { store?.tabs ?? [] }

    var project: ProjectStore? { store?.project }

    var servers: any LanguageServerProvider {
        if let languageServers { return languageServers }
        let root = project?.project.root ?? store?.copyPath ?? URL(filePath: "/")
        let provider = services.languageServers(root)
        languageServers = provider
        languageEventsTask = Task { [weak self] in
            for await event in provider.events {
                guard let self else { return }
                self.handle(event)
            }
        }
        return provider
    }

    // MARK: - Lifecycle of a file on the server

    func openLanguageServer(for document: EditorDocument) async {
        document.serverStarts += 1
        defer { document.serverStarts -= 1 }
        let path = Self.serverPath(of: document)
        let firstLine = String(document.buffer.prefix { $0 != "\n" })
        let servers = servers
        let availability = await servers.availability(
            forFile: path,
            in: Self.serverCopy(of: document),
            firstLine: firstLine
        )
        // Re-check after await: a tab closed meanwhile must not start a server.
        guard isOpen(document, at: path) else { return await startAgainIfRenamed(document) }
        switch availability {
        case .unsupported:
            document.languageStatus = .none
            return
        case .notInstalled(let language, let message):
            document.languageStatus = .notInstalled(
                Self.serverName(message: message, language: language),
                message: message
            )
            return
        case .available(let language, let executable):
            let name = nameServer(executable, of: language)
            // A server can run the repository's code, so it waits for the project's Start.
            guard serversAllowed else {
                document.languageStatus = .off(name)
                return
            }
            await startInstalledServer(name, for: document, path: path, firstLine: firstLine)
        }
    }

    /// Starts the installed server `name` of a tab and opens its file on it.
    private func startInstalledServer(_ name: String, for document: EditorDocument, path: String, firstLine: String)
        async
    {
        document.languageStatus = .starting(name)
        do {
            let session = try await servers.session(
                forFile: path,
                in: Self.serverCopy(of: document),
                firstLine: firstLine
            )
            let capabilities = await session.capabilities()
            let findsProjectReferences = await session.findsProjectReferences()
            // Re-check after await: the tab may have closed while the server started; a tab
            // without a server has nothing to close later.
            guard isOpen(document, at: path) else { return await startAgainIfRenamed(document) }
            // Re-check after await: Revoke stops the servers and takes the tabs off them. The pool
            // may have started this one after Revoke's stop, so it stops again.
            guard serversAllowed else {
                document.languageStatus = .off(name)
                await servers.stopAll()
                return
            }
            let server = DocumentServer(
                session: session,
                key: session.key,
                name: name,
                capabilities: capabilities,
                findsProjectReferences: findsProjectReferences
            )
            document.server = server
            document.outdateUsage(everywhere: true)
            try await session.synchronize(path: path, text: document.buffer)
            // Re-check after await: a close or another start took the tab's server meanwhile.
            guard document.server?.id == server.id else { return }
            document.languageStatus = Self.status(await session.state(), name: name)
            // Not awaited: the start of the next tab must not wait for a server that may still index.
            Task { await refreshSemanticTokens(of: document, on: server) }
            lookForUnusedMembers(in: document)
        } catch {
            // Revoke cancels a start in flight, which ends in an error of the server, not a failure.
            guard serversAllowed else {
                document.languageStatus = .off(name)
                return
            }
            if error is CancellationError { return }
            // A crash during a restart has its next restart waiting already: it is still starting.
            if let key = document.server?.key, serverRestarts[key] != nil {
                document.languageStatus = .starting(name)
            } else {
                document.languageStatus = .failed(name, reason: FilesStore.describe(error))
            }
        }
    }

    /// Looks again for the servers of tabs whose server was missing, and starts the ones found:
    /// a server installed in a terminal is picked up without reopening the file.
    package func recheckMissingServers() {
        recheckReviewedServer()
        for document in tabs {
            guard case .notInstalled(let name, _) = document.languageStatus else { continue }
            let path = Self.serverPath(of: document)
            let copy = Self.serverCopy(of: document)
            let firstLine = String(document.buffer.prefix { $0 != "\n" })
            let servers = servers
            Task {
                guard case .available = await servers.availability(forFile: path, in: copy, firstLine: firstLine)
                else { return }
                // Re-check after await: another look may have started it, or the tab closed.
                guard case .notInstalled = document.languageStatus, tabs.contains(where: { $0 === document }) else {
                    return
                }
                document.languageStatus = .starting(name)
                await openLanguageServer(for: document)
            }
        }
    }

    /// The file's server for a request, counted as use; a new one when the pool stopped the old.
    ///
    /// The pool stops the least recently used server when it starts a fifth, and a stopped server
    /// stays bound to its tabs until they ask again: the file is then opened on a new server. A
    /// crash is followed by a restart of its own after a pause
    /// (``serverCrashed(_:serial:reason:)``), which no request cuts short; a server that failed to
    /// start starts again only on `restartingFailed`, from the user's own action (showing the tab,
    /// Go to definition): restarting it on typing would respawn a failing server on every key.
    /// While the tab's server starts, a request gets none: a second start would set the status
    /// back to starting.
    func liveServer(of document: EditorDocument, restartingFailed: Bool = false) async -> DocumentServer? {
        // Only the user's click on the status starts a server that crashed too often.
        if case .crashedRepeatedly = document.languageStatus { return nil }
        if let key = document.server?.key, serverRestarts[key] != nil { return nil }
        let failed: Bool
        if case .failed = document.languageStatus { failed = true } else { failed = false }
        guard let server = document.server else {
            guard restartingFailed, failed, document.serverStarts == 0 else { return nil }
            await openLanguageServer(for: document)
            return document.server
        }
        if await server.session.isAlive() {
            await servers.markUsed(server.key)
            return server
        }
        guard !failed || restartingFailed else { return nil }
        // Re-check after await: another request may have bound a new server already, or a start
        // may be under way.
        guard document.server?.id == server.id, tabs.contains(where: { $0 === document }) else {
            return document.server
        }
        guard document.serverStarts == 0 else { return nil }
        await openLanguageServer(for: document)
        return document.server
    }

    /// Starts the server of `document` from a click on its status: one the pool stopped, and the
    /// server used least recently among the others stops in its place; one that crashed too
    /// often, whose crashes are forgotten, in every tab it serves; or one the project has not
    /// allowed yet, which the click allows as Start does.
    package func startServer(of document: EditorDocument) async {
        switch document.languageStatus {
        case .off:
            project?.allowLanguageServers()
        case .stoppedByPool:
            _ = await liveServer(of: document)
        case .crashedRepeatedly:
            guard let key = document.server?.key else {
                await openLanguageServer(for: document)
                return
            }
            serverCrashes.reset(key)
            if reviewHold?.server?.key == key, case .crashedRepeatedly = reviewServerStatus {
                await startReviewedServer()
            }
            for tab in tabs where tab.server?.key == key {
                guard case .crashedRepeatedly = tab.languageStatus else { continue }
                await openLanguageServer(for: tab)
            }
        default:
            return
        }
    }

    /// The file's server while it runs, never a new one.
    func runningServer(of document: EditorDocument) async -> DocumentServer? {
        guard let server = document.server, await server.session.isAlive() else { return nil }
        return server
    }

    /// Sends the new text to the file's server after a pause.
    ///
    /// - Parameters:
    ///   - document: The tab whose text changed.
    ///   - startingServer: True for typing, which brings back a server the pool stopped; false for
    ///     text from disk, Take and Apply, which only reach a running one: a reload in a tab of
    ///     every language would start and stop servers around the pool.
    func textChanged(_ document: EditorDocument, startingServer: Bool = true) {
        guard document.server != nil else { return }
        lookForUnusedMembers(in: document, after: Self.usageDelay)
        document.syncTask?.cancel()
        document.syncTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: Self.syncDelay)
            guard !Task.isCancelled, let self, let document else { return }
            let server =
                startingServer ? await self.liveServer(of: document) : await self.runningServer(of: document)
            guard let server else { return }
            do {
                try await server.session.synchronize(path: Self.serverPath(of: document), text: document.buffer)
            } catch {
                Self.log.error("Sync with \(server.name) failed", error: error)
                return
            }
            await self.refreshSemanticTokens(of: document, on: server)
        }
    }

    /// Asks the file's server to colour the text it has and lays the colours over tree-sitter's; a
    /// server that does not colour documents leaves tree-sitter's alone, and takes away the colours
    /// of a server before it.
    func refreshSemanticTokens(of document: EditorDocument, on server: DocumentServer) async {
        guard server.capabilities.semanticTokensLegend != nil else {
            if !document.semanticTokens.isEmpty { document.semanticTokens = [] }
            return
        }
        let ticket = document.semanticTokenReads.start()
        let answer: SemanticTokensResult?
        do {
            answer = try await server.session.semanticTokens(path: Self.serverPath(of: document))
        } catch is CancellationError {
            return
        } catch {
            Self.log.error("Colours from \(server.name) failed", error: error)
            return
        }
        // Re-check after await: a newer request or another server may have come; typing meanwhile
        // is moved over below.
        guard let result = answer, document.semanticTokenReads.isNewest(ticket), document.server?.id == server.id
        else { return }
        let moved = SemanticTokens.moved(result.tokens, from: result.text, to: document.buffer)
        if moved != document.semanticTokens { document.semanticTokens = moved }
    }

    func languageServerSaved(_ document: EditorDocument) async {
        projectFileSaved()
        guard let server = await runningServer(of: document) else { return }
        let path = Self.serverPath(of: document)
        // The pending `didChange` goes first: `didSave` must not reach the server ahead of the
        // text it saved. The cancel can stop a request for colours too, so they are asked again.
        document.syncTask?.cancel()
        try? await server.session.synchronize(path: path, text: document.buffer)
        try? await server.session.save(path: path)
        Task { await refreshSemanticTokens(of: document, on: server) }
    }

    /// Moves the squiggles with an edit, until the server publishes for the new text: a
    /// squiggle the edit cut into goes, the others keep to the text they marked.
    func moveDiagnostics(of document: EditorDocument, to text: String) {
        guard !document.diagnostics.isEmpty else { return }
        let moved = Self.diagnostics(document.diagnostics, from: document.buffer, to: text)
        if moved != document.diagnostics { document.diagnostics = moved }
    }

    func closeLanguageServer(of document: EditorDocument) async {
        document.syncTask?.cancel()
        document.usageTask?.cancel()
        guard let server = document.server else { return }
        document.server = nil
        // Another tab may show the same file; the server keeps it then.
        guard !tabs.contains(where: { $0.url == document.url && $0 !== document }) else { return }
        try? await server.session.close(path: Self.serverPath(of: document))
    }

    // MARK: - Permission

    /// True while Files asks whether the project's language servers may start: a tab has a server
    /// waiting for it and the user has not answered.
    ///
    /// One question for the project: every tab shows the same bar until Start or Not now.
    package var asksToStartServers: Bool {
        guard project?.languageServerTrust == .undecided else { return false }
        return tabs.contains { $0.languageStatus.isOff }
    }

    var serversAllowed: Bool {
        project?.languageServersAllowed ?? false
    }

    /// Starts a server in each tab that waited for the project's permission.
    func startWaitingServers() {
        startWaitingReviewedServer()
        let waiting = tabs.filter(\.languageStatus.isOff)
        for document in waiting {
            if case .off(let name) = document.languageStatus { document.languageStatus = .starting(name) }
        }
        Task {
            for document in waiting where tabs.contains(where: { $0 === document }) {
                await openLanguageServer(for: document)
            }
        }
    }

    /// Stops the project's servers after Revoke: each tab a server served says `· off` again, and
    /// its squiggles go with the server.
    func languageServersRevoked() async {
        serverRestarts.values.forEach { $0.cancel() }
        serverRestarts = [:]
        countedCrashes = [:]
        // Crashes before Revoke do not count toward the limit after the next Start.
        serverCrashes = RestartPolicy.Crashes()
        renameWait?.finish()
        endServerStarts { _ in true }
        reviewedServersRevoked()
        for document in tabs {
            guard let name = document.languageStatus.runningServerName else { continue }
            document.syncTask?.cancel()
            document.server = nil
            document.diagnostics = []
            document.semanticTokens = []
            forgetUnusedMembers(of: document)
            document.languageStatus = .off(name)
        }
        await languageServers?.stopAll()
    }

    /// Stops the language servers rooted in a copy that is gone, such as a deleted workspace: nothing reads its
    /// index any more.
    ///
    /// - Returns: The stop, done once the servers shut down; `nil` without servers.
    @discardableResult
    func stopLanguageServers(in copy: URL) -> Task<Void, Never>? {
        guard let languageServers else { return nil }
        let folder = copy.path(percentEncoded: false)
        let root = (folder as NSString).standardizingPath
        endServerStarts { key in PathKey.isWithin(key.root, root) }
        return Task { await languageServers.stopServers(in: folder) }
    }

    /// Stops the project's language servers, as the project closes.
    package func stopLanguageServers() async {
        languageEventsTask?.cancel()
        endServerStarts { _ in true }
        serverRestarts.values.forEach { $0.cancel() }
        serverRestarts = [:]
        countedCrashes = [:]
        await languageServers?.stopAll()
    }

    // MARK: - Features

    /// What the file's server can do; `nil` while none serves it.
    package func languageFeatures(of document: EditorDocument) -> LanguageFeatures? {
        guard let server = document.server else { return nil }
        let capabilities = server.capabilities
        return LanguageFeatures(
            encoding: capabilities.positionEncoding,
            completionTriggers: capabilities.completionTriggerCharacters,
            signatureTriggers: capabilities.signatureTriggerCharacters,
            signatureRetriggers: capabilities.signatureRetriggerCharacters,
            resolvesCompletion: capabilities.completionResolve,
            hasCompletion: capabilities.hasCompletion,
            hasSignatureHelp: capabilities.hasSignatureHelp,
            hasDefinition: capabilities.hasDefinition,
            name: server.name
        )
    }

    /// Asks the server for completions at a position of the text the editor shows now.
    package func completions(
        for document: EditorDocument,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?
    ) async -> CompletionList? {
        guard let server = await liveServer(of: document), server.capabilities.hasCompletion else { return nil }
        let path = Self.serverPath(of: document)
        do {
            document.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await server.session.completion(path: path, at: position, trigger: trigger, character: character)
        } catch {
            Self.log.debug("Completion failed", detail: String(describing: error))
            return nil
        }
    }

    /// Fills an item with its detail, documentation and auto-import edits.
    package func resolve(_ item: CompletionItem, for document: EditorDocument) async -> CompletionItem {
        guard let server = document.server, server.capabilities.completionResolve else { return item }
        return (try? await server.session.resolve(item)) ?? item
    }

    /// Asks for the signature of the call around a position.
    package func signature(
        for document: EditorDocument,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async -> SignatureHint? {
        guard let server = await liveServer(of: document), server.capabilities.hasSignatureHelp else { return nil }
        let path = Self.serverPath(of: document)
        do {
            document.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await server.session.signatureHelp(
                path: path,
                at: position,
                trigger: trigger,
                character: character,
                isRetrigger: isRetrigger
            )
        } catch {
            return nil
        }
    }

    /// Whether the server has a definition for the symbol at a position, for the ⌘-hover link.
    ///
    /// Only a ready server is asked; failures read as no target and post no notice.
    package func hasDefinition(in document: EditorDocument, at position: BufferPosition) async -> Bool {
        guard case .ready = document.languageStatus, let server = await liveServer(of: document),
            server.capabilities.hasDefinition, case .ready = document.languageStatus
        else { return false }
        let path = Self.serverPath(of: document)
        do {
            document.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await !server.session.definition(path: path, at: position).isEmpty
        } catch {
            return false
        }
    }

    /// Opens the definition of the symbol at a position (⌘-click, the context menu).
    ///
    /// `quietly` posts no notice when the server finds nothing, as for a ⌘-click on a word the
    /// hover link has not asked about yet.
    package func goToDefinition(
        in document: EditorDocument,
        at position: BufferPosition,
        quietly: Bool = false
    ) async {
        guard let target = await definition(in: document, at: position, quietly: quietly) else { return }
        openDefinition(target)
    }

    /// Where the server says the symbol at a position of a tab is defined; `nil` when nowhere in the
    /// project, after a notice that says why unless `quietly`.
    func definition(in document: EditorDocument, at position: BufferPosition, quietly: Bool) async
        -> DefinitionTarget?
    {
        guard let server = await liveServer(of: document, restartingFailed: !quietly), server.capabilities.hasDefinition
        else {
            if !quietly {
                let error = ProjectFilesError.failed("No language server serves \(document.name)")
                store?.fail("No definition found", error)
            }
            return nil
        }
        let path = Self.serverPath(of: document)
        let locations: [LSPLocation]
        do {
            document.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            locations = try await server.session.definition(path: path, at: position)
        } catch {
            if !quietly { store?.fail("Go to definition failed", error) }
            return nil
        }
        // Re-check after await: the tab may be gone.
        guard tabs.contains(where: { $0 === document }) else { return nil }
        return target(of: locations, encoding: server.capabilities.positionEncoding, quietly: quietly)
    }

    /// The first of a server's locations, inside the project; `nil` after a notice that says why,
    /// unless `quietly` and the server found nothing.
    func target(of locations: [LSPLocation], encoding: PositionEncoding, quietly: Bool) -> DefinitionTarget? {
        guard let location = locations.first, let url = URL(string: location.uri.rawValue), url.isFileURL else {
            if locations.isEmpty, !quietly {
                project?.notice = .done(
                    title: "No definition found",
                    detail: "The server knows nothing under the caret"
                )
            }
            return nil
        }
        guard let place = store?.locate(url) else {
            project?.notice = .done(title: "Defined outside the project", detail: url.path(percentEncoded: false))
            return nil
        }
        return DefinitionTarget(copy: place.copy, path: place.path, start: location.range.start, encoding: encoding)
    }

    /// Opens a definition in a tab, with the caret on it.
    package func openDefinition(_ target: DefinitionTarget) {
        guard let store else { return }
        // The target's text is needed to convert the server's position; it is opened first.
        let opened = store.open(target.path, in: target.copy)
        Task { [weak self] in
            await self?.reveal(target.start, in: opened, encoding: target.encoding)
        }
    }

    private func reveal(_ position: LSPPosition, in document: EditorDocument, encoding: PositionEncoding) async {
        for _ in 0..<50 where document.content == .loading {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let lines = FilesStore.lines(document.buffer)
        guard let place = encoding.bufferPosition(of: position, in: lines) else { return }
        document.show(.line(place.line + 1, column: place.column, length: 0))
    }

    // MARK: - Events

    private func handle(_ event: LanguageServerEvent) {
        switch event {
        case .failed(let key, let serial, let reason):
            serverStartEnded(key, serial: serial)
            serverCrashed(key, serial: serial, reason: reason)
        case .state(let key, let serial, let state):
            followServerStart(key, serial: serial, state: state)
            serverStateChanged(key, to: state)
        case .diagnostics(let key, let params, let text):
            for document in tabs where document.server?.key == key {
                guard DocumentURI(path: Self.serverPath(of: document)) == params.uri,
                    let encoding = document.server?.capabilities.positionEncoding
                else { continue }
                // The ranges are in the text the server has, which typing may have left behind.
                document.diagnostics = Self.diagnostics(
                    Self.diagnostics(params.diagnostics, in: text, encoding: encoding),
                    from: text,
                    to: document.buffer
                )
            }
        case .stopped(let key, let serial):
            serverStartEnded(key, serial: serial)
            serverStopped(key)
        case .semanticTokensChanged(let key):
            for document in tabs where document.server?.key == key {
                guard let server = document.server else { continue }
                Task { await refreshSemanticTokens(of: document, on: server) }
            }
        }
    }

    private func serverStateChanged(_ key: LanguageServerKey, to state: LanguageServerState) {
        if let server = reviewHold?.server, server.key == key {
            let status = Self.status(state, name: server.name)
            if reviewServerStatus != status { reviewServerStatus = status }
        }
        for document in tabs where document.server?.key == key {
            guard let server = document.server else { continue }
            let status = Self.status(state, name: server.name)
            guard document.languageStatus != status else { continue }
            document.languageStatus = status
            // Colours and uses asked for while the server indexed can miss what it had not read yet.
            if state == .ready {
                Task { await refreshSemanticTokens(of: document, on: server) }
                document.outdateUsage(everywhere: true)
                lookForUnusedMembers(in: document)
            }
        }
    }

    /// Starts a crashed server again after a pause, quietly: its tabs, and Review's file, say
    /// starting meanwhile.
    ///
    /// The fifth crash within three minutes ends the attempts, and the tabs say so until the user
    /// starts it. A crash counts when it is of the tabs' or Review's server or of a newer one still
    /// starting in its place; the late report of a server a request has replaced already does not.
    private func serverCrashed(_ key: LanguageServerKey, serial: Int, reason: String) {
        let documents = tabs.filter { $0.server?.key == key }
        let reviewed = reviewHold?.server.flatMap { $0.key == key ? $0 : nil }
        let servers = documents.compactMap(\.server) + (reviewed.map { [$0] } ?? [])
        guard let name = servers.first?.name, let newest = servers.map(\.session.serial).max(), serial >= newest,
            serial > countedCrashes[key, default: 0]
        else { return }
        countedCrashes[key] = serial
        guard let pause = serverCrashes.record(key, at: .now, firstPause: services.serverRestartPause) else {
            serverRestarts.removeValue(forKey: key)?.cancel()
            let line = Self.lastLine(of: reason)
            for document in documents { document.languageStatus = .crashedRepeatedly(name, reason: line) }
            if reviewed != nil { reviewServerStatus = .crashedRepeatedly(name, reason: line) }
            return
        }
        Self.log.notice("\(key.language) server crashed; starting it again")
        for document in documents { document.languageStatus = .starting(name) }
        if reviewed != nil { reviewServerStatus = .starting(name) }
        serverRestarts[key]?.cancel()
        let wait = services.waitBeforeRestart
        serverRestarts[key] = Task { [weak self] in
            await wait(pause)
            guard !Task.isCancelled, let self else { return }
            self.serverRestarts[key] = nil
            await self.restartCrashed(key)
        }
    }

    /// Starts a crashed server again for Review's file and the tabs it served, after its pause.
    private func restartCrashed(_ key: LanguageServerKey) async {
        // Review's file first, the same way as a tab below.
        guard await restartReviewedServer(after: key) else { return }
        // Re-check after the pause: tabs may have closed, or a request started the server already.
        for document in tabs where document.server?.key == key {
            // A crash during this restart has the next one waiting: the other tabs wait for it.
            guard serverRestarts[key] == nil else { return }
            switch document.languageStatus {
            case .starting, .failed: await openLanguageServer(for: document)
            default: continue
            }
            // A start that failed before its crash report came: the report schedules the next
            // restart, which the other tabs wait for.
            if case .failed = document.languageStatus { return }
        }
    }

    /// The last non-empty line of a server's error, for the tooltip of a server that crashed too often.
    static func lastLine(of reason: String) -> String {
        let lines = reason.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.last { !$0.isEmpty } ?? reason
    }

    /// Marks the tabs of a server the pool stopped; the next request takes a new server.
    ///
    /// A failure keeps its reason, and a tab already starting a new server keeps saying so.
    private func serverStopped(_ key: LanguageServerKey) {
        reviewedServerStopped(key)
        for document in tabs where document.server?.key == key {
            guard let server = document.server else { continue }
            let status = document.languageStatus
            switch status {
            case .failed, .starting: continue
            default: break
            }
            Task {
                // Re-check after await: a request may have bound a new server with the same key, and
                // its start may have moved the status on.
                guard await !server.session.isAlive(), document.server?.id == server.id,
                    document.languageStatus == status
                else { return }
                document.languageStatus = .stoppedByPool(server.name)
            }
        }
    }

    /// Diagnostics of `old` placed in `new`; the ones an edit cut into are dropped.
    static func diagnostics(_ items: [EditorDiagnostic], from old: String, to new: String) -> [EditorDiagnostic] {
        guard !items.isEmpty, let change = BufferChange(from: old, to: new) else { return items }
        return items.compactMap { item in
            let range = min(item.start, item.end)..<max(item.start, item.end)
            guard let moved = change.map(range) else { return nil }
            var item = item
            item.start = moved.lowerBound
            item.end = moved.upperBound
            return item
        }
    }

    static func diagnostics(_ items: [LSPDiagnostic], in text: String, encoding: PositionEncoding) -> [EditorDiagnostic]
    {
        let lines = FilesStore.lines(text)
        return items.compactMap { item in
            guard let start = encoding.bufferPosition(of: item.range.start, in: lines),
                let end = encoding.bufferPosition(of: item.range.end, in: lines)
            else { return nil }
            let severity: EditorDiagnostic.Severity =
                switch item.severity {
                case .error, nil: .error
                case .warning: .warning
                case .information: .information
                case .hint: .hint
                }
            let tags = Set(
                (item.tags ?? []).map { tag -> EditorDiagnostic.Tag in
                    switch tag {
                    case .unnecessary: .unnecessary
                    case .deprecated: .deprecated
                    }
                }
            )
            // A hint shows nothing but its tags: one without any is not shown.
            if severity == .hint, tags.isEmpty { return nil }
            return EditorDiagnostic(start: start, end: end, severity: severity, tags: tags, message: item.message)
        }
    }

    // MARK: - Helpers

    /// Starts the server of a tab renamed while its server started, for the new name; a closed tab
    /// starts nothing.
    ///
    /// A rename reopens no server itself, and the status would stay Starting.
    private func startAgainIfRenamed(_ document: EditorDocument) async {
        guard tabs.contains(where: { $0 === document }) else { return }
        await openLanguageServer(for: document)
    }

    /// True while `document` is still a tab and still shows the file at `path`.
    private func isOpen(_ document: EditorDocument, at path: String) -> Bool {
        tabs.contains { $0 === document } && Self.serverPath(of: document) == path
    }

    static func serverPath(of document: EditorDocument) -> String {
        document.url.path(percentEncoded: false)
    }

    static func serverCopy(of document: EditorDocument) -> String {
        document.copy.path(percentEncoded: false)
    }

    static func status(_ state: LanguageServerState, name: String) -> LanguageStatus {
        switch state {
        case .starting: .starting(name)
        case .indexing: .indexing(name)
        case .ready: .ready(name)
        case .failed(let reason): .failed(name, reason: reason)
        case .notInstalled(let message): .notInstalled(name, message: message)
        }
    }

    /// `pyright` for `pyright-langserver`, `typescript` for `typescript-language-server`.
    static func shortName(_ executable: String) -> String {
        var name = (executable as NSString).lastPathComponent
        for suffix in ["-langserver", "-language-server", "-lsp-server"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name
    }

    /// The server's name from its not-installed message: `pyright-langserver not installed — …`.
    static func serverName(message: String, language: String) -> String {
        guard let first = message.split(separator: " ").first else { return language }
        return shortName(String(first))
    }
}
