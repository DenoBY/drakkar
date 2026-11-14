import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

private let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

private func hook(_ name: String, _ extra: String = "") -> [UInt8] {
    Array(#"{"session_id":"\#(session)","cwd":"/p","hook_event_name":"\#(name)"\#(extra)}"#.utf8)
}

@Suite("The agents of a server as their hooks tell")
struct HostAgentsTests {
    @Test("A hook is an event of its agent and leaves the agent's status; its end drops the agent")
    func hooks() throws {
        var agents = HostAgents()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let read = agents.read(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("UserPromptSubmit", #","prompt":"hi""#)),
            at: now
        )
        let prompt = try #require(read)
        #expect(prompt.answer == .empty)
        guard case .event(let event) = try #require(prompt.notices.first) else {
            Issue.record("no event")
            return
        }
        #expect(event.paneID == "pane-1" && event.sessionID == session && event.status == .working)
        #expect(agents.snapshot.map(\.status) == [.working])
        _ = agents.read(HookRequest(route: .hook, agentID: "pane-1", body: hook("Stop")), at: now)
        #expect(agents.snapshot.map(\.status) == [.done])
        _ = agents.read(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("SessionEnd", #","reason":"exit""#)),
            at: now
        )
        #expect(agents.snapshot.isEmpty)
        #expect(agents.read(HookRequest(route: .hook, agentID: nil, body: Array("{}".utf8)), at: now) == nil)
    }

    @Test("A status line's input is the agent's usage, told once a change, and answered with the line")
    func statusLine() throws {
        var agents = HostAgents()
        let input = Array(#"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#.utf8)
        let firstRead = agents.read(HookRequest(route: .statusLine, agentID: "pane-1", body: input), at: Date())
        let first = try #require(firstRead)
        #expect(first.notices.count == 1)
        #expect(String(bytes: first.answer.body, encoding: .utf8)?.contains("Opus") == true)
        let againRead = agents.read(HookRequest(route: .statusLine, agentID: "pane-1", body: input), at: Date())
        let again = try #require(againRead)
        #expect(again.notices.isEmpty)
        #expect(agents.snapshot.first?.usage?.model == "Opus")
    }

    @Test("The engine tells the hook to subscribers of agents and keeps the agent for a snapshot")
    func engineTellsTheHook() async throws {
        let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
        defer { try? FileManager.default.removeItem(at: claude) }
        let host = InProcessHost(claude: ClaudeFolders(root: claude))
        let answer = await host.engine.receiveHook(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("UserPromptSubmit", #","prompt":"hi""#))
        )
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
        #expect(records.map(\.agentID) == ["pane-1"])
        #expect(records.first?.status == .working)
        _ = await host.engine.receiveHook(HookRequest(route: .hook, agentID: "pane-1", body: hook("Stop")))
        guard case .event(let event) = try await deliveries.next() else {
            Issue.record("No event of the hook")
            return
        }
        #expect(event.topic == .agents && event.key == "pane-1" && event.kind == "/hook")
        guard case .event(let told) = try event.payload.decode(AgentNotice.self) else {
            Issue.record("Not an agent's event")
            return
        }
        #expect(told.status == .done)
        await client.disconnect()
    }

    @Test("A hook read for a hook server gives the events and the reply it holds; a gone session is forgotten")
    func readForAHookServer() async throws {
        let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
        defer { try? FileManager.default.removeItem(at: claude) }
        let host = InProcessHost(claude: ClaudeFolders(root: claude))
        let receipt = await host.engine.readHook(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("UserPromptSubmit", #","prompt":"hi""#))
        )
        #expect(receipt.answer == .empty)
        #expect(receipt.events.map(\.status) == [.working])
        #expect(receipt.reply == .empty)
        let start = await host.engine.readHook(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("SessionStart", #","source":"startup""#))
        )
        #expect(start.reply == .context)
        let edit = await host.engine.readHook(
            HookRequest(
                route: .hook,
                agentID: "pane-1",
                body: hook("PreToolUse", #","tool_name":"Edit","tool_input":{"file_path":"/p/a"}"#)
            )
        )
        #expect(edit.reply == .editCheck)
        #expect(
            await host.engine.readHook(HookRequest(route: .hook, agentID: nil, body: Array("{}".utf8))).events == []
        )
        var agents = HostAgents()
        _ = agents.read(HookRequest(route: .hook, agentID: "pane-1", body: hook("Stop")), at: Date())
        agents.forget(session: session)
        #expect(agents.snapshot.isEmpty)
        #expect(try await Self.records(of: host).map(\.agentID) == ["pane-1"])
        await host.engine.forgetAgentSession(session)
        #expect(try await Self.records(of: host).isEmpty)
    }

    @Test("A status line without a session is told every time; after a SessionStart the same usage is told again")
    func statusLineTold() {
        var agents = HostAgents()
        let bare = Array(#"{"model":{"display_name":"Opus"}}"#.utf8)
        for _ in 0..<2 {
            let read = agents.read(HookRequest(route: .statusLine, agentID: "pane-1", body: bare), at: Date())
            #expect(read?.notices == [.usage(agentID: "pane-1", AgentUsage(model: "Opus"))])
        }
        #expect(agents.snapshot.isEmpty)

        let input = Array(#"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#.utf8)
        func told() -> Int? {
            agents.read(HookRequest(route: .statusLine, agentID: "pane-1", body: input), at: Date())?.notices.count
        }
        #expect(told() == 1)
        #expect(told() == 0)
        // claude started again in the pane without ending the last.
        _ = agents.read(
            HookRequest(route: .hook, agentID: "pane-1", body: hook("SessionStart", #","source":"startup""#)),
            at: Date()
        )
        #expect(told() == 1)
    }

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
            let answer = await host.engine.receiveHook(HookRequest(route: .copy, agentID: nil, body: Array(bad.utf8)))
            #expect(answer == .badRequest, "\(bad)")
        }
        let body = Array(#"{"copy":"\#(claude.path(percentEncoded: false))","reused":false}"#.utf8)
        #expect(await host.engine.receiveHook(HookRequest(route: .copy, agentID: "pane-1", body: body)) == .notFound)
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

@Test(
    "A copy past its deadline is answered 202 in time, not once the cancelled copy winds down",
    .hangGuard
)
func copyAnsweredInTime() async {
    let windDown = Latch()
    let answer = await HostEngine.answer(within: .milliseconds(50), else: .accepted) {
        try? await Task.sleep(for: .seconds(3600))
        // A copy that takes its time to stop: cancelled, it ends only once the test has its answer. An answer that
        // waited for it would never come, and the hang guard fails the test.
        await windDown.wait()
        return .empty
    }
    windDown.open()
    #expect(answer == .accepted)
    #expect(await HostEngine.answer(within: .seconds(3600), else: .accepted) { .notFound } == .notFound)
}

/// A wait that cancellation does not end: it lasts until ``open()``.
private final class Latch: Sendable {
    private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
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
    let first = host.engine.queueHook(HookRequest(route: .hook, agentID: "pane-1", body: toolEnd))
    let second = host.engine.queueHook(HookRequest(route: .hook, agentID: "pane-1", body: permission))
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
