import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What this Mac's host finds about an agent's turn, or another client tells it, reaches the pane as the host tells
/// it on the `agents` topic; what the window told it itself is not taken twice.
@MainActor
@Suite("Turn facts from this Mac's host", .hangGuard)
struct HostTurnFactsTests {
    /// Another client of this Mac's host, as a second window would be.
    private func otherClient(of harness: Harness) async throws -> HostClient {
        let thisMac = harness.thisMac
        let client = HostClient(
            identity: HostClient.Identity(
                build: thisMac.build,
                client: ClientInfo(kind: .mac, id: "other", name: "Other"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await thisMac.connect())
        return client
    }

    /// A claude tab whose agent started and works.
    private func working(_ harness: Harness, in project: ProjectStore) async throws -> PaneModel {
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        try #require(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        return pane
    }

    @Test("A fact another client tells reaches the pane; the exit this window told is not taken again after Restart")
    func toldFactsByOrigin() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let other = try await otherClient(of: harness)

        // The window tells the exit, and starts the agent again before the host tells it back.
        project.panePrograms.paneExited(pane, code: 1)
        project.panePrograms.restart(pane)
        #expect(await eventually { pane.command != nil && pane.exit == nil })
        #expect(await eventually { await harness.hostTurn(of: pane)?.isStarting == true })

        // Told after both by another client, it comes after them: the pane took or left them by then.
        _ = try await other.call(.agentTurn, AgentTurnParams(agentID: pane.agentID, fact: .launchFailed))
        #expect(await eventually { pane.status == .error })
        #expect(pane.exit == nil)
        #expect(!pane.isStarting)
        await other.disconnect()
    }

    @Test("The registry's word of the agent's process reaches the pane though it changes nothing of the turn")
    func processWithoutChange() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        #expect(await harness.list([AgentPresence(pid: 4242, sessionID: pane.hookSession)]))
        #expect(await eventually { pane.processID == 4242 })
        #expect(pane.status == .working)
        project.close()
        #expect(harness.store.agentRuns.stoppedAgents == [4242: pane.hookSession])
    }

    @Test("A wake that lapses ends the turn as the host tells it: done, one Finished, a ring out of sight")
    func wakeLapses() async throws {
        let harness = Harness(turns: .harness(wakeGrace: .milliseconds(50)))
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let tab = try #require(project.tab(of: pane))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        harness.store.handle(
            ClaudeHookEvent(name: .subagentStart, sessionID: pane.hookSession, agentID: pane.agentID, subagentID: "a1")
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .subagentStop, sessionID: pane.hookSession, agentID: pane.agentID, subagentID: "a1")
        )
        #expect(pane.status == .waiting(agents: 0))
        #expect(await eventually { pane.status == .done })
        #expect(await eventually { harness.notifier.posted.withLock { $0.map(\.body) } == ["Finished"] })
        #expect(project.unseenEvent(of: tab) == .done)
    }
}
