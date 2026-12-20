import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Claude typed in a shell")
struct ShellAgentTests {
    private struct Setup {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    private func shellPane() async throws -> Setup {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.orderedPanes.first)
        return Setup(harness: harness, project: project, tab: tab, pane: pane)
    }

    @Test("A shell pane carries its id and the shim folder")
    func environment() async throws {
        let pane = try await shellPane().pane
        let environment = try #require(pane.command?.environment)
        #expect(environment["DRAKKAR_PANE_ID"] == pane.agentID)
        #expect(environment["DRAKKAR_BIN"] == "/support/bin")
        #expect(environment["PATH"]?.hasPrefix("/support/bin:") == true)
    }

    @Test("The first hook turns the shell into a claude pane; SessionEnd turns it back")
    func shellToClaudeToShell() async throws {
        let setup = try await shellPane()
        let (store, pane) = (setup.harness.store, setup.pane)
        store.appWindows.isActive = false
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID, source: "startup"))
        #expect(pane.kind == .claude)
        #expect(pane.isInShell)
        #expect(setup.tab.primaryKind == .claude)
        #expect(pane.sessionID == "s1")
        #expect(pane.persistedState.kind == .shell)
        store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: "s1", agentID: pane.agentID, sessionTitle: "Fix login")
        )
        #expect(pane.displayStatus == .working)
        #expect(pane.sessionTitle == "Fix login")
        var saved = PaneState(
            kind: .claude,
            directory: pane.directory,
            sessionID: "s1",
            lastActivity: pane.lastActivity
        )
        saved.sessionName = "Fix login"
        #expect(pane.persistedState == saved)
        store.handle(ClaudeHookEvent(name: .stop, sessionID: "s1", agentID: pane.agentID))
        #expect(await eventually { setup.harness.notifier.posted.withLock { $0.count } == 1 })

        // /clear ends one session and starts the next in the same claude.
        store.handle(ClaudeHookEvent(name: .sessionEnd, sessionID: "s1", agentID: pane.agentID, reason: "clear"))
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s2", agentID: pane.agentID, source: "clear"))
        #expect(pane.kind == .claude)
        #expect(pane.sessionID == "s2")

        store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: "s2", agentID: pane.agentID, reason: "prompt_input_exit")
        )
        #expect(pane.kind == .shell)
        #expect(!pane.isInShell)
        #expect(pane.sessionID == nil)
        #expect(pane.status == .idle)
        #expect(pane.persistedState.kind == .shell)
        // A late event of the ended session does not bring the agent back.
        store.handle(ClaudeHookEvent(name: .stop, sessionID: "s2", agentID: pane.agentID))
        #expect(pane.kind == .shell)
    }

    @Test("A claude gone without SessionEnd leaves the pane when the shell's command finishes")
    func commandFinished() async throws {
        let setup = try await shellPane()
        let (store, project, pane) = (setup.harness.store, setup.project, setup.pane)
        project.panePrograms.commandFinished(in: pane)
        #expect(pane.kind == .shell)
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        #expect(pane.kind == .claude)
        project.panePrograms.commandFinished(in: pane)
        #expect(pane.kind == .shell)
        #expect(pane.exit == nil)

        // The shell exiting while claude ran in it closes the pane as for any shell.
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s3", agentID: pane.agentID))
        project.panePrograms.paneExited(pane, code: 0)
        #expect(pane.exit == nil)
        project.tabState.paneRequestedClose(pane)
        #expect(!project.tabs.contains { $0 === setup.tab })
    }

    @Test("A late event of the session that ended with the command does not bring the agent back")
    func lateEventAfterCommandFinished() async throws {
        let setup = try await shellPane()
        let (store, project, pane) = (setup.harness.store, setup.project, setup.pane)
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        project.panePrograms.commandFinished(in: pane)
        store.handle(ClaudeHookEvent(name: .stop, sessionID: "s1", agentID: pane.agentID))
        #expect(pane.kind == .shell)
        store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s2", agentID: pane.agentID))
        #expect(pane.kind == .claude)
    }
}
