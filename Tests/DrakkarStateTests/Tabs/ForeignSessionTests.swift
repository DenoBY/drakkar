import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Sessions that carry a pane's id")
struct ForeignSessionTests {
    private let other = "9b2f6c1e-4d7a-4e3b-a5c8-0f1e2d3c4b5a"

    /// A claude tab whose agent started the session Drakkar gave it and works on a prompt.
    private func workingAgent(_ harness: Harness, in project: ProjectStore) async throws -> (PaneModel, String) {
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let own = try #require(pane.sessionID)
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: own, agentID: pane.agentID, source: "startup")
        )
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: own, agentID: pane.agentID))
        #expect(pane.status == .working)
        return (pane, own)
    }

    @Test("A background copy the agent forked fires the pane's hooks: neither its start nor its turn moves the pane")
    func forkedCopyIsIgnored() async throws {
        let harness = Harness()
        let project = await harness.open()
        let (pane, own) = try await workingAgent(harness, in: project)
        for source in ["fork", "startup"] {
            harness.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: other, agentID: pane.agentID, source: source)
            )
        }
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: other, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: other, agentID: pane.agentID, toolName: "Bash")
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: other, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: other, agentID: pane.agentID, reason: "other")
        )
        #expect(pane.sessionID == own)
        #expect(pane.status == .working)
        #expect(pane.persistedState.sessionID == own)
    }

    @Test("`/clear`, a resume and a compaction move the pane to the session its agent goes on in")
    func agentGoesOnInAnotherSession() async throws {
        for source in ["clear", "resume", "compact"] {
            let harness = Harness()
            let project = await harness.open()
            let (pane, own) = try await workingAgent(harness, in: project)
            harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: own, agentID: pane.agentID))
            if source != "compact" {
                harness.store.handle(
                    ClaudeHookEvent(name: .sessionEnd, sessionID: own, agentID: pane.agentID, reason: source)
                )
            }
            harness.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: other, agentID: pane.agentID, source: source)
            )
            #expect(pane.sessionID == other, "\(source)")
            harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: other, agentID: pane.agentID))
            #expect(pane.status == .working, "\(source)")
            // The session it left is not the pane's any more.
            harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: own, agentID: pane.agentID))
            #expect(pane.status == .working, "\(source)")
        }
    }

    @Test("`/branch` ends the pane's session and goes on in a fork of it: the pane follows (claude 2.1.319)")
    func branchFollows() async throws {
        let harness = Harness()
        let project = await harness.open()
        let (pane, own) = try await workingAgent(harness, in: project)
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: own, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: own, agentID: pane.agentID, reason: "resume")
        )
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: other, agentID: pane.agentID, source: "fork")
        )
        #expect(pane.sessionID == other)
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: other, agentID: pane.agentID))
        #expect(pane.status == .working)
    }

    @Test("An agent typed in a shell pane takes the pane with any session, and only that one after")
    func shellAgentTakesItsSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        let typed = "1c4e7a9b-2d5f-4a8c-9e1b-3f6d8a0c2e4b"
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: typed, agentID: pane.agentID, source: "startup")
        )
        #expect(pane.kind == .claude)
        #expect(pane.sessionID == typed)
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: other, agentID: pane.agentID, source: "fork")
        )
        #expect(pane.sessionID == typed)
    }
}
