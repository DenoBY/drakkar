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
    private func hook(_ name: String, session: String, extra: String = "") -> Data {
        Data(#"{"hook_event_name":"\#(name)","session_id":"\#(session)","cwd":"/tmp"\#(extra)}"#.utf8)
    }

    @Test("A hook the host read changes its pane; a status line's usage is kept on it; a gone session is forgotten")
    func hooksReachTheStoreByTheTopic() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let session = pane.hookSession

        let started = await harness.hooks.receiveHook(
            hook("SessionStart", session: session, extra: #","source":"startup""#),
            of: .claude,
            agentID: pane.agentID
        )
        #expect(started?.events.count == 1)
        #expect(started?.reply == .context)
        _ = await harness.hooks.receiveHook(
            hook("UserPromptSubmit", session: session, extra: #","prompt":"hi""#),
            of: .claude,
            agentID: pane.agentID
        )
        #expect(await eventually { pane.status == .working })

        let line = Data(#"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#.utf8)
        await harness.hooks.receiveStatusLine(line, of: .claude, agentID: pane.agentID)
        #expect(await eventually { pane.usage?.model == "Opus" })

        #expect(await harness.hooks.receiveHook(Data("{not json".utf8), of: .claude, agentID: pane.agentID) == nil)

        let engine = try #require(harness.hooks.engine.withLock { $0 })
        #expect(try await Self.agentRecords(of: engine).map(\.sessionID) == [session])
        await harness.hooks.forget(session: session)
        #expect(try await Self.agentRecords(of: engine).isEmpty)
    }

    @Test("A status line without a session still gives the pane its usage and the app the last limits")
    func statusLineWithoutSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let line = Data(
            #"{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":40,"resets_at":1792504800}}}"#
                .utf8
        )
        await harness.hooks.receiveStatusLine(line, of: .claude, agentID: pane.agentID)
        #expect(await eventually { pane.usage?.model == "Opus" })
        #expect(harness.store.lastLimits?.hasLimits == true)
    }

    @Test("The last the host knew of an agent, after its journal lost the notices, sets the pane's status and usage")
    func recordsAfterAGap() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        let session = pane.hookSession
        _ = await harness.hooks.receiveHook(
            hook("SessionStart", session: session, extra: #","source":"startup""#),
            of: .claude,
            agentID: pane.agentID
        )
        #expect(await eventually { pane.sessionID == session })
        let at = Date()
        harness.store.adoptAgentRecords([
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
        harness.store.adoptAgentRecords([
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
