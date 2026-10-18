import AppKit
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

    @Test("A copy row is a button named by its folder that opens it as a click does")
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
