import DrakkarModel

/// The gateway of a machine's connections (``ConnectionGateway``), this Mac's and a server's: one serves the agents in
/// the machine's panes, a run's own serves the agent of that automation.
///
/// What a call may do, how calls wait for one another, how a server is kept and what the agent reads is decided here;
/// the machine gives its connections with their values, starts the servers and runs `ssh`. A server starts at the first
/// call, stops after ``idleLimit`` without one, and starts again when its settings or a secret's value changed.
package actor MachineConnectionGateway: ConnectionGateway {
    /// How long a server is kept with no call.
    package static let idleLimit = Duration.seconds(600)
    /// How long one call may take for an agent in a pane: as long as for an automation's agent, a minute under the
    /// limit Claude Code puts on a silent call; the machine's listener keeps such a request open that long.
    package static let paneCallLimit = AutomationConnectionLimits.callLimit

    /// A server Drakkar talks to: one conversation takes one call at a time.
    private struct Session {
        /// What it was started with, values in: a change starts it again.
        let resolved: ResolvedConnection
        let channel: any MCPChannel
        var tools: [MCPTool]?
        var nextID = 100
        var lastCall: ContinuousClock.Instant
    }

    /// A call that waits for its turn; the turn is `false` for one whose caller went away.
    private struct Waiter {
        let id: Int
        let turn: CheckedContinuation<Bool, Never>
    }

    private let program: String
    private let connections: any GatewayConnections
    private let servers: any GatewayServers
    private let ssh: any GatewaySSH
    /// Where how each call went is kept for Settings › Connections; `nil` keeps it nowhere.
    private let journal: ConnectionCallJournal?
    private let log: DrakkarLog
    private let callLimit: Duration
    private let idleLimit: Duration
    private let clock = ContinuousClock()
    private var sessions: [String: Session] = [:]
    /// The connections a call holds now, and the calls that wait for each, in turn.
    private var busy: Set<String> = []
    private var waiting: [String: [Waiter]] = [:]
    private var nextWaiter = 0
    private var reapers: [String: Task<Void, Never>] = [:]
    /// The servers' closes under way, which ``stopAll()`` waits for.
    private let closings = TaskBag()
    /// Whether ``stopAll()`` came: no server starts after it.
    private var isStopped = false
    /// The servers started and not yet answering `initialize`, which ``stopAll()`` closes too.
    private var starting: [Int: any MCPChannel] = [:]
    private var nextStart = 0

    /// Creates the gateway; nothing starts until a call. `program` is whose end stops the servers, as an agent reads it.
    package init(
        program: String,
        connections: any GatewayConnections,
        servers: any GatewayServers,
        ssh: any GatewaySSH,
        journal: ConnectionCallJournal?,
        log: DrakkarLog,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) {
        self.program = program
        self.connections = connections
        self.servers = servers
        self.ssh = ssh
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

    package func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        switch try await connections.connection(named: connection).kind {
        case .ssh: SSHExecTool.tools(of: connection, most: callLimit)
        case .mcpStdio, .mcpHTTP: try await serverTools(of: connection)
        case .secret: []
        }
    }

    package func call(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> MCPToolResult {
        let answer: CallAnswer
        do throws(ConnectionCallRefusal) {
            try await check(connection, tool: tool, for: caller)
            switch try await connections.connection(named: connection).kind {
            case .ssh:
                answer = await callSSH(connection, tool: tool, arguments: arguments, for: caller)
            case .mcpStdio, .mcpHTTP:
                answer = await callServer(connection, tool: tool, arguments: arguments)
            case .secret:
                let variable = ConnectionEnv.variable(of: connection)
                throw ConnectionCallRefusal(
                    "\(connection) is a plain secret, not a server: it is in your environment as $\(variable)."
                )
            }
        } catch {
            return .error(ErrorText.of(error))
        }
        await note(answer.outcome, of: connection, by: caller)
        return answer.result
    }

    /// Stops every server it keeps, side by side, starts none after, and returns once their processes are gone, those
    /// of servers closing already too.
    package func stopAll() async {
        isStopped = true
        for reaper in reapers.values { reaper.cancel() }
        reapers = [:]
        for channel in sessions.values.map(\.channel) + starting.values {
            closings.run { await channel.close() }
        }
        sessions = [:]
        starting = [:]
        await closings.ended()
    }

    /// The servers it keeps running, by name; for tests.
    package var running: [String] {
        sessions.keys.sorted()
    }

    /// How many calls wait for `connection` behind the one that holds it; for tests.
    package func callsWaiting(for connection: String) -> Int {
        waiting[connection]?.count ?? 0
    }

    // MARK: - How a call went

    /// What a call gave the agent, and whether it reached the connection.
    private struct CallAnswer {
        var result: MCPToolResult
        var outcome: CallOutcome

        init(_ result: MCPToolResult, _ outcome: CallOutcome) {
            self.result = result
            self.outcome = outcome
        }

        init(_ refusal: ConnectionCallRefusal) {
            self.init(.error(refusal.description), refusal.failure.map { .failed($0) } ?? .notTried)
        }

        /// A run of `ssh` that did not end.
        init(_ failure: SSHExecFailure) {
            let missed = failure.failure.map { CallOutcome.failed($0) } ?? .notTried
            self.init(.error(ErrorText.of(failure)), failure.reachedHost ? .reached : missed)
        }
    }

    /// Whether a call reached its connection: a tool's own error reached it, a refusal never tried.
    private enum CallOutcome {
        case reached
        case failed(ConnectionFailure)
        case notTried
    }

    /// Keeps how a call went for Settings › Connections, and writes a failure in the log.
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

    // MARK: - Who reaches what

    /// Refuses a connection `caller` may not reach, or a tool of it an automation did not turn on.
    private func check(
        _ connection: String,
        tool: String?,
        for caller: ConnectionCaller
    ) async throws(ConnectionCallRefusal) {
        switch caller {
        case .agent(let target, _):
            guard try await connections.reaches(connection, as: target) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
        case .automation(let tools, _):
            guard tools.contains(where: { $0.hasPrefix("\(connection).") }) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
            if let tool, !ConnectionCallTool.isOn(connection, tool, in: tools) {
                throw ConnectionCallTool.toolOff(connection, tool)
            }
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
            return CallAnswer(.error(SSHExecTool.unknownTool(tool, of: connection)), .notTried)
        }
        do throws(SSHExecFailure) {
            let asked = try SSHExecTool.command(in: arguments, most: callLimit).get()
            let result = try await ssh.exec(connection, command: asked.command, timeout: asked.timeout).get()
            return CallAnswer(SSHExecTool.answer(to: result), await outcome(of: result, on: connection))
        } catch {
            return CallAnswer(error)
        }
    }

    private func transfer(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> CallAnswer {
        let folders = caller.localFolder.map { SSHLocalFolders(own: $0, temporary: SSHLocalCopy.temporaryFolders) }
        do throws(SSHExecFailure) {
            let asked = try SSHFileTool.transfer(
                tool,
                in: arguments,
                most: callLimit,
                folders: folders,
                canonical: SSHLocalCopy.canonical
            ).get()
            let copied = try await ssh.transfer(connection, asked).get()
            return CallAnswer(
                SSHFileTool.answer(to: copied, of: asked, on: connection),
                await outcome(of: copied.result, on: connection)
            )
        } catch {
            return CallAnswer(error)
        }
    }

    /// Whether a run of `ssh` that ended with `result` reached the host of `connection`.
    private func outcome(of result: ProcessResult, on connection: String) async -> CallOutcome {
        guard let place = await ssh.place(of: connection),
            let failure = ConnectionFailure.sshCall(
                status: result.status,
                stderr: result.stderrText,
                place: place,
                answerSeconds: SSHExecTool.answerSeconds
            )
        else { return .reached }
        return .failed(failure)
    }

    // MARK: - MCP servers

    private func serverTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        guard await take(connection) else { throw ConnectionCallRefusal(ConnectionCallTool.stoppedWords) }
        defer { give(connection) }
        let session = try await session(of: connection)
        if let tools = session.tools { return tools }
        let firstID = nextIDs(MCPToolPages.limit, of: connection)
        let channel = session.channel
        do throws(MCPClientError) {
            let tools = try await withLimit { () throws(MCPClientError) in
                try await channel.listTools(firstID: firstID)
            }
            sessions[connection]?.tools = tools
            keep(connection)
            return tools
        } catch {
            await stop(connection)
            throw error.refusal(of: session.resolved)
        }
    }

    private func callServer(_ connection: String, tool: String, arguments: [String: JSONValue]) async -> CallAnswer {
        guard await take(connection) else {
            return CallAnswer(ConnectionCallRefusal(ConnectionCallTool.stoppedWords))
        }
        defer { give(connection) }
        let session: Session
        do throws(ConnectionCallRefusal) {
            session = try await self.session(of: connection)
        } catch {
            return CallAnswer(error)
        }
        let id = nextIDs(1, of: connection)
        let channel = session.channel
        do throws(MCPClientError) {
            let result = try await withLimit { () throws(MCPClientError) in
                try await channel.request(
                    id: id,
                    method: "tools/call",
                    params: ["name": .string(tool), "arguments": .object(arguments)]
                )
            }
            keep(connection)
            return CallAnswer(ConnectionCallTool.result(of: result), .reached)
        } catch {
            // A server that broke, took too long or was left halfway is started anew by the next call.
            await stop(connection)
            // ``stopAll()`` ended it: no failure of the server's.
            return CallAnswer((isStopped ? .cancelled : error).refusal(of: session.resolved))
        }
    }

    private func nextIDs(_ count: Int, of connection: String) -> Int {
        let first = sessions[connection]?.nextID ?? 0
        sessions[connection]?.nextID += count
        return first
    }

    /// The running server of `connection`, started when there is none or it was started with other settings.
    private func session(of connection: String) async throws(ConnectionCallRefusal) -> Session {
        let resolved = try await connections.resolved(named: connection)
        if let running = sessions[connection] {
            if running.resolved == resolved { return running }
            log.info("A connection's server starts again with its new settings")
            await stop(connection)
        }
        guard !isStopped else { throw stopping(connection) }
        let start = nextStart
        nextStart += 1
        do throws(MCPClientError) {
            let channel = try servers.makeChannel(for: resolved, timeout: callLimit)
            starting[start] = channel
            do throws(MCPClientError) {
                try await withLimit { [clientVersion = servers.clientVersion] () throws(MCPClientError) in
                    try await channel.initialize(clientVersion: clientVersion)
                }
            } catch {
                if starting.removeValue(forKey: start) != nil { await close(channel) }
                throw error
            }
            // ``stopAll()`` took it while it started, and closes it.
            guard starting.removeValue(forKey: start) != nil else { throw .notTried(stopping(connection).description) }
            let session = Session(resolved: resolved, channel: channel, lastCall: clock.now)
            sessions[connection] = session
            keep(connection)
            return session
        } catch {
            throw isStopped ? stopping(connection) : error.refusal(of: resolved)
        }
    }

    private func stopping(_ connection: String) -> ConnectionCallRefusal {
        ConnectionCallRefusal("\(program) is stopping: \(connection) does not start.")
    }

    /// Keeps the server of `connection` another ``idleLimit``.
    private func keep(_ connection: String) {
        guard sessions[connection] != nil else { return }
        sessions[connection]?.lastCall = clock.now
        reapers[connection]?.cancel()
        let limit = idleLimit
        reapers[connection] = Task { [weak self] in
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            await self?.stopIfIdle(connection)
        }
    }

    /// Stops the server of `connection` unless it is called: the call keeps it anew as it ends.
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
    private func close(_ channel: any MCPChannel) async {
        await closings.run { await channel.close() }.value
    }

    /// Runs `work`, failing it after ``callLimit``, or at once when the caller goes away.
    private func withLimit<Value: Sendable>(
        _ work: @escaping @Sendable () async throws(MCPClientError) -> Value
    ) async throws(MCPClientError) -> Value {
        let limit = callLimit
        let result = await TimeLimit.run(within: limit) { () async -> Result<Value, MCPClientError> in
            do throws(MCPClientError) {
                return .success(try await work())
            } catch {
                return .failure(error)
            }
        }
        if let result { return try result.get() }
        throw Task.isCancelled ? .cancelled : .timedOut(seconds: Int(limit.components.seconds))
    }

    // MARK: - One call at a time

    /// Waits for a turn, which ``give(_:)`` ends; `false`, with none taken, when the caller went away first: a call
    /// nobody waits for must neither run nor stop the server others call.
    private func take(_ connection: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard busy.contains(connection) else {
            busy.insert(connection)
            return true
        }
        let id = nextWaiter
        nextWaiter += 1
        let isTaken = await withTaskCancellationHandler {
            await withCheckedContinuation { turn in
                guard !Task.isCancelled else { return turn.resume(returning: false) }
                waiting[connection, default: []].append(Waiter(id: id, turn: turn))
            }
        } onCancel: {
            Task { await self.leave(connection, id) }
        }
        guard isTaken, Task.isCancelled else { return isTaken }
        give(connection)
        return false
    }

    private func give(_ connection: String) {
        guard let next = waiting[connection]?.first else {
            busy.remove(connection)
            return
        }
        drop(next, of: connection)
        next.turn.resume(returning: true)
    }

    private func leave(_ connection: String, _ id: Int) {
        guard let waiter = waiting[connection]?.first(where: { $0.id == id }) else { return }
        drop(waiter, of: connection)
        waiter.turn.resume(returning: false)
    }

    private func drop(_ waiter: Waiter, of connection: String) {
        waiting[connection]?.removeAll { $0.id == waiter.id }
        if waiting[connection]?.isEmpty == true { waiting[connection] = nil }
    }
}
