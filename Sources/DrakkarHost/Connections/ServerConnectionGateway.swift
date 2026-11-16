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
    /// How long one call may take for an agent of a pane: its request to the daemon ends at 120 seconds.
    package static let paneCallLimit = Duration.seconds(100)

    private struct Session {
        var reached: ServerAutomationConnections.Reached
        var values: [String]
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

    /// Creates the gateway; nothing starts until a call.
    ///
    /// - Parameters:
    ///   - connections: The connections the server keeps.
    ///   - processes: Runs the servers, `curl` and `ssh`.
    ///   - environment: What a stdio server's environment starts from, cleared of what reads as a secret.
    ///   - folder: Where a stdio server runs and a call's files are written.
    ///   - home: The home folder a key's `~/` names.
    ///   - callLimit: How long one call may take.
    ///   - idleLimit: How long a server is kept without a call.
    package init(
        connections: ServerAutomationConnections,
        processes: any ProcessRunner,
        environment: [String: String],
        folder: URL,
        home: String,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) {
        self.connections = connections
        self.processes = processes
        self.environment = environment
        self.folder = folder
        self.home = home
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
        guard case .automation(let tools) = caller else { return all }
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
            return .error(error.description)
        }
        switch reached {
        case .ssh:
            return await exec(connection, tool: tool, arguments: arguments)
        case .stdio, .http:
            return await callServer(connection, tool: tool, arguments: arguments)
        case .secret:
            let variable = ConnectionEnv.variable(of: connection)
            return .error("\(connection) is a plain secret, not a server: it is in your environment as $\(variable).")
        }
    }

    /// The tools of a kept MCP server or SSH host whoever may call it, for listing what automations can turn on.
    package func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        switch try await reach(connection).kind {
        case .ssh: return [SSHExecTool.tool(of: connection, most: callLimit)]
        case .stdio, .http: return try await serverTools(of: connection)
        case .secret: return []
        }
    }

    /// Stops every server it keeps.
    package func stopAll() async {
        for name in Array(sessions.keys) { await stop(name) }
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
        case .agent(let target):
            let binding: ConnectionBinding?
            do throws(AutomationConnectionRefusal) {
                binding = try await connections.binding(of: connection)
            } catch {
                throw ConnectionCallRefusal(error.description)
            }
            guard let binding, binding.includes(target, by: SyncedConnection.rootKey) else {
                throw ConnectionCallTool.notYours(connection)
            }
        case .automation(let tools):
            let prefix = "\(connection)."
            guard tools.contains(where: { $0.hasPrefix(prefix) }) else {
                throw ConnectionCallTool.notYours(connection, isAutomation: true)
            }
            if let tool, !ConnectionCallTool.isOn(connection, tool, in: tools) {
                throw ConnectionCallTool.toolOff(connection, tool)
            }
        }
    }

    private func reach(_ connection: String) async throws(ConnectionCallRefusal) -> (
        kind: ServerAutomationConnections.Reached, values: [String]
    ) {
        do throws(AutomationConnectionRefusal) {
            return try await connections.reached(connection, environment: environment)
        } catch {
            throw ConnectionCallRefusal(error.description)
        }
    }

    // MARK: - SSH

    private func exec(_ connection: String, tool: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        guard tool == SSHExecTool.toolName else {
            return .error("\(connection) has one tool, \(SSHExecTool.toolName).")
        }
        switch SSHExecTool.command(in: arguments, most: callLimit) {
        case .failure(let refusal):
            return .error(refusal.description)
        case .success(let asked):
            let result = await connections.exec(
                connection,
                command: asked.command,
                timeout: asked.timeout,
                processes: processes,
                home: home
            )
            switch result {
            case .success(let result): return SSHExecTool.answer(to: result)
            case .failure(let failure): return .error(failure.description)
            }
        }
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
            throw ConnectionCallRefusal(Self.hiding(session.values, in: error.description))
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

    private func callServer(_ connection: String, tool: String, arguments: [String: JSONValue]) async -> MCPToolResult {
        await take(connection)
        defer { give(connection) }
        var session: Session
        do throws(ConnectionCallRefusal) {
            session = try await self.session(of: connection)
        } catch {
            return .error(error.description)
        }
        let id = session.nextID
        session.nextID += 1
        sessions[connection] = session
        let channel = session.channel
        do throws(ConnectionCallRefusal) {
            let result = try await withLimit { () throws(ConnectionCallRefusal) in
                try await channel.request(
                    id: id,
                    method: "tools/call",
                    params: ["name": .string(tool), "arguments": .object(arguments)]
                )
            }
            note(connection)
            var answer = ConnectionCallTool.result(of: result)
            answer.text = Self.hiding(session.values, in: answer.text)
            return answer
        } catch {
            await stop(connection)
            return .error(Self.hiding(session.values, in: error.description))
        }
    }

    /// The running server of `connection`, started when there is none or it was started with other settings.
    private func session(of connection: String) async throws(ConnectionCallRefusal) -> Session {
        let reached = try await reach(connection)
        if let running = sessions[connection] {
            if running.reached == reached.kind { return running }
            await stop(connection)
        }
        let channel: any HostMCPChannel
        switch reached.kind {
        case .stdio(let server):
            channel = HostStdioChannel(server: server, environment: server.env, directory: folder, processes: processes)
        case .http(let server):
            channel = HostHTTPChannel(server: server, processes: processes, timeout: callLimit, folder: folder)
        case .ssh, .secret:
            throw ConnectionCallRefusal("\(connection) is not an MCP server.")
        }
        do throws(ConnectionCallRefusal) {
            _ = try await withLimit { () throws(ConnectionCallRefusal) in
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
            await channel.close()
            throw ConnectionCallRefusal(Self.hiding(reached.values, in: error.description))
        }
        let session = Session(reached: reached.kind, values: reached.values, channel: channel, lastCall: clock.now)
        sessions[connection] = session
        note(connection)
        return session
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
        await session.channel.close()
    }

    private func withLimit<Value: Sendable>(
        _ work: @escaping @Sendable () async throws(ConnectionCallRefusal) -> Value
    ) async throws(ConnectionCallRefusal) -> Value {
        let limit = callLimit
        let result = await withTaskGroup(of: Result<Value, ConnectionCallRefusal>?.self) { group in
            group.addTask {
                do throws(ConnectionCallRefusal) {
                    return .success(try await work())
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let result else {
            throw ConnectionCallRefusal("The server did not answer within \(limit.components.seconds) seconds.")
        }
        return try result.get()
    }

    /// `text` with each value hidden: a server's words may quote what it was started with.
    private static func hiding(_ values: [String], in text: String) -> String {
        values.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.reduce(text) { $0.replacing($1, with: "••••") }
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
