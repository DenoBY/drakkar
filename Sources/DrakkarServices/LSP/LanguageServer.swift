import DrakkarCore
import DrakkarModel
import Foundation

/// One running language server as the editor sees it.
///
/// Paths are absolute; positions are buffer coordinates in the text last passed to `synchronize`.
package protocol LanguageServerSession: Sendable {
    /// Which language and root the server handles.
    var key: LanguageServerKey { get }
    /// Grows with every start in the pool, so a newer server under the same key has a higher one;
    /// failure events name it.
    var serial: Int { get }
    /// What the server can do; valid after start.
    func capabilities() async -> ServerCapabilities
    /// Whether its answers about references are worth believing, as its machine told at start: sourcekit-lsp without
    /// the index of a build answers none for everything.
    func findsProjectReferences() async -> Bool
    /// Where the server is in its life.
    func state() async -> LanguageServerState
    /// Whether the process is still running.
    func isAlive() async -> Bool

    /// Sends the current text of a document: `didOpen` the first time, `didChange` after.
    ///
    /// The client is the source of truth for open documents, so the server sees what the editor shows.
    func synchronize(path: String, text: String) async throws
    /// Sends `didSave` if the server asked for it.
    func save(path: String) async throws
    /// Sends `didClose` and forgets the document.
    func close(path: String) async throws

    /// Asks for completion at a position of a synchronized document.
    func completion(path: String, at position: BufferPosition, trigger: CompletionTriggerKind, character: String?)
        async throws -> CompletionList
    /// Fills an item with documentation and auto-import edits.
    func resolve(_ item: CompletionItem) async throws -> CompletionItem
    /// Finds where the symbol at a position is defined.
    func definition(path: String, at position: BufferPosition) async throws -> [LSPLocation]
    /// Asks for the signature of the call around a position.
    func signatureHelp(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async throws -> SignatureHint?

    /// Asks for the semantic tokens of a whole synchronized document, decoded into coloured spans.
    ///
    /// - Returns: The spans and the text they colour, the one last synchronized before the request;
    ///   `nil` when the server does not colour documents, the document is not open on it, or the
    ///   text changed while the server worked, so the answer could be for either text.
    func semanticTokens(path: String) async throws -> SemanticTokensResult?

    /// Lists the declarations of a synchronized document worth asking ``references(path:at:)`` about.
    ///
    /// - Returns: The declarations and the text they are in, the one last synchronized before the
    ///   request; `nil` when the server lists no symbols, the language has no such checks, the
    ///   document is not open on it, or the text changed while the server worked.
    func memberDeclarations(path: String) async throws -> MemberDeclarationsResult?
    /// Finds the uses of the symbol at a position across the project, its declaration left out.
    func references(path: String, at position: BufferPosition) async throws -> [LSPLocation]
    /// Finds what implements the symbol at a position, or what it implements.
    /// - Returns: `nil` when the server cannot tell.
    func implementations(path: String, at position: BufferPosition) async throws -> [LSPLocation]?
    /// Finds symbols across the project by name.
    /// - Returns: `nil` when the server cannot search.
    func workspaceSymbols(matching query: String) async throws -> [WorkspaceSymbol]?

    /// Asks what must change across the project for files to be renamed; nothing has moved yet.
    ///
    /// Cancelling the calling task sends `$/cancelRequest`.
    /// - Returns: The changes, empty when the server has none or wants no such questions.
    /// - Throws: `LSPError`, or `CancellationError` when the task was cancelled.
    func willRenameFiles(_ renames: [FileRename]) async throws -> WorkspaceEdit
    /// Tells the server that files were renamed, if it wants to know.
    func didRenameFiles(_ renames: [FileRename]) async throws

    /// Shuts the server down without waiting for it to exit.
    func stop() async
}

/// A language server process and the conversation with it.
///
/// Readiness comes from the server's own `$/progress`, or a probe request when it stays silent.
/// A promise alone is not trusted: intelephense can fail to ever send the end of indexing
/// (bmewburn/vscode-intelephense#1678), and waiting for it would hang forever.
package actor LanguageServer: LanguageServerSession {
    static let initializeTimeout = Duration.seconds(20)
    static let probeInterval = Duration.seconds(1)
    /// The probe checks liveness, not work: waiting for it as long as for a real answer would
    /// freeze progress reporting for seconds.
    static let probeTimeout = Duration.seconds(1)
    /// After this long in "indexing" without an end the probe is believed instead of the promise.
    static let stuckGrace = Duration.seconds(300)
    static let probeQuery = "drakkarProbe"

    package nonisolated let key: LanguageServerKey
    package nonisolated let serial: Int
    private let spec: LanguageServerSpec
    private let project: String
    private let report: @Sendable (LanguageServerEvent) -> Void
    private var channel: (any LanguageServerChannel)?
    private var connection: RPCConnection?
    private var serverCapabilities = ServerCapabilities()
    private var projectIndexed = false
    private var currentState = LanguageServerState.starting
    private var documents: [DocumentURI: (version: Int, text: String)] = [:]
    /// The server's work under way, by its `$/progress` token.
    private var openProgress: [JSONValue: ProgressWords] = [:]
    private var serverSaysIndexing = false
    private var startedAt = ContinuousClock.now
    private var tasks: [Task<Void, Never>] = []
    private var stopped = false
    private static let log = DrakkarLog(.editor)

    /// Makes a server; nothing runs until `start`.
    ///
    /// - Parameters:
    ///   - spec: The registry entry with placeholders expanded.
    ///   - root: The project root.
    ///   - project: The root of the project whose places the server's root lies in, which the machine checks.
    ///   - serial: Grows with every start in the pool, so a newer server under the key has a higher one.
    ///   - report: Receives state changes and diagnostics; called on the actor, must be quick.
    package init(
        spec: LanguageServerSpec,
        root: String,
        project: String,
        serial: Int,
        report: @escaping @Sendable (LanguageServerEvent) -> Void
    ) {
        self.spec = spec
        self.key = LanguageServerKey(language: spec.language, root: root)
        self.project = project
        self.serial = serial
        self.report = report
    }

    /// Starts the server on its machine and runs the `initialize` handshake.
    ///
    /// - Parameters:
    ///   - machine: The machine of the project, this Mac's host or a server's.
    ///   - executable: Absolute path of the server binary there.
    ///   - processId: The process that starts it there, which `initialize` names.
    /// - Throws: `LSPError` when the server cannot start or does not initialize.
    package func start(on machine: any LanguageServerMachine, executable: String, processId: Int32?) async throws {
        startedAt = .now
        // Reported even though it is the initial state: the editor shows "starting" from this event.
        currentState = .starting
        report(.state(key, serial: serial, .starting))
        let channel = try await launch(on: machine, executable: executable)
        let settings = spec.settings
        let key = key
        let report = report
        let connection = RPCConnection(transport: ChannelTransport(channel: channel)) { method, params in
            if method == "workspace/semanticTokens/refresh" { report(.semanticTokensChanged(key)) }
            return Self.answer(method, params: params, settings: settings, root: key.root)
        }
        self.channel = channel
        self.connection = connection
        await connection.start()
        let notifications = connection.notifications
        tasks.append(
            Task { [weak self] in
                for await notification in notifications {
                    await self?.handle(notification)
                }
                await self?.connectionEnded()
            }
        )

        do {
            let params = InitializeParams(
                processId: processId.map(Int.init),
                root: key.root,
                initializationOptions: spec.initializationOptions
            )
            let result = try await connection.request(
                "initialize",
                params: try JSONValue(encoding: params),
                timeout: Self.initializeTimeout
            )
            serverCapabilities = ServerCapabilities(json: result["capabilities"] ?? [:])
            try connection.notify("initialized", params: [:])
            if let settings = spec.settings {
                try connection.notify("workspace/didChangeConfiguration", params: ["settings": settings])
            }
        } catch {
            // Re-check after await: stop() may already have shut everything down, and then the
            // failure is just its consequence. Marked stopped before the next await so the closing
            // connection does not report the failure a second time.
            guard !stopped else { throw LSPError.notRunning }
            stopped = true
            let reason = await failureReason(error)
            setState(.failed(reason: reason))
            await shutDownProcess()
            throw LSPError.serverExited(reason)
        }
        // A machine that cannot tell leaves the server's zero references unbelieved.
        let indexed = try? await machine.hasProjectIndex(language: key.language, root: key.root, project: project)
        projectIndexed = indexed ?? false
        // Re-check after await: stop() may have run while the handshake was in flight, and
        // progress notifications may already have moved the state on.
        guard !stopped else { throw LSPError.notRunning }
        if currentState == .starting {
            setState(.indexing(percent: nil, title: "", message: ""))
        }
        tasks.append(
            Task { [weak self] in
                // Sleep before each probe, the first included: the server needs time to announce
                // indexing, or a polite empty answer would be taken for readiness.
                while (try? await Task.sleep(for: Self.probeInterval)) != nil {
                    guard let self, await self.checkReadiness() == .waiting else { return }
                }
            }
        )
    }

    /// Starts the server's program on its machine.
    ///
    /// - Returns: Its stdio.
    /// - Throws: `LSPError.launchFailed` when the machine did not start it, `.notRunning` when stop() ran meanwhile.
    private func launch(on machine: any LanguageServerMachine, executable: String) async throws
        -> any LanguageServerChannel
    {
        let channel: any LanguageServerChannel
        do {
            channel = try await machine.start(
                LanguageServerLaunch(
                    executable: executable,
                    arguments: Array(spec.command.dropFirst()),
                    directory: key.root,
                    project: project,
                    environment: spec.env,
                    language: key.language
                )
            )
        } catch {
            let failure = LSPError.launchFailed("\((executable as NSString).lastPathComponent): \(ErrorText.of(error))")
            setState(.failed(reason: ErrorText.of(failure)))
            throw failure
        }
        // Re-check after await: stop() may have run while the server started, and nobody would stop it then.
        guard !stopped else {
            await channel.stop()
            throw LSPError.notRunning
        }
        return channel
    }

    // MARK: - LanguageServerSession

    package func capabilities() -> ServerCapabilities { serverCapabilities }

    package func findsProjectReferences() -> Bool { projectIndexed }

    package func state() -> LanguageServerState { currentState }

    package func isAlive() async -> Bool {
        guard let channel, let connection, !stopped else { return false }
        let closed = await connection.isClosed
        return !closed ? await channel.isRunning() : false
    }

    package func synchronize(path: String, text: String) async throws {
        let uri = DocumentURI(path: path)
        guard let known = documents[uri] else {
            documents[uri] = (1, text)
            let params = DidOpenTextDocumentParams(uri: uri, languageId: spec.languageId, version: 1, text: text)
            try notify("textDocument/didOpen", params)
            return
        }
        // Byte for byte: `String` equality would let a canonically equivalent edit go unsent.
        guard !known.text.utf8.elementsEqual(text.utf8) else { return }
        let version = known.version + 1
        // Recorded before sending: a concurrent caller must diff against this text, not the old one.
        documents[uri] = (version, text)
        let change = LineSplice.change(from: known.text, to: text, sync: serverCapabilities.textDocumentSync)
        try notify(
            "textDocument/didChange",
            DidChangeTextDocumentParams(uri: uri, version: version, changes: [change])
        )
    }

    package func save(path: String) async throws {
        let uri = DocumentURI(path: path)
        guard serverCapabilities.wantsSave, let document = documents[uri] else { return }
        let text = serverCapabilities.saveIncludesText ? document.text : nil
        try notify("textDocument/didSave", DidSaveTextDocumentParams(uri: uri, text: text))
    }

    package func close(path: String) async throws {
        let uri = DocumentURI(path: path)
        guard documents.removeValue(forKey: uri) != nil else { return }
        try notify("textDocument/didClose", TextDocumentParams(uri: uri))
    }

    package func completion(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?
    ) async throws -> CompletionList {
        guard serverCapabilities.hasCompletion else { return CompletionList(items: [], isIncomplete: false) }
        let uri = DocumentURI(path: path)
        let params = CompletionParams(
            uri: uri,
            position: lspPosition(position, in: uri),
            trigger: trigger,
            character: character
        )
        return CompletionList(result: try await request("textDocument/completion", params))
    }

    package func resolve(_ item: CompletionItem) async throws -> CompletionItem {
        guard serverCapabilities.completionResolve, !item.isBufferWord else { return item }
        return item.merging(resolved: try await request("completionItem/resolve", item))
    }

    package func definition(path: String, at position: BufferPosition) async throws -> [LSPLocation] {
        let uri = DocumentURI(path: path)
        let params = TextDocumentPositionParams(uri: uri, position: lspPosition(position, in: uri))
        return DefinitionResult.locations(from: try await request("textDocument/definition", params))
    }

    package func semanticTokens(path: String) async throws -> SemanticTokensResult? {
        let uri = DocumentURI(path: path)
        guard let legend = serverCapabilities.semanticTokensLegend, let text = documents[uri]?.text else { return nil }
        let result = try await request("textDocument/semanticTokens/full", SemanticTokensParams(uri: uri))
        // Re-check after await: a `didChange` sent meanwhile may have reached the server before the
        // request, and the answer would colour a text this one cannot tell; the next request after
        // that change brings colours of its own.
        guard documents[uri]?.text == text, let data = result["data"]?.arrayValue else { return nil }
        // Decoded here, off the main actor: a long file has tens of thousands of tokens.
        let tokens = SemanticTokens.tokens(
            data: data.compactMap(\.intValue),
            legend: legend,
            text: text,
            encoding: serverCapabilities.positionEncoding,
            language: spec.languageId
        )
        return SemanticTokensResult(tokens: tokens, text: text)
    }

    package func memberDeclarations(path: String) async throws -> MemberDeclarationsResult? {
        let uri = DocumentURI(path: path)
        guard serverCapabilities.hasDocumentSymbol, serverCapabilities.hasReferences,
            let language = SyntaxLanguage.forPath(path), ProjectUsage.supports(language),
            let text = documents[uri]?.text
        else { return nil }
        let result = try await request("textDocument/documentSymbol", TextDocumentParams(uri: uri))
        // Re-check after await: the symbols of a text this one cannot tell would sit in the wrong places.
        guard documents[uri]?.text == text else { return nil }
        // Parsed here, off the main actor: the grammar reads the whole file.
        let declarations = ProjectUsage.declarations(
            in: DocumentSymbol.symbols(from: result),
            text: text,
            language: language,
            encoding: serverCapabilities.positionEncoding,
            fileName: (path as NSString).lastPathComponent
        )
        return MemberDeclarationsResult(declarations: declarations, text: text)
    }

    package func references(path: String, at position: BufferPosition) async throws -> [LSPLocation] {
        guard serverCapabilities.hasReferences else { return [] }
        let uri = DocumentURI(path: path)
        let params = ReferenceParams(uri: uri, position: lspPosition(position, in: uri))
        return DefinitionResult.locations(from: try await request("textDocument/references", params))
    }

    package func implementations(path: String, at position: BufferPosition) async throws -> [LSPLocation]? {
        guard serverCapabilities.hasImplementation else { return nil }
        let uri = DocumentURI(path: path)
        let params = TextDocumentPositionParams(uri: uri, position: lspPosition(position, in: uri))
        return DefinitionResult.locations(from: try await request("textDocument/implementation", params))
    }

    package func workspaceSymbols(matching query: String) async throws -> [WorkspaceSymbol]? {
        guard serverCapabilities.hasWorkspaceSymbol else { return nil }
        let result = try await request("workspace/symbol", WorkspaceSymbolParams(query: query))
        return WorkspaceSymbol.symbols(from: result)
    }

    package func willRenameFiles(_ renames: [FileRename]) async throws -> WorkspaceEdit {
        guard !serverCapabilities.willRenameFilters.isEmpty else { return WorkspaceEdit() }
        let result = try await request("workspace/willRenameFiles", RenameFilesParams(files: renames))
        if result.isNull { return WorkspaceEdit() }
        guard let edit = WorkspaceEdit(json: result) else {
            throw LSPError.protocolViolation("workspace/willRenameFiles answered with something other than an edit")
        }
        return edit
    }

    package func didRenameFiles(_ renames: [FileRename]) throws {
        guard !serverCapabilities.didRenameFilters.isEmpty else { return }
        try notify("workspace/didRenameFiles", RenameFilesParams(files: renames))
    }

    package func signatureHelp(
        path: String,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async throws -> SignatureHint? {
        guard serverCapabilities.hasSignatureHelp else { return nil }
        let uri = DocumentURI(path: path)
        let params = SignatureHelpParams(
            uri: uri,
            position: lspPosition(position, in: uri),
            trigger: trigger,
            character: character,
            isRetrigger: isRetrigger
        )
        return SignatureHint(result: try await request("textDocument/signatureHelp", params))
    }

    package func stop() async {
        guard !stopped else { return }
        stopped = true
        // A server that already died said so with `.failed`; only a running one reports its stop, and one
        // stopped while its program started, which says nothing else about it.
        if let channel, let connection {
            if await !connection.isClosed, await channel.isRunning() { report(.stopped(key, serial: serial)) }
        } else if currentState == .starting {
            report(.stopped(key, serial: serial))
        }
        for task in tasks { task.cancel() }
        tasks.removeAll()
        if let connection {
            // Polite shutdown per spec, all of it bounded by one deadline: a server that stopped
            // reading must not hold up closing the editor. Errors only mean it is already gone.
            for uri in documents.keys {
                try? connection.notify(
                    "textDocument/didClose",
                    params: JSONValue(encoding: TextDocumentParams(uri: uri))
                )
            }
            _ = await TimeLimit.run(within: spec.shutdownWait) {
                _ = try? await connection.request("shutdown", params: nil, timeout: nil)
                try? connection.notify("exit", params: nil)
            }
        }
        documents.removeAll()
        // Terminated whatever the polite phase did; a server that already exited is left alone.
        await shutDownProcess()
    }

    // MARK: - Requests

    private func request(_ method: String, _ params: some Encodable) async throws -> JSONValue {
        guard let connection, !stopped else { throw LSPError.notRunning }
        return try await connection.request(method, params: try JSONValue(encoding: params), timeout: spec.timeout)
    }

    /// Enqueues a notification synchronously, so document changes reach the server in the order
    /// this actor makes them.
    private func notify(_ method: String, _ params: some Encodable) throws {
        guard let connection, !stopped else { throw LSPError.notRunning }
        try connection.notify(method, params: try JSONValue(encoding: params))
    }

    private func lspPosition(_ position: BufferPosition, in uri: DocumentURI) -> LSPPosition {
        // Without the text the column cannot be converted; UTF-16 servers, the usual case, need no conversion.
        guard let text = documents[uri]?.text else {
            return LSPPosition(line: position.line, character: position.column)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let line = lines.indices.contains(position.line) ? String(lines[position.line]) : ""
        let character = serverCapabilities.positionEncoding.character(ofColumn: position.column, in: line)
        return LSPPosition(line: position.line, character: character)
    }

    /// Answers server requests that need the project: configuration sections and workspace folders.
    private static func answer(_ method: String, params: JSONValue?, settings: JSONValue?, root: String) -> JSONValue? {
        switch method {
        case "workspace/configuration":
            let items = params?["items"]?.arrayValue ?? [[:]]
            return .array(
                items.map { item in
                    let section = item["section"]?.stringValue ?? ""
                    let base = settings ?? [:]
                    return section.isEmpty ? base : base.value(atPath: section) ?? [:]
                }
            )
        case "workspace/semanticTokens/refresh":
            return .null
        case "workspace/workspaceFolders":
            let name = (root as NSString).lastPathComponent
            return [["uri": .string(DocumentURI(path: root).rawValue), "name": .string(name)]]
        default:
            return nil
        }
    }

    // MARK: - Notifications and readiness

    private func handle(_ notification: RPCNotification) {
        switch notification.method {
        case "$/progress":
            guard let params = notification.params, let progress = try? params.decode(ProgressParams.self) else {
                return
            }
            handleProgress(progress)
        case "textDocument/publishDiagnostics":
            guard var params = try? notification.params?.decode(PublishDiagnosticsParams.self),
                let document = documents[params.uri],
                !params.isStale(sent: document.version)
            else { return }
            // Parsed here, off the main actor: the grammar reads the whole file.
            params.diagnostics = DeclarationNames.narrowingUnused(
                params.diagnostics,
                text: document.text,
                path: params.uri.path ?? "",
                encoding: serverCapabilities.positionEncoding
            )
            report(.diagnostics(key, params, text: document.text))
        case let method where method == spec.busyNotification:
            serverSaysIndexing = true
            setState(.indexing(percent: nil, title: "", message: ""))
        case let method where method == spec.readyNotification:
            serverSaysIndexing = false
            setState(.ready)
        default:
            break
        }
    }

    private func handleProgress(_ progress: ProgressParams) {
        let value = progress.value
        switch value.kind {
        case .begin:
            openProgress[progress.token] = ProgressWords(title: value.title ?? "")
            serverSaysIndexing = true
        case .end:
            // gopls runs several tasks ("Setting up workspace", "Loading packages"); ready means
            // the last of them ended, or a definition would be asked of a still-loading server.
            openProgress[progress.token] = nil
            guard openProgress.isEmpty else { return }
            serverSaysIndexing = false
            setState(.ready)
            return
        case .report, nil:
            break
        }
        guard currentState != .ready || serverSaysIndexing else { return }
        // A report carries only what changed: the title is the begin's, and a message or share left out stays.
        var words = openProgress[progress.token] ?? ProgressWords(title: "")
        if let message = value.message { words.message = message }
        if let percentage = value.percentage { words.percent = Int(percentage) }
        if openProgress[progress.token] != nil { openProgress[progress.token] = words }
        setState(.indexing(percent: words.percent, title: words.title, message: words.message))
    }

    private enum Readiness { case waiting, settled }

    /// One step of readiness watching: settles on ready, on a dead process, or after stop.
    private func checkReadiness() async -> Readiness {
        if stopped || currentState == .ready { return .settled }
        guard await isAlive() else {
            let reason = await failureReason(LSPError.serverExited("language server exited"))
            setState(.failed(reason: reason))
            return .settled
        }
        guard await probe() else { return .waiting }
        setState(.ready)
        return .settled
    }

    /// Whether the server answers requests.
    ///
    /// While it says it is indexing, asking is pointless: intelephense answers long before it
    /// finishes, and the answers are incomplete. After `stuckGrace` the probe is trusted anyway.
    private func probe() async -> Bool {
        if serverSaysIndexing, ContinuousClock.now - startedAt < Self.stuckGrace { return false }
        guard serverCapabilities.hasWorkspaceSymbol, let connection else { return true }
        do {
            _ = try await connection.request(
                "workspace/symbol",
                params: ["query": .string(Self.probeQuery)],
                timeout: Self.probeTimeout
            )
            return true
        } catch LSPError.timedOut {
            return false
        } catch LSPError.response(_, let error) {
            // Only this code means "not ready"; any other answer means the server is talking.
            return error.code != RPCResponseError.serverNotInitialized
        } catch {
            return false
        }
    }

    private func connectionEnded() async {
        guard !stopped else { return }
        let reason = await failureReason(LSPError.serverExited("language server exited"))
        Self.log.error("\(self.key.language) server exited", detail: reason)
        setState(.failed(reason: reason))
        // A connection can break while the process runs on (it closed its output, or sent a frame
        // that cannot be read); nobody would talk to it again, and its output would pile up.
        await channel?.stop()
    }

    private func failureReason(_ error: any Error) async -> String {
        let tail = await channel?.errorTail(waitingUpTo: .milliseconds(500)) ?? ""
        let base = ErrorText.of(error)
        return tail.isEmpty ? base : "\(base)\n\(tail)"
    }

    private func shutDownProcess() async {
        await connection?.close(.notRunning)
        await channel?.stop()
    }

    private func setState(_ state: LanguageServerState) {
        guard state != currentState else { return }
        // One failure per process: the readiness watch and the end of the connection can both see
        // the exit, with different reasons, and the editor counts each failure as a crash.
        if case .failed = currentState, case .failed = state { return }
        currentState = state
        if case .failed(let reason) = state {
            report(.failed(key, serial: serial, reason: reason))
        } else {
            report(.state(key, serial: serial, state))
        }
    }
}

/// What a server tells about one piece of its work through `$/progress`.
private struct ProgressWords {
    var title: String
    var message = ""
    var percent: Int?
}

/// A server's stdio as the JSON-RPC connection reads and writes it.
private struct ChannelTransport: RPCTransport {
    let channel: any LanguageServerChannel

    var incoming: AsyncStream<Data> { channel.output }

    func enqueue(_ data: Data) {
        channel.send(data)
    }
}
