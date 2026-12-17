import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A server's gateway of connections (``ConnectionGateway``), on the copy of the Mac's connections it keeps: the
/// daemon's serves the agents of its panes, a run's own serves the agent of that automation.
///
/// It fills the secrets in from the values the Mac sent, keeps a stdio server's process while calls come, stops it
/// after ``idleLimit`` without one, and starts it again when its settings or a value changed. An HTTP server is
/// reached through `curl`; an SSH host with the key at this server's path for it.
package actor ServerConnectionGateway: ConnectionGateway {
    /// How long a server is kept with no call.
    package static let idleLimit = Duration.seconds(600)
    /// How long one call may take for an agent of a pane: as long as for an automation's agent, a minute under the
    /// limit Claude Code puts on a silent call; the daemon's listener sets tool calls no deadline of its own.
    package static let paneCallLimit = AutomationConnectionLimits.callLimit

    private struct Session {
        var reached: ServerAutomationConnections.Reached
        /// The values filled in, which the words of a failure must not show.
        var values: [String]
        /// Whether its config sends a key of its own, so a 401 refused the key.
        var sendsKey: Bool
        var channel: any HostMCPChannel
        var tools: [MCPTool]?
        var nextID = 100
        var lastCall: ContinuousClock.Instant
    }

    private let connections: ServerAutomationConnections
    private let processes: any ProcessRunner
    private let environment: [String: String]
    private let folder: URL
    private let home: String
    private let callLimit: Duration
    private let idleLimit: Duration
    private let clock = ContinuousClock()
    private var sessions: [String: Session] = [:]
    private var busy: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var reapers: [String: Task<Void, Never>] = [:]
    /// The servers' closes under way, which ``stopAll()`` waits for.
    private let closings = TaskBag()
    /// Whether ``stopAll()`` came: no server starts after it.
    private var isStopped = false
    /// The servers started and not yet answering `initialize`, which ``stopAll()`` closes too.
    private var starting: [Int: any HostMCPChannel] = [:]
    private var nextStart = 0
    /// Where how each call went is kept for the Mac; `nil` keeps it nowhere.
    private let journal: ServerConnectionCalls?
    private let log: DrakkarLog

    /// Creates the gateway; nothing starts until a call.
    ///
    /// - Parameters:
    ///   - connections: The connections the server keeps.
    ///   - processes: Runs the servers, `curl` and `ssh`.
    ///   - environment: What a stdio server's environment starts from, cleared of what reads as a secret.
    ///   - folder: Where a stdio server runs and a call's files are written.
    ///   - home: The home folder a key's `~/` names.
    ///   - journal: Where how each call went is kept.
    ///   - log: Where a failed call is told.
    ///   - callLimit: How long one call may take.
    ///   - idleLimit: How long a server is kept without a call.
    package init(
        connections: ServerAutomationConnections,
        processes: any ProcessRunner,
        environment: [String: String],
        folder: URL,
        home: String,
        journal: ServerConnectionCalls? = nil,
        log: DrakkarLog = .silent,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) {
        self.connections = connections
        self.processes = processes
        self.environment = environment
        self.folder = folder
        self.home = home
        self.journal = journal
        self.log = log
        self.callLimit = callLimit
        self.idleLimit = idleLimit
    }

    // MARK: - ConnectionGateway

    package func tools(
        of connection: String,
        for caller: ConnectionCaller
    ) async throws(ConnectionCallRefusal) -> [MCPTool] {
        try await check(connection, tool: nil, for: caller)
        let all = try await listedTools(of: connection)
        guard case .automation(let tools, _) = caller else { return all }
        return all.filter { ConnectionCallTool.isOn(connection, $0.name, in: tools) }
    }

    package func call(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> MCPToolResult {
        let reached: ServerAutomationConnections.Reached
        do throws(ConnectionCallRefusal) {
            try await check(connection, tool: tool, for: caller)
            reached = try await reach(connection).kind
        } catch {
            return .error(ErrorText.of(error))
        }
        let answer: CallAnswer
        switch reached {
        case .ssh:
            answer = await callSSH(connection, tool: tool, arguments: arguments, for: caller)
        case .stdio, .http:
            answer = await callServer(connection, tool: tool, arguments: arguments)
        case .secret:
            let variable = ConnectionEnv.variable(of: connection)
            return .error("\(connection) is a plain secret, not a server: it is in your environment as $\(variable).")
        }
        await note(answer.outcome, of: connection, by: caller)
        return answer.result
    }

    /// What a call gave the agent, and whether it reached the connection.
    private struct CallAnswer {
        var result: MCPToolResult
        var outcome: CallOutcome
    }

    /// Whether a call reached its connection: a tool's own error reached it, a refusal never tried.
    private enum CallOutcome {
        case reached
        case failed(ConnectionFailure)
        case notTried

        /// The outcome of a call that ended with `refusal`.
        init(_ refusal: ConnectionCallRefusal) {
            self = refusal.failure.map { .failed($0) } ?? .notTried
        }
    }

    /// Keeps how a call went for the Mac, and writes a failure in the log.
    private func note(_ outcome: CallOutcome, of connection: String, by caller: ConnectionCaller) async {
        let label = caller.label(agent: AgentKind.defaultAgent.name)
        switch outcome {
        case .reached:
            await journal?.note(connection, failure: nil, caller: label)
        case .failed(let failure):
            log.error("A connection call failed", error: failure, context: connection)
            await journal?.note(connection, failure: failure, caller: label)
        case .notTried:
            break
        }
    }

    /// The tools of a kept MCP server or SSH host whoever may call it, for listing what automations can turn on.
    package func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        switch try await reach(connection).kind {
        case .ssh: return SSHExecTool.tools(of: connection, most: callLimit)
        case .stdio, .http: return try await serverTools(of: connection)
        case .secret: return []
        }
    }

    /// Stops every server it keeps, side by side, starts none after, and returns once their processes are gone, those
    /// of servers closing already too.
    package func stopAll() async {
        isStopped = true
        for reaper in reapers.values { reaper.cancel() }
        reapers = [:]
        for session in sessions.values {
            let channel = session.channel
            closings.run { await channel.close() }
        }
        sessions = [:]
        for channel in starting.values {
            closings.run { await channel.close() }
        }
        starting = [:]
        await closings.ended()
    }

    /// The servers it keeps running, by name; for tests.
    package var running: [String] {
        sessions.keys.sorted()
    }

    // MARK: - Who reaches what

    private func check(_ connection: String, tool: String?, for caller: ConnectionCaller)
        async
        throws(ConnectionCallRefusal)
    {
        switch caller {
        case .agent(let target, _):
            let binding: ConnectionBinding?
            do throws(AutomationConnectionRefusal) {
                binding = try await connections.binding(of: connection)
            } catch {
                throw ConnectionCallRefusal(ErrorText.of(error))
            }
            guard let binding, binding.includes(target, by: SyncedConnection.rootKey) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
        case .automation(let tools, _):
            let prefix = "\(connection)."
            guard tools.contains(where: { $0.hasPrefix(prefix) }) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
            if let tool, !ConnectionCallTool.isOn(connection, tool, in: tools) {
                throw ConnectionCallTool.toolOff(connection, tool)
            }
        }
    }

    private func reach(_ connection: String) async throws(ConnectionCallRefusal)
        -> ServerAutomationConnections.Reaching
    {
        do throws(AutomationConnectionRefusal) {
            return try await connections.reached(connection, environment: environment)
        } catch {
            throw ConnectionCallRefusal(ErrorText.of(error))
        }
    }

    // MARK: - SSH

    private func callSSH(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> CallAnswer {
        if SSHFileTool.names.contains(tool) {
            return await transfer(connection, tool: tool, arguments: arguments, for: caller)
        }
        guard tool == SSHExecTool.toolName else {
            return CallAnswer(result: .error(SSHExecTool.unknownTool(tool, of: connection)), outcome: .notTried)
        }
        switch SSHExecTool.command(in: arguments, most: callLimit) {
        case .failure(let refusal):
            return CallAnswer(result: .error(refusal.description), outcome: .notTried)
        case .success(let asked):
            let result = await connections.exec(
                connection,
                command: asked.command,
                timeout: asked.timeout,
                processes: processes,
                home: home
            )
            switch result {
            case .success(let result):
                return CallAnswer(
                    result: SSHExecTool.answer(to: result),
                    outcome: await outcome(of: result, on: connection)
                )
            case .failure(let failure):
                return CallAnswer(result: .error(ErrorText.of(failure)), outcome: Self.outcome(of: failure))
            }
        }
    }

    private func transfer(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> CallAnswer {
        let folders = caller.localFolder.map { SSHLocalFolders(own: $0, temporary: SSHLocalCopy.temporaryFolders) }
        let asked = SSHFileTool.transfer(
            tool,
            in: arguments,
            most: callLimit,
            folders: folders,
            canonical: SSHLocalCopy.canonical
        )
        switch asked {
        case .failure(let refusal):
            return CallAnswer(result: .error(refusal.description), outcome: .notTried)
        case .success(let asked):
            switch await connections.transfer(connection, asked, processes: processes, home: home) {
            case .success(let copied):
                return CallAnswer(
                    result: SSHFileTool.answer(to: copied, of: asked, on: connection),
                    outcome: await outcome(of: copied.result, on: connection)
                )
            case .failure(let failure):
                return CallAnswer(result: .error(ErrorText.of(failure)), outcome: Self.outcome(of: failure))
            }
        }
    }

    /// Whether a run of `ssh` that ended with `result` reached the host of `connection`.
    private func outcome(of result: ProcessResult, on connection: String) async -> CallOutcome {
        guard let place = await connections.sshPlace(of: connection),
            let failure = ConnectionFailure.sshCall(
                status: result.status,
                stderr: result.stderrText,
                place: place,
                answerSeconds: SSHTarget.answerSeconds
            )
        else { return .reached }
        return .failed(failure)
    }

    /// Whether a run of `ssh` that did not end reached its host.
    private static func outcome(of failure: SSHExecFailure) -> CallOutcome {
        failure.reachedHost ? .reached : failure.failure.map { .failed($0) } ?? .notTried
    }

    // MARK: - MCP servers

    private func serverTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        await take(connection)
        defer { give(connection) }
        var session = try await session(of: connection)
        if let tools = session.tools { return tools }
        var tools: [MCPTool] = []
        var cursor: String?
        do throws(ConnectionCallRefusal) {
            for _ in 0..<Self.pageLimit {
                let id = session.nextID
                session.nextID += 1
                let channel = session.channel
                let params: JSONValue? = cursor.map { ["cursor": .string($0)] }
                let result = try await withLimit { () throws(ConnectionCallRefusal) in
                    try await channel.request(id: id, method: "tools/list", params: params)
                }
                guard let listed = result["tools"]?.arrayValue else {
                    throw ConnectionCallRefusal("The server's list of tools can't be read.")
                }
                tools += listed.compactMap(Self.tool)
                cursor = result["nextCursor"]?.stringValue
                if cursor == nil { break }
            }
        } catch {
            await stop(connection)
            throw Self.hiding(error, session.values, sendsKey: session.sendsKey)
        }
        session.tools = tools
        sessions[connection] = session
        return tools
    }

    /// How many pages of `tools/list` are read.
    private static let pageLimit = 50

    private static func tool(_ value: JSONValue) -> MCPTool? {
        guard let name = value["name"]?.stringValue else { return nil }
        return MCPTool(
            name: name,
            description: value["description"]?.stringValue ?? "",
            inputSchema: value["inputSchema"] ?? [:]
        )
    }

    private func callServer(_ connection: String, tool: String, arguments: [String: JSONValue]) async -> CallAnswer {
        await take(connection)
        defer { give(connection) }
        var session: Session
        do throws(ConnectionCallRefusal) {
            session = try await self.session(of: connection)
        } catch {
            return CallAnswer(result: .error(ErrorText.of(error)), outcome: CallOutcome(error))
        }
        let id = session.nextID
        session.nextID += 1
        sessions[connection] = session
        let channel = session.channel
        do throws(ConnectionCallRefusal) {
            let result = try await withLimit(fix: Self.fix(of: session.reached)) { () throws(ConnectionCallRefusal) in
                try await channel.request(
                    id: id,
                    method: "tools/call",
                    params: ["name": .string(tool), "arguments": .object(arguments)]
                )
            }
            note(connection)
            return CallAnswer(result: ConnectionCallTool.result(of: result), outcome: .reached)
        } catch {
            await stop(connection)
            let failed = Self.hiding(error, session.values, sendsKey: session.sendsKey)
            return CallAnswer(result: .error(failed.description), outcome: CallOutcome(failed))
        }
    }

    /// What to do about a server of `kind` that was not reached.
    private static func fix(of kind: ServerAutomationConnections.Reached) -> String {
        switch kind {
        case .http: ConnectionFailure.httpServerFix
        case .stdio: ConnectionFailure.stdioServerFix
        case .ssh, .secret: ""
        }
    }

    /// `refusal` with `values` hidden in its words and its failure's; a 401 of a server whose config sends a key says
    /// the key was refused, whatever the sign-in.
    private static func hiding(
        _ refusal: ConnectionCallRefusal,
        _ values: [String],
        sendsKey: Bool
    ) -> ConnectionCallRefusal {
        let description = AutomationScriptSecrets(hidden: values).hiding(in: refusal.description)
        guard var failure = refusal.failure?.hiding(values) else { return ConnectionCallRefusal(description) }
        if failure.cause == .needsSignIn, sendsKey {
            failure = ConnectionFailure(
                .keyNotAccepted,
                detail: "The server answered 401: it did not take the key.",
                fix: "The key may be wrong or expired: set a new one."
            )
            return ConnectionCallRefusal(
                "The server did not take its key: ask the user to set a new one in Settings › Connections.",
                failure: failure
            )
        }
        return ConnectionCallRefusal(description, failure: failure)
    }

    /// The host's own sign-in the server of `connection` is sent, `nil` when its config sends a key of its own or a
    /// network in between could read the token.
    private func signIn(of connection: String, _ server: MCPHTTPServer, sendsKey: Bool) -> ServerSignInAccess? {
        guard !sendsKey, MCPOAuthAddress.isSecure(server.url) else { return nil }
        return ServerSignInAccess(
            connection: connection,
            serverURL: server.url,
            signIns: connections.signIns,
            poster: CurlSignInPoster(processes: processes, folder: folder)
        )
    }

    /// The running server of `connection`, started when there is none or it was started with other settings.
    private func session(of connection: String) async throws(ConnectionCallRefusal) -> Session {
        let reached = try await reach(connection)
        if let running = sessions[connection] {
            if running.reached == reached.kind { return running }
            await stop(connection)
        }
        guard !isStopped else { throw Self.stopping(connection) }
        let channel: any HostMCPChannel
        switch reached.kind {
        case .stdio(let server):
            channel = HostStdioChannel(server: server, environment: server.env, directory: folder, processes: processes)
        case .http(let server):
            channel = HostHTTPChannel(
                server: server,
                signIn: signIn(of: connection, server, sendsKey: reached.sendsKey),
                processes: processes,
                timeout: callLimit,
                folder: folder
            )
        case .ssh, .secret:
            throw ConnectionCallRefusal("\(connection) is not an MCP server.")
        }
        let start = nextStart
        nextStart += 1
        starting[start] = channel
        do throws(ConnectionCallRefusal) {
            _ = try await withLimit(fix: Self.fix(of: reached.kind)) { () throws(ConnectionCallRefusal) in
                try await channel.request(
                    id: 1,
                    method: "initialize",
                    params: [
                        "protocolVersion": .string(MCPProtocol.supportedVersions[0]),
                        "capabilities": [:],
                        "clientInfo": ["name": "Drakkar", "version": "0"],
                    ]
                )
            }
            try await channel.notify(method: "notifications/initialized")
        } catch {
            guard starting.removeValue(forKey: start) != nil else { throw Self.stopping(connection) }
            await close(channel)
            throw Self.hiding(error, reached.values, sendsKey: reached.sendsKey)
        }
        // ``stopAll()`` took it while it started, and closes it.
        guard starting.removeValue(forKey: start) != nil else { throw Self.stopping(connection) }
        let session = Session(
            reached: reached.kind,
            values: reached.values,
            sendsKey: reached.sendsKey,
            channel: channel,
            lastCall: clock.now
        )
        sessions[connection] = session
        note(connection)
        return session
    }

    private static func stopping(_ connection: String) -> ConnectionCallRefusal {
        ConnectionCallRefusal("drakkar-host is stopping: \(connection) does not start.")
    }

    private func note(_ connection: String) {
        guard sessions[connection] != nil else { return }
        sessions[connection]?.lastCall = clock.now
        reapers[connection]?.cancel()
        let limit = idleLimit
        reapers[connection] = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            await self?.stopIfIdle(connection)
        }
    }

    private func stopIfIdle(_ connection: String) async {
        guard let session = sessions[connection], !busy.contains(connection),
            clock.now - session.lastCall >= idleLimit
        else { return }
        await stop(connection)
    }

    private func stop(_ connection: String) async {
        reapers.removeValue(forKey: connection)?.cancel()
        guard let session = sessions.removeValue(forKey: connection) else { return }
        await close(session.channel)
    }

    /// Closes `channel` and returns once its server is gone; ``stopAll()`` waits for it too.
    private func close(_ channel: any HostMCPChannel) async {
        let (closed, done) = AsyncStream.makeStream(of: Void.self)
        closings.run {
            await channel.close()
            done.finish()
        }
        for await _ in closed {}
    }

    /// Runs `work`, failing it after ``callLimit``.
    ///
    /// - Parameters:
    ///   - fix: What to do about a server that did not answer in time.
    ///   - work: The work.
    /// - Returns: What `work` gave.
    /// - Throws: ``ConnectionCallRefusal``: `work`'s, or one of a server that did not answer in time.
    private func withLimit<Value: Sendable>(
        fix: String = "",
        _ work: @escaping @Sendable () async throws(ConnectionCallRefusal) -> Value
    ) async throws(ConnectionCallRefusal) -> Value {
        let limit = callLimit
        let result = await TimeLimit.run(within: limit) { () async -> Result<Value, ConnectionCallRefusal> in
            do throws(ConnectionCallRefusal) {
                return .success(try await work())
            } catch {
                return .failure(error)
            }
        }
        guard let result else {
            let seconds = Int(limit.components.seconds)
            throw ConnectionCallRefusal(
                "The server did not answer within \(seconds) seconds.",
                failure: ConnectionFailure(
                    .noAnswer(seconds: seconds),
                    detail: "The server did not answer within \(seconds) s.",
                    fix: fix
                )
            )
        }
        return try result.get()
    }

    // MARK: - One call at a time

    private func take(_ connection: String) async {
        guard busy.contains(connection) else {
            busy.insert(connection)
            return
        }
        await withCheckedContinuation { waiting[connection, default: []].append($0) }
    }

    private func give(_ connection: String) {
        if var queue = waiting[connection], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[connection] = queue.isEmpty ? nil : queue
            next.resume()
        } else {
            busy.remove(connection)
        }
    }
}
