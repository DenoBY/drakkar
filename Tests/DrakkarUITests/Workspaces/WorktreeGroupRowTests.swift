import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Agent worktrees group row")
struct WorktreeGroupRowTests {
    private func shownState(rollup: CopyStateDisplay, clean: Int) -> Bool {
        let row = WorktreeGroupRow()
        row.show(count: 30, isOpen: false, rollup: rollup, clean: clean)
        return row.subviews.contains { $0 is CopyStateView && !$0.isHidden }
    }

    @Test("A closed row keeps a state that outranks clean beside N clean · Clean up")
    func stateStays() {
        #expect(shownState(rollup: .state(.working), clean: 28))
        #expect(shownState(rollup: .missing, clean: 28))
        #expect(shownState(rollup: .state(.unmerged(additions: 24, deletions: 3)), clean: 28))
    }

    @Test("A copy an agent works in reads working with its counts in place of unmerged; once stopped, unmerged")
    func workingWithChanges() {
        let working = CopyStateDisplay(.working, additions: 458, deletions: 130)
        #expect(working == .workingWithChanges(additions: 458, deletions: 130))
        #expect(CopyStateDisplay(.working, additions: 0, deletions: 0) == .state(.working))
        let unmerged = AgentCopyState.unmerged(additions: 458, deletions: 130)
        #expect(CopyStateDisplay(unmerged, additions: 458, deletions: 130) == .state(unmerged))
        let view = CopyStateView()
        view.show(.workingWithChanges(additions: 458, deletions: 130))
        #expect(view.spokenWord == "+458 −130  working")
        view.show(.state(unmerged))
        #expect(view.spokenWord == "+458 −130  unmerged")
    }

    @Test("A copy kept by agent files alone names them in place of unmerged; with code it reads as before")
    func agentFilesOnly() {
        let view = CopyStateView()
        view.show(.agentFiles(2))
        #expect(view.spokenWord == "2 synced files")
        view.show(.agentFiles(1))
        #expect(view.spokenWord == "1 synced file")
        view.show(.state(.unmerged(additions: 5, deletions: 1)))
        #expect(view.spokenWord == "+5 −1  unmerged")
        view.show(.state(.unmerged(additions: 0, deletions: 0)))
        #expect(view.spokenWord == "unmerged")
    }

    @Test("N clean · Clean up stands for clean and merged on its own")
    func cleanAlone() {
        #expect(!shownState(rollup: .state(.clean), clean: 28))
        #expect(!shownState(rollup: .state(.merged), clean: 28))
        #expect(shownState(rollup: .state(.clean), clean: 0))
    }
}

@MainActor
@Suite("Agent worktree rows to VoiceOver")
struct AgentWorktreeRowAccessibilityTests {
    @Test("The group row is a button named by its count that opens and closes the copies")
    func groupRow() {
        let row = WorktreeGroupRow()
        row.show(count: 1, isOpen: false, rollup: nil, clean: nil)
        var toggles = 0
        row.onToggle = { toggles += 1 }
        #expect(row.isAccessibilityElement())
        #expect(row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel() == "1 agent worktree")
        #expect(!row.isAccessibilityExpanded())
        #expect(row.accessibilityPerformPress())
        #expect(toggles == 1)
        row.show(count: 1, isOpen: true, rollup: nil, clean: nil)
        #expect(row.isAccessibilityExpanded())
        row.show(count: 3, isOpen: false, rollup: .state(.working), clean: 2)
        #expect(row.accessibilityLabel() == "3 agent worktrees, working, 2 clean")
    }

    @Test("A copy row is a button named as it reads that opens it as a click does")
    func copyRow() {
        let row = AgentCopyRow()
        row.show(name: "agent-a1b2c3d", state: .state(.clean), hint: "")
        var opened = 0
        row.onOpen = { opened += 1 }
        #expect(row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel() == "agent-a1b2c3d")
        #expect(row.accessibilityPerformPress())
        #expect(opened == 1)
    }
}

@MainActor
@Suite("Clean up's copies with work that stay")
struct CleanCopiesStayingTests {
    private func words(_ additions: Int, _ deletions: Int, uncommitted: Int = 0, commits: Int = 0, agentFiles: Int?)
        -> String
    {
        let reason = StayingCopy.Reason.work(
            additions: additions,
            deletions: deletions,
            uncommitted: uncommitted,
            commits: commits,
            agentFiles: agentFiles.map { count in .files((0..<count).map { "f\($0)" }) } ?? .unreadable
        )
        return CleanCopiesDialog.counts(of: reason).map(\.0).joined(separator: " ")
    }

    @Test("A copy kept by agent files reads 2 agent files; after code, · 2 agent files; without them as before")
    func agentFiles() {
        #expect(words(0, 0, agentFiles: 2) == "2 synced files")
        #expect(words(0, 0, agentFiles: 1) == "1 synced file")
        #expect(words(5, 1, agentFiles: 2) == "+5 −1 · 2 synced files")
        #expect(words(0, 0, uncommitted: 3, agentFiles: 1) == "3 files · 1 synced file")
        #expect(words(5, 1, agentFiles: 0) == "+5 −1")
        #expect(words(0, 0, commits: 1, agentFiles: 0) == "1 commit")
        #expect(words(0, 0, agentFiles: 0) == "")
        #expect(words(0, 0, agentFiles: nil) == "synced files could not be read")
        #expect(words(5, 1, agentFiles: nil) == "+5 −1 · synced files could not be read")
    }
}
