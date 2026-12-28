import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The workspace of each agent pane, as the host's clients placed it")
struct AgentPlacesTests {
    private static let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
    private static let workspace = AgentWorkspace(
        project: "/p",
        folder: "/p-ws/ws-1",
        id: "6D3B7C1E-0000-4000-8000-000000000001"
    )

    private static func hook(_ name: String) -> [UInt8] {
        Array(#"{"session_id":"\#(session)","cwd":"/elsewhere","hook_event_name":"\#(name)"}"#.utf8)
    }

    private static func client(of host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "places", name: "Places"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        return client
    }

    private static func records(from client: HostClient) async throws -> [AgentRecord] {
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
        return try #require(snapshots.first?.payload).decode([AgentRecord].self)
    }

    @Test("An agent's start places its pane before the program runs; the snapshot names the workspace, not the cwd")
    func startPlaces() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        let launch = try await client.call(
            .agentStart,
            AgentStartParams(
                agent: .claude,
                sessionID: Self.session,
                cwd: "/p-ws/ws-1",
                command: ["/bin/true"],
                commandLine: "/bin/true",
                environment: [:],
                size: TerminalSize(cols: 80, rows: 24),
                placement: AgentPlacement(agentID: "pane-1", workspace: Self.workspace)
            )
        )
        guard case .direct = launch else {
            Issue.record("Not a direct launch: \(launch)")
            return
        }
        #expect(host.engine.workspace(ofAgent: "pane-1") == Self.workspace)
        let stop = HookRequest(route: .hook, agent: .claude, agentID: "pane-1", body: Self.hook("Stop"))
        _ = await host.engine.receiveHook(stop)
        #expect(try await Self.records(from: client).map(\.workspace) == [Self.workspace])
        await client.disconnect()
    }

    @Test("A shell pane placed, placed again elsewhere, then forgotten; a pane outside every project is in none")
    func placeAndForget() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "shell-1", workspace: Self.workspace))
        #expect(host.engine.workspace(ofAgent: "shell-1") == Self.workspace)
        let main = AgentWorkspace(project: "/p", folder: "/p")
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "shell-1", workspace: main))
        #expect(host.engine.workspace(ofAgent: "shell-1") == main)
        _ = try await client.call(.agentForget, AgentForgetParams(agentID: "shell-1"))
        #expect(host.engine.workspace(ofAgent: "shell-1") == nil)

        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "scratch", workspace: nil))
        let places = AgentPlaces()
        places.place(AgentPlacement(agentID: "scratch", workspace: nil))
        #expect(places.isPlaced("scratch") && places.workspace(of: "scratch") == nil)
        await client.disconnect()
    }

    @Test func closedPaneIsToldOnceAndLeavesTheSnapshot() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "pane-1", workspace: Self.workspace))
        let working = HookRequest(route: .hook, agent: .claude, agentID: "pane-1", body: Self.hook("UserPromptSubmit"))
        _ = await host.engine.receiveHook(working)
        #expect(try await Self.records(from: client).map(\.status) == [.working])
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        _ = try await deliveries.next()
        for _ in 1...2 { _ = try await client.call(.agentForget, AgentForgetParams(agentID: "pane-1")) }
        host.engine.queueForget(session: Self.session)
        _ = await host.engine.receiveHook(
            HookRequest(route: .hook, agent: .claude, agentID: "pane-2", body: Self.hook("Stop"))
        )
        var told: [AgentNotice] = []
        while told.count < 2, case .event(let event) = try await deliveries.next() {
            if case .agentNotice(let notice, _) = event.body { told.append(notice) }
        }
        #expect(told.first == .gone(agentID: "pane-1"))
        guard case .event(let next)? = told.last else {
            Issue.record("The closed pane was told again")
            return
        }
        #expect(next.paneID == "pane-2")
        #expect(try await Self.records(from: client).map(\.agentID) == ["pane-2"])
        await client.disconnect()
    }

    @Test func lastWordsOfAClosedPaneBringItBackNoMoreButItsPlaceDoes() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        let placement = AgentPlacement(agentID: "pane-1", workspace: Self.workspace)
        _ = try await client.call(.agentPlace, placement)
        let prompt = HookRequest(route: .hook, agent: .claude, agentID: "pane-1", body: Self.hook("UserPromptSubmit"))
        _ = await host.engine.receiveHook(prompt)
        _ = try await client.call(.agentForget, AgentForgetParams(agentID: "pane-1"))
        _ = await host.engine.receiveHook(prompt)
        #expect(try await Self.records(from: client).isEmpty)
        #expect(await host.engine.turn(ofAgent: "pane-1") == nil)
        _ = try await client.call(.agentPlace, placement)
        _ = await host.engine.receiveHook(prompt)
        #expect(try await Self.records(from: client).map(\.agentID) == ["pane-1"])
        await client.disconnect()
    }

    @Test func snapshotTellsTheSessionOfAnInboxItemFromScratch() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        let item = UUID()
        for (pane, item) in [("report", item), ("scratch", nil)] {
            _ = try await client.call(.agentPlace, AgentPlacement(agentID: pane, workspace: nil, inboxItem: item))
            _ = await host.engine.receiveHook(
                HookRequest(route: .hook, agent: .claude, agentID: pane, body: Self.hook("Stop"))
            )
        }
        let records = try await Self.records(from: client)
        #expect(Dictionary(records.map { ($0.agentID, $0.inboxItem) }) { $1 } == ["report": item, "scratch": nil])
        #expect(records.allSatisfy { $0.workspace == nil })
        await client.disconnect()
    }

    @Test("A terminal opened for a pane places it")
    func terminalOpenPlaces() async throws {
        let host = InProcessHost()
        let client = try await Self.client(of: host)
        _ = try await client.call(
            .terminalOpen,
            TerminalOpenParams(
                cwd: "/p",
                command: nil,
                environment: [:],
                size: TerminalSize(cols: 80, rows: 24),
                placement: AgentPlacement(agentID: "shell-2", workspace: Self.workspace)
            )
        )
        #expect(host.engine.workspace(ofAgent: "shell-2") == Self.workspace)
        await client.disconnect()
    }

    @Test("A params of an older client, without a placement, still decode")
    func olderParams() throws {
        let json =
            Array(
                #"{"agent":"claude","sessionID":"s","cwd":"/p","command":["c"],"commandLine":"c","environment":{},"#
                    .utf8
            ) + Array(#""size":{"cols":80,"rows":24}}"#.utf8)
        let params = try JSONDecoder().decode(AgentStartParams.self, from: Data(json))
        #expect(params.placement == nil)
    }

    @Test("Past its limit the registry drops a pane to keep a new one")
    func limit() {
        let places = AgentPlaces()
        for index in 0..<AgentPlaces.limit { places.place(AgentPlacement(agentID: "p\(index)", workspace: nil)) }
        places.place(AgentPlacement(agentID: "new", workspace: Self.workspace))
        #expect(places.workspace(of: "new") == Self.workspace)
        #expect((0..<AgentPlaces.limit).filter { places.isPlaced("p\($0)") }.count == AgentPlaces.limit - 1)
    }
}
