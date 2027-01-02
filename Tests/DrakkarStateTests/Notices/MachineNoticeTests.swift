import Foundation
import Testing

@testable import DrakkarState

/// The words of a machine's news: a moved workspace, a restart, an expired sign-in.
@Suite("A machine's news")
struct MachineNoticeTests {
    @Test func aMoveTellsItsTabsAndTheSetupThatRan() {
        let moved = MovedWorkspace(workspace: "fix-reattach", machine: "dev-1", agentTabs: 2, setup: "uv sync")
        #expect(MachineNotice.moved(moved).words.title == "fix-reattach moved to dev-1")
        #expect(
            moved.detail
                == "2 agent tabs reopened there; each continues its conversation with your next message. "
                + "Setup ran: uv sync."
        )
        let without = MovedWorkspace(
            workspace: "a",
            machine: "dev-1",
            agentTabs: 0,
            setup: nil,
            from: "This Mac",
            agentsLeft: [.codex]
        )
        #expect(without.detail == "Codex conversations stayed on This Mac: Codex isn't installed there.")
        #expect(MovedWorkspace(workspace: "a", machine: "This Mac", agentTabs: 0, setup: nil).detail == nil)
        #expect(
            MovedWorkspace(workspace: "a", machine: "dev-1", agentTabs: 0, setup: "make").detail == "Setup ran: make."
        )
    }

    @Test func aRestartCountsTheSessionsThatEnded() {
        let words = MachineNotice.restarted(machine: "dev-1", sessions: 2, at: "03:12").words
        #expect(words.title == "dev-1 restarted")
        #expect(words.detail == "2 sessions ended at 03:12. Resume them from their panes or Sessions.")
        #expect(MachineNotice.ended(1, at: "03:12") == "1 session ended at 03:12. Resume it from its pane or Sessions.")
    }

    @Test func anExpiredSignInNamesTheAgentsThatWait() {
        let words = MachineNotice.signInExpired(
            .claude,
            machine: "dev-1",
            workspaces: ["ring-buffer", "fix-reattach"]
        ).words
        #expect(words.title == "Sign in to Claude on dev-1")
        let codex = MachineNotice.signInExpired(.codex, machine: "dev-1", workspaces: []).words
        #expect(codex.title == "Sign in to Codex on dev-1")
        #expect(words.detail == "The sign-in expired. ring-buffer and 1 more agent wait.")
        #expect(MachineNotice.waiting(["a", "b", "c"]) == "The sign-in expired. a and 2 more agents wait.")
        #expect(MachineNotice.waiting(["a"]) == "The sign-in expired. a's agent waits.")
        #expect(MachineNotice.waiting([]) == "The sign-in expired. Its agents wait.")
    }

    @Test func aConcernOnlyTheBellKeepsIsNeverMissed() {
        let concern = MachineConcern(
            machine: "dev-3",
            title: "t",
            text: "x",
            link: "Sign in again…",
            fix: .signIn(.claude)
        )
        #expect(!NoticeContent.machine(.attention(concern)).awaitsReaction)
        #expect(NoticeContent.machine(.restarted(machine: "dev-1", sessions: 1, at: "03:12")).awaitsReaction)
    }

    @Test func theAwaySummaryGoesByWhetherAnAgentWaits() {
        let waiting = AwaySummary(since: "12:03", events: 2, waiting: 1, machines: ["HardBox"])
        let quiet = AwaySummary(since: "12:03", events: 1, waiting: 0, machines: ["HardBox"])
        #expect(waiting.category == .needsYou)
        #expect(quiet.category == .finished)
        let words = MachineNotice.away(waiting).words
        #expect(words.title == "While this Mac was away")
        #expect(words.detail == "2 events on HardBox since 12:03 · 1 agent waits for an answer")
        // The bell's row of the summary counts it until the history is opened.
        #expect(!NoticeContent.machine(.away(quiet)).awaitsReaction)
    }
}
