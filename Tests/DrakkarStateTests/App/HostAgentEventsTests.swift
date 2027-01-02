import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The agents' hooks reach the store as this Mac's host tells them on its `agents` topic, as a server's would.
@MainActor
@Suite("Agent events from this Mac's host", .hangGuard)
struct HostAgentEventsTests {
    private func receive(
        _ moment: AgentUnderTest.Moment,
        session: String,
        of agent: AgentUnderTest,
        in pane: PaneModel,
        harness: Harness
    ) async -> HookReceipt? {
        let body = Data(agent.hook(moment, session: session))
        return await harness.hooks.receiveHook(body, of: agent.kind, agentID: pane.agentID)
    }

    private func receive(_ usage: AgentUsage, of agent: AgentUnderTest, in pane: PaneModel, harness: Harness) async {
        await harness.hooks.receiveStatusLine(Data(agent.statusLine(usage)), of: agent.kind, agentID: pane.agentID)
    }

    @Test(
        "A hook the host read changes its pane; a status line's usage is kept on it; a gone session is forgotten",
        arguments: AgentUnderTest.all
    )
    func hooksReachTheStoreByTheTopic(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        #expect(await eventually { pane.command != nil })
        let session = pane.hookSession

        let started = await receive(.sessionStarted, session: session, of: agent, in: pane, harness: harness)
        #expect(started?.events.count == 1)
        #expect(started?.reply == .context)
        _ = await receive(.prompt("hi"), session: session, of: agent, in: pane, harness: harness)
        #expect(await eventually { pane.status == .working })

        await receive(AgentUsage(sessionID: session, model: "Opus"), of: agent, in: pane, harness: harness)
        #expect(await eventually { pane.usage?.model == "Opus" })

        #expect(await harness.hooks.receiveHook(Data("{not json".utf8), of: agent.kind, agentID: pane.agentID) == nil)

        let engine = try #require(harness.hooks.engine.withLock { $0 })
        #expect(try await Self.agentRecords(of: engine).map(\.sessionID) == [session])
        await harness.hooks.forget(session: session)
        #expect(try await Self.agentRecords(of: engine).isEmpty)
    }

    @Test(
        "A status line without a session still gives the pane its usage and the app the last limits",
        arguments: AgentUnderTest.all
    )
    func statusLineWithoutSession(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        #expect(await eventually { pane.command != nil })
        let limit = AgentUsage.Limit(percent: 40, resetsAt: Date(timeIntervalSince1970: 4_102_444_800))
        await receive(AgentUsage(model: "Opus", fiveHour: limit), of: agent, in: pane, harness: harness)
        #expect(await eventually { pane.usage?.model == "Opus" })
        for kind in AgentKind.agents {
            let told = harness.store.agentRuns.limits[kind]?.fiveHour?.percent
            #expect(told == (kind == agent.kind ? 40 : nil), "\(kind)")
        }
    }

    @Test(
        "The last the host knew of an agent, after its journal lost the notices, sets the pane's status and usage",
        arguments: AgentUnderTest.all
    )
    func recordsAfterAGap(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        let session = try await startedSession(of: pane, agent: agent, harness: harness)
        let at = Date()
        harness.store.agentRuns.adoptAgentRecords([
            AgentRecord(
                agentID: pane.agentID,
                sessionID: session,
                status: .needsYou,
                usage: AgentUsage(model: "Opus"),
                at: at
            ),
            // Another session of the pane: its status is not the pane's.
            AgentRecord(agentID: "no-such-pane", sessionID: "other", status: .working, usage: nil, at: at),
        ])
        #expect(pane.status == .needsYou)
        #expect(pane.usage?.model == "Opus")
        harness.store.agentRuns.adoptAgentRecords([
            AgentRecord(
                agentID: pane.agentID,
                sessionID: "an-old-session",
                status: .working,
                usage: AgentUsage(model: "Haiku"),
                at: at
            )
        ])
        #expect(pane.status == .needsYou)
        #expect(pane.usage?.model == "Opus")
    }

    @Test(arguments: AgentUnderTest.all)
    func aRecordsBackgroundWorkReplacesThePanes(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        let session = try await startedSession(of: pane, agent: agent, harness: harness)
        pane.changeTurn { turn in
            for id in ["a1", "a2"] { turn.background.start(id) }
        }
        let status = AgentStatus.waiting(agents: 1)
        var record = AgentRecord(agentID: pane.agentID, sessionID: session, status: status, usage: nil, at: Date())
        harness.store.agentRuns.adoptAgentRecords([record])
        #expect(pane.turn.background.workingAgents == ["a1", "a2"])
        record.background = StandingBackground(agents: ["a2"])
        harness.store.agentRuns.adoptAgentRecords([record])
        #expect(pane.status == status && pane.turn.background.workingAgents == ["a2"])
    }

    @Test(
        "A record's hold replaces the pane's: a hold the host let go of waits no more, a later release ends it",
        arguments: AgentUnderTest.all
    )
    func recordHoldAfterAGap(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        let session = try await doneSession(of: pane, agent: agent, harness: harness)
        var held = AgentHold()
        held.workspaces = 2
        held.names = ["ws-1", "ws-2"]
        held.wakeOpen = true
        pane.changeTurn { $0.hold = held }
        #expect(pane.displayStatus == .waiting(agents: 0, workspaces: 2))
        let at = Date()
        harness.store.agentRuns.adoptAgentRecords([
            AgentRecord(agentID: pane.agentID, sessionID: session, status: .done, hold: AgentHold(), usage: nil, at: at)
        ])
        #expect(pane.displayStatus == .done)
        #expect(pane.holdingWorkspaces == 0)

        // Held again by the host's record; the release told after it lets the agent go.
        harness.store.agentRuns.adoptAgentRecords([
            AgentRecord(agentID: pane.agentID, sessionID: session, status: .done, hold: held, usage: nil, at: at)
        ])
        #expect(pane.displayStatus == .waiting(agents: 0, workspaces: 2))
        harness.store.agentRuns.take(.children(.none), ofAgent: pane.agentID)
        #expect(pane.displayStatus == .done)
    }

    @Test(
        "A record of a host that tells no hold sets the status it tells, with the hold in it, and keeps the pane's",
        arguments: AgentUnderTest.all
    )
    func recordWithoutHold(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        let session = try await doneSession(of: pane, agent: agent, harness: harness)
        let hold = pane.turn.hold
        harness.store.agentRuns.adoptAgentRecords([
            AgentRecord(
                agentID: pane.agentID,
                sessionID: session,
                status: .waiting(agents: 0, workspaces: 1),
                usage: nil,
                at: Date()
            )
        ])
        #expect(pane.status == .waiting(agents: 0, workspaces: 1))
        #expect(pane.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(pane.turn.hold == hold)
    }

    /// The session of the agent in `pane`, once its start reached the pane.
    private func startedSession(of pane: PaneModel, agent: AgentUnderTest, harness: Harness) async throws -> String {
        #expect(await eventually { pane.command != nil })
        let session = pane.hookSession
        _ = await receive(.sessionStarted, session: session, of: agent, in: pane, harness: harness)
        #expect(await eventually { pane.sessionID == session })
        return session
    }

    /// The session of the agent in `pane`, once its first turn ended in the pane.
    private func doneSession(of pane: PaneModel, agent: AgentUnderTest, harness: Harness) async throws -> String {
        let session = try await startedSession(of: pane, agent: agent, harness: harness)
        for moment in [AgentUnderTest.Moment.prompt("split it"), .turnEnded("Done.")] {
            _ = await receive(moment, session: session, of: agent, in: pane, harness: harness)
        }
        #expect(await eventually { pane.displayStatus == .done })
        return session
    }

    /// The agents the engine keeps, as a new client's snapshot of the `agents` topic gives them.
    private static func agentRecords(of engine: HostEngine) async throws -> [AgentRecord] {
        let client = HostClient(
            identity: HostClient.Identity(
                build: engine.identity.build,
                client: ClientInfo(kind: .mac, id: "records", name: "Records"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory())
        defer { Task { await client.disconnect() } }
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
        return try #require(snapshots.first?.payload).decode([AgentRecord].self)
    }
}
