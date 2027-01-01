import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

private let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

/// The hook of Claude Code's `name`, for what only its format tells.
private func hook(_ name: String, _ extra: String = "") -> [UInt8] {
    Array(#"{"session_id":"\#(session)","cwd":"/p","hook_event_name":"\#(name)"\#(extra)}"#.utf8)
}

private func hookRequest(_ route: HookRoute, agentID: String?, body: [UInt8]) -> HookRequest {
    HookRequest(route: route, agent: .claude, agentID: agentID, body: body)
}

@Suite("The agents of a server as their hooks tell")
struct HostAgentsTests {
    @Test(
        "A hook is an event of its agent and leaves the agent's status; its end drops the agent",
        arguments: AgentUnderTest.all
    )
    func hooks(agent: AgentUnderTest) throws {
        var agents = HostAgents(adapters: agent.adapters(claude: InProcessHost.noClaude))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let read = agents.read(agent.request(.prompt("hi"), session: session, pane: "pane-1"), at: now)
        let prompt = try #require(read)
        #expect(prompt.answer == .empty)
        guard case .event(let event) = try #require(prompt.notices.first) else {
            Issue.record("no event")
            return
        }
        #expect(event.agent == agent.kind)
        #expect(event.paneID == "pane-1" && event.sessionID == session && event.status == .working)
        #expect(agents.snapshot.map(\.status) == [.working] && agents.snapshot.map(\.agent) == [agent.kind])
        _ = agents.read(agent.request(.asksUser, session: session, pane: "pane-1"), at: now)
        #expect(agents.snapshot.map(\.status) == [.needsYou])
        _ = agents.read(agent.request(.turnEnded("Done."), session: session, pane: "pane-1"), at: now)
        #expect(agents.snapshot.map(\.status) == [.done])
        _ = agents.read(agent.request(.sessionEnded, session: session, pane: "pane-1"), at: now)
        #expect(agents.snapshot.isEmpty)
        let unreadable = HookRequest(route: .hook, agent: agent.kind, agentID: nil, body: Array("{}".utf8))
        #expect(agents.read(unreadable, at: now) == nil)
    }

    @Test(
        "A status line's input is the agent's usage, told once a change, and answered empty: the bar shows it",
        arguments: AgentUnderTest.all
    )
    func statusLine(agent: AgentUnderTest) throws {
        var agents = HostAgents(adapters: agent.adapters(claude: InProcessHost.noClaude))
        let line = agent.request(AgentUsage(sessionID: session, model: "Opus"), pane: "pane-1")
        let firstRead = agents.read(line, at: Date())
        let first = try #require(firstRead)
        #expect(first.notices.count == 1)
        #expect(first.answer == .empty)
        let againRead = agents.read(line, at: Date())
        let again = try #require(againRead)
        #expect(again.notices.isEmpty)
        #expect(agents.snapshot.first?.usage?.model == "Opus" && agents.snapshot.first?.agent == agent.kind)
    }

    @Test(
        "The engine tells the hook to subscribers of agents and keeps the agent for a snapshot",
        arguments: AgentUnderTest.all
    )
    func engineTellsTheHook(agent: AgentUnderTest) async throws {
        let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
        defer { try? FileManager.default.removeItem(at: claude) }
        let host = InProcessHost(claude: ClaudeFolders(root: claude), agent: agent)
        let answer = await host.engine.receiveHook(agent.request(.prompt("hi"), session: session, pane: "pane-1"))
        #expect(answer == .empty)
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "agents", name: "Agents"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
            Issue.record("No snapshot first")
            return
        }
        let records = try #require(snapshots.first?.payload).decode([AgentRecord].self)
        #expect(records.map(\.agentID) == ["pane-1"] && records.map(\.agent) == [agent.kind])
        #expect(records.first?.status == .working)
        _ = await host.engine.receiveHook(agent.request(.turnEnded("Done."), session: session, pane: "pane-1"))
        guard case .event(let event) = try await deliveries.next() else {
            Issue.record("No event of the hook")
            return
        }
        #expect(event.topic == .agents && event.key == "pane-1" && event.body.kind == "/hook")
        guard case .agentNotice(.event(let told), _) = event.body else {
            Issue.record("Not an agent's event")
            return
        }
        #expect(told.status == .done)
        await client.disconnect()
    }

    @Test(
        "A hook read for a hook server gives the events and the reply it holds; a gone session is forgotten",
        arguments: AgentUnderTest.all
    )
    func readForAHookServer(agent: AgentUnderTest) async throws {
        let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
        defer { try? FileManager.default.removeItem(at: claude) }
        let host = InProcessHost(claude: ClaudeFolders(root: claude), agent: agent)
        let receipt = await host.engine.readHook(agent.request(.prompt("hi"), session: session, pane: "pane-1"))
        #expect(receipt.answer == .empty)
        #expect(receipt.events.map(\.status) == [.working])
        #expect(receipt.reply == .empty)
        let start = await host.engine.readHook(agent.request(.sessionStarted, session: session, pane: "pane-1"))
        #expect(start.reply == .context)
        let edit = await host.engine.readHook(agent.request(.edits("/p/a"), session: session, pane: "pane-1"))
        #expect(edit.reply == .editCheck)
        let unreadable = HookRequest(route: .hook, agent: agent.kind, agentID: nil, body: Array("{}".utf8))
        #expect(await host.engine.readHook(unreadable).events == [])
        var agents = HostAgents(adapters: agent.adapters(claude: InProcessHost.noClaude))
        _ = agents.read(agent.request(.turnEnded("Done."), session: session, pane: "pane-1"), at: Date())
        agents.forget(session: session)
        #expect(agents.snapshot.isEmpty)
        #expect(try await Self.records(of: host).map(\.agentID) == ["pane-1"])
        await host.engine.forgetAgentSession(session)
        #expect(try await Self.records(of: host).isEmpty)
    }

    @Test(
        "A status line without a session is told every time; after a session's start the same usage is told again",
        arguments: AgentUnderTest.all
    )
    func statusLineTold(agent: AgentUnderTest) {
        var agents = HostAgents(adapters: agent.adapters(claude: InProcessHost.noClaude))
        for _ in 0..<2 {
            let read = agents.read(agent.request(AgentUsage(model: "Opus"), pane: "pane-1"), at: Date())
            #expect(read?.notices == [.usage(agentID: "pane-1", agent: agent.kind, AgentUsage(model: "Opus"))])
        }
        #expect(agents.snapshot.isEmpty)

        let line = agent.request(AgentUsage(sessionID: session, model: "Opus"), pane: "pane-1")
        func told() -> Int? { agents.read(line, at: Date())?.notices.count }
        #expect(told() == 1)
        #expect(told() == 0)
        // The agent started again in the pane without ending the last.
        _ = agents.read(agent.request(.sessionStarted, session: session, pane: "pane-1"), at: Date())
        #expect(told() == 1)
    }

    #if DEBUG
        @Test("A hook of an agent the host does not run is not read as another's")
        func hookOfAnAgentNotRun() async {
            let host = InProcessHost()
            #expect(host.engine.hookAgents == [.claude])
            let hook = AgentUnderTest.claude.hook(.prompt("hi"), session: session)
            let request = HookRequest(route: .hook, agent: .fake, agentID: "pane-1", body: hook)
            #expect(await host.engine.receiveHook(request) == .badRequest)
            #expect(await host.engine.turn(ofAgent: "pane-1") == nil)
        }
    #endif

    /// The agents the engine keeps, as a new client's snapshot of the `agents` topic gives them.
    private static func records(of host: InProcessHost) async throws -> [AgentRecord] {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "records", name: "Records"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        defer { Task { await client.disconnect() } }
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
        return try #require(snapshots.first?.payload).decode([AgentRecord].self)
    }

    @Test("/copy is no hook: a body that names no absolute path is 400, a folder that is no agent's copy 404")
    func copyRoute() async throws {
        let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
        defer { try? FileManager.default.removeItem(at: claude) }
        let host = InProcessHost(claude: ClaudeFolders(root: claude))
        for bad in [#"{"copy":"relative"}"#, "{}", "{not json"] {
            let answer = await host.engine.receiveHook(hookRequest(.copy, agentID: nil, body: Array(bad.utf8)))
            #expect(answer == .badRequest, "\(bad)")
        }
        let body = Array(#"{"copy":"\#(claude.path(percentEncoded: false))","reused":false}"#.utf8)
        #expect(await host.engine.receiveHook(hookRequest(.copy, agentID: "pane-1", body: body)) == .notFound)
    }
}

@Test("The agents' settings file posts the status hooks to the host and runs its status line, the user's command in it")
func agentSupport() throws {
    let root = try LocalDisk().makeFolder(named: "drakkar-support")
    defer { try? FileManager.default.removeItem(at: root) }
    let user = ClaudeFolders(environment: ["CLAUDE_CONFIG_DIR": root.path(percentEncoded: false) + "/user"], home: "/")
    try FileManager.default.createDirectory(at: user.root, withIntermediateDirectories: true)
    try Data(#"{"statusLine":{"type":"command","command":"echo it's mine"}}"#.utf8)
        .write(to: user.root.appending(path: "settings.json"))
    let written = try ClaudeAgentSupport.write(hookURL: "http://127.0.0.1:4100/hook", in: root, user: user)
    #expect(written.leftOut.isEmpty)
    let settings = written.settings
    let attributes = try FileManager.default.attributesOfItem(atPath: settings.path(percentEncoded: false))
    #expect(attributes[.posixPermissions] as? Int == 0o600)
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: settings))
    #expect(json.value(atPath: "hooks.Stop")?.arrayValue?.count == 1)
    #expect(
        json["hooks"]?["Stop"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["url"] == "http://127.0.0.1:4100/hook"
    )
    #expect(json["statusLine"]?["command"]?.stringValue?.hasSuffix("/statusline'") == true)
    // Drakkar's tools run without asking, at the host's own MCP server.
    #expect(json.value(atPath: "permissions.allow")?.arrayValue?.contains("mcp__drakkar") == true)
    let mcp = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: try #require(written.mcpConfig)))
    #expect(mcp.value(atPath: "mcpServers.drakkar.url") == "http://127.0.0.1:4100/mcp")
    let script = try String(contentsOf: root.appending(path: "statusline"), encoding: .utf8)
    #expect(script.contains(#"own='echo it'\''s mine'"#))
}

@Test("Hooks are read in the order they were queued: a large one queued first is not overtaken by a small one")
func hooksReadInOrder() async throws {
    let order = HookOrder()
    let reads = Mutex<[String]>([])
    let slow = order.enqueue {
        try? await Task.sleep(for: .milliseconds(200))
        reads.withLock { $0.append("large") }
        return 1
    }
    let fast = order.enqueue {
        reads.withLock { $0.append("small") }
        return 2
    }
    #expect(await fast.value(or: 0) == 2)
    #expect(await slow.value(or: 0) == 1)
    #expect(reads.withLock { $0 } == ["large", "small"])

    let host = InProcessHost()
    let output = String(repeating: "x", count: 4 << 20)
    let toolEnd = Array(
        #"{"session_id":"\#(session)","cwd":"/p","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"\#(output)"}}"#
            .utf8
    )
    let permission = Array(
        #"{"session_id":"\#(session)","cwd":"/p","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#
            .utf8
    )
    let first = host.engine.queueHook(hookRequest(.hook, agentID: "pane-1", body: toolEnd))
    let second = host.engine.queueHook(hookRequest(.hook, agentID: "pane-1", body: permission))
    #expect(await second.value(or: .badRequest) == .empty)
    #expect(await first.value(or: .badRequest) == .empty)
    let client = HostClient(
        identity: HostClient.Identity(
            build: host.identity.build,
            client: ClientInfo(kind: .mac, id: "order", name: "Order"),
            requiresExactBuild: true
        )
    )
    _ = try await client.connect(over: await host.connect())
    var deliveries = await client.events([.agents]).makeAsyncIterator()
    guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
        Issue.record("No snapshot")
        return
    }
    #expect(try #require(snapshots.first?.payload).decode([AgentRecord].self).first?.status == .needsYou)
    await client.disconnect()
}
