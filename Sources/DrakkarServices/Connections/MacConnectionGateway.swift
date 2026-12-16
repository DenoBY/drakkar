import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// This Mac's gateway of connections (``ConnectionGateway``): the app's serves the agents in panes, a run's own serves
/// the agent of that automation.
///
/// It reads only the last allowed config, fills the secrets in from Keychain, and keeps a stdio server's process while
/// calls come: the server starts at the first call, stops after ``idleLimit`` without one, and starts again when its
/// settings or a secret's value changed. An SSH host is reached by ``SSHConnectionRunner``, its key never leaving
/// Drakkar.
package actor MacConnectionGateway: ConnectionGateway {
    /// How long a server is kept with no call.
    package static let idleLimit = Duration.seconds(600)
    /// How long one call may take for an agent in a pane: as long as for an automation's agent, a minute under the
    /// limit Claude Code puts on a silent call; the hook server keeps such a request open that long.
    package static let paneCallLimit = AutomationConnectionLimits.callLimit

    private static let log = DrakkarLog(.automations)

    /// A server Drakkar talks to, and the calls that wait for it: one conversation takes one call at a time.
    private struct Session {
        /// What it was started with, values in: a change starts it again.
        var resolved: ResolvedConnection
        var channel: any MCPChannel
        var tools: [MCPTool]?
        var nextID = 100
        var lastCall: ContinuousClock.Instant
    }

    private let config: ConnectionsConfig
    private let client: MCPClient
    private let ssh: SSHConnectionRunner
    private let idleLimit: Duration
    private let callLimit: Duration
    private let clock = ContinuousClock()
    private var sessions: [String: Session] = [:]
    /// The connections a call holds now, and the calls that wait for each, in turn.
    private var busy: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var reapers: [String: Task<Void, Never>] = [:]
    /// Where how each call went is kept for Settings › Connections; `nil` keeps it nowhere.
    private let journal: ConnectionCallJournal?

    /// Creates the gateway; nothing starts until a call.
    ///
    /// - Parameters:
    ///   - config: The connections, whose Keychain refuses dialogs in a process that runs in the background.
    ///   - client: Talks to the servers: where a stdio server runs and with what environment.
    ///   - ssh: Runs a command on an SSH host.
    ///   - journal: Where how each call went is kept.
    ///   - callLimit: How long one call may take.
    ///   - idleLimit: How long a server is kept without a call.
    package init(
        config: ConnectionsConfig,
        client: MCPClient,
        ssh: SSHConnectionRunner,
        journal: ConnectionCallJournal? = nil,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) {
        self.config = config
        self.client = client.with(timeout: callLimit).signingIn(with: config.signIns)
        self.ssh = ssh
        self.journal = journal
        self.callLimit = callLimit
        self.idleLimit = idleLimit
    }

    /// Creates the gateway of the data folder `folder`: its ssh and its journal of calls are the folder's.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's data folder.
    ///   - config: The connections.
    ///   - client: Talks to the servers.
    ///   - processes: Runs `ssh`.
    package init(folder: AppSupportFolder, config: ConnectionsConfig, client: MCPClient, processes: any ProcessRunner) {
        self.init(
            config: config,
            client: client,
            ssh: SSHConnectionRunner(folder: folder, connections: config, processes: processes),
            journal: ConnectionCallJournal(folder: folder)
        )
    }

    // MARK: - ConnectionGateway

    package func tools(
        of connection: String,
        for caller: ConnectionCaller
    ) async throws(ConnectionCallRefusal) -> [MCPTool] {
        let allowed = try await reach(connection, tool: nil, for: caller)
        let all: [MCPTool]
        switch allowed.kind {
        case .ssh:
            all = SSHExecTool.tools(of: connection, most: callLimit)
        case .mcpStdio, .mcpHTTP:
            all = try await serverTools(of: connection)
        case .secret:
            all = []
        }
        guard case .automation(let tools, _) = caller else { return all }
        return all.filter { ConnectionCallTool.isOn(connection, $0.name, in: tools) }
    }

    package func call(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> MCPToolResult {
        let allowed: Connection
        do throws(ConnectionCallRefusal) {
            allowed = try await reach(connection, tool: tool, for: caller)
        } catch {
            return .error(error.description)
        }
        let answer: CallAnswer
        switch allowed.kind {
        case .ssh(let server):
            answer = await callSSH(connection, server: server, tool: tool, arguments: arguments, for: caller)
        case .mcpStdio, .mcpHTTP:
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
    }

    /// Keeps how a call went for Settings › Connections, and writes a failure in the log.
    private func note(_ outcome: CallOutcome, of connection: String, by caller: ConnectionCaller) async {
        let label = caller.label(agent: AgentKind.defaultAgent.name)
        switch outcome {
        case .reached:
            await journal?.note(connection, failure: nil, caller: label)
        case .failed(let failure):
            Self.log.error("A connection call failed", error: failure, context: connection)
            await journal?.note(connection, failure: failure, caller: label)
        case .notTried:
            break
        }
    }

    /// The tools of an allowed MCP server or SSH host whoever may call it, for listing what automations can turn on.
    ///
    /// - Throws: ``ConnectionCallRefusal`` when it was never allowed or its server does not answer.
    package func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        let allowed: Connection
        do throws(ConnectionRefusal) {
            allowed = try await config.allowedConnection(named: connection)
        } catch {
            throw ConnectionCallRefusal(error.description)
        }
        switch allowed.kind {
        case .ssh: return SSHExecTool.tools(of: connection, most: callLimit)
        case .mcpStdio, .mcpHTTP: return try await serverTools(of: connection)
        case .secret: return []
        }
    }

    /// Stops every server it keeps, as the app quits.
    package func stopAll() async {
        for name in Array(sessions.keys) { await stop(name) }
    }

    /// The servers it keeps running, by name; for tests.
    package var running: [String] {
        sessions.keys.sorted()
    }

    // MARK: - Who reaches what

    /// The last allowed config of `connection`, when `caller` may reach it.
    private func reach(
        _ connection: String,
        tool: String?,
        for caller: ConnectionCaller
    ) async throws(ConnectionCallRefusal) -> Connection {
        let snapshot = await config.snapshot()
        switch caller {
        case .agent(let target, _):
            guard snapshot.entry(named: connection) != nil, snapshot.reaches(connection, as: .agent(target)) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
        case .automation(let tools, _):
            let prefix = "\(connection)."
            guard snapshot.entry(named: connection) != nil, tools.contains(where: { $0.hasPrefix(prefix) }) else {
                throw ConnectionCallTool.notYours(connection, of: caller)
            }
            if let tool, !ConnectionCallTool.isOn(connection, tool, in: tools) {
                throw ConnectionCallTool.toolOff(connection, tool)
            }
        }
        do throws(ConnectionRefusal) {
            return try await config.allowedConnection(named: connection)
        } catch {
            throw ConnectionCallRefusal(error.description)
        }
    }

    // MARK: - SSH

    private func callSSH(
        _ connection: String,
        server: SSHServer,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> CallAnswer {
        if SSHFileTool.names.contains(tool) {
            return await transfer(connection, server: server, tool: tool, arguments: arguments, for: caller)
        }
        guard tool == SSHExecTool.toolName else {
            return CallAnswer(result: .error(SSHExecTool.unknownTool(tool, of: connection)), outcome: .notTried)
        }
        switch SSHExecTool.command(in: arguments, most: callLimit) {
        case .failure(let refusal):
            return CallAnswer(result: .error(refusal.description), outcome: .notTried)
        case .success(let asked):
            do throws(SSHExecError) {
                let result = try await ssh.exec(connection: connection, command: asked.command, timeout: asked.timeout)
                return CallAnswer(result: SSHExecTool.answer(to: result), outcome: Self.outcome(of: result, on: server))
            } catch {
                return CallAnswer(result: .error(error.description), outcome: Self.outcome(of: error))
            }
        }
    }

    private func transfer(
        _ connection: String,
        server: SSHServer,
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
            do throws(SSHExecError) {
                let copied = try await ssh.transfer(connection: connection, asked)
                return CallAnswer(
                    result: SSHFileTool.answer(to: copied, of: asked, on: connection),
                    outcome: Self.outcome(of: copied.result, on: server)
                )
            } catch {
                return CallAnswer(result: .error(error.description), outcome: Self.outcome(of: error))
            }
        }
    }

    /// Whether a run of `ssh` that ended with `result` reached `server`.
    private static func outcome(of result: ProcessResult, on server: SSHServer) -> CallOutcome {
        let failure = ConnectionFailure.sshCall(
            status: result.status,
            stderr: result.stderrText,
            place: SSHConnectionRunner.place(of: server),
            answerSeconds: SSHKnownHosts.answerSeconds
        )
        return failure.map { .failed($0) } ?? .reached
    }

    /// Whether a run of `ssh` that ended with `error` reached its host.
    private static func outcome(of error: SSHExecError) -> CallOutcome {
        switch error {
        case .hostNotConfirmed: .failed(.notTrusted)
        case .failed(let failure): .failed(failure)
        case .timedOut(let timeout):
            SSHExecTool.reachedHost(stoppedAt: timeout, signInSeconds: SSHKnownHosts.answerSeconds)
                ? .reached : .notTried
        case .refused, .notSSH, .cancelled, .local: .notTried
        }
    }

    // MARK: - MCP servers

    /// Why a server could not be had: the call was refused, or the server did not start or answer.
    private enum SessionError: Error {
        case refused(ConnectionCallRefusal)
        case failed(MCPClientError, ResolvedConnection)

        var refusal: ConnectionCallRefusal {
            switch self {
            case .refused(let refusal): refusal
            case .failed(let error, let resolved):
                ConnectionCallRefusal(MacConnectionGateway.words(of: error, hiding: resolved.secrets))
            }
        }
    }

    private func serverTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        await take(connection)
        defer { give(connection) }
        var session: Session
        do throws(SessionError) {
            session = try await self.session(of: connection)
        } catch {
            throw error.refusal
        }
        if let tools = session.tools { return tools }
        do throws(MCPClientError) {
            let id = session.nextID
            session.nextID += Self.pageIDs
            let channel = session.channel
            let tools = try await withLimit { [client] () throws(MCPClientError) in
                try await client.listTools(over: channel, firstID: id)
            }
            session.tools = tools
            sessions[connection] = session
            return tools
        } catch {
            await stop(connection)
            throw ConnectionCallRefusal(Self.words(of: error, hiding: session.resolved.secrets))
        }
    }

    /// The ids one read of `tools/list` may take, a page each.
    private static let pageIDs = 50

    private func callServer(_ connection: String, tool: String, arguments: [String: JSONValue]) async -> CallAnswer {
        await take(connection)
        defer { give(connection) }
        var session: Session
        do throws(SessionError) {
            session = try await self.session(of: connection)
        } catch {
            switch error {
            case .refused(let refusal):
                return CallAnswer(result: .error(refusal.description), outcome: .notTried)
            case .failed(let failure, let resolved):
                return CallAnswer(
                    result: .error(Self.words(of: failure, hiding: resolved.secrets)),
                    outcome: .failed(failure.failure(of: resolved.connection.kind, hiding: resolved.secrets))
                )
            }
        }
        let id = session.nextID
        session.nextID += 1
        sessions[connection] = session
        let channel = session.channel
        do throws(MCPClientError) {
            let result = try await withLimit { () throws(MCPClientError) in
                try await channel.request(
                    id: id,
                    method: "tools/call",
                    params: ["name": .string(tool), "arguments": .object(arguments)]
                )
            }
            note(connection)
            return CallAnswer(result: ConnectionCallTool.result(of: result), outcome: .reached)
        } catch {
            // A server that broke or took too long is started anew by the next call.
            await stop(connection)
            let resolved = session.resolved
            return CallAnswer(
                result: .error(Self.words(of: error, hiding: resolved.secrets)),
                outcome: .failed(error.failure(of: resolved.connection.kind, hiding: resolved.secrets))
            )
        }
    }

    /// The running server of `connection`, started when there is none or it was started with other settings.
    private func session(of connection: String) async throws(SessionError) -> Session {
        let resolved: ResolvedConnection
        do throws(ConnectionRefusal) {
            resolved = try await config.resolved(named: connection)
        } catch {
            throw .refused(ConnectionCallRefusal(error.description))
        }
        if let running = sessions[connection] {
            if running.resolved == resolved { return running }
            Self.log.info("A connection's server starts again with its new settings")
            await stop(connection)
        }
        let channel: any MCPChannel
        do throws(MCPClientError) {
            channel = try client.makeChannel(for: resolved)
        } catch {
            throw .failed(error, resolved)
        }
        do throws(MCPClientError) {
            try await withLimit { [client] () throws(MCPClientError) in try await client.initialize(over: channel) }
        } catch {
            await channel.close()
            throw .failed(error, resolved)
        }
        let session = Session(resolved: resolved, channel: channel, lastCall: clock.now)
        sessions[connection] = session
        note(connection)
        return session
    }

    /// Notes a call to `connection`, which keeps its server another ``idleLimit``.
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
        await session.channel.close()
    }

    /// Runs `work`, failing it after ``callLimit``.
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
        guard let result else { throw .timedOut(seconds: MCPClient.seconds(limit)) }
        return try result.get()
    }

    /// The words an agent gets for `error`, the connection's values hidden in what the server wrote.
    fileprivate static func words(of error: MCPClientError, hiding secrets: ConnectionSecretSet) -> String {
        switch error {
        case .needsSignIn: "Needs sign-in: ask the user to sign in in Settings › Connections."
        default: secrets.hiding(in: error.text)
        }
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
