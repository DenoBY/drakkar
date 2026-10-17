import AppKit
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

    @Test("N clean · Clean up stands for clean and merged on its own")
    func cleanAlone() {
        #expect(!shownState(rollup: .state(.clean), clean: 28))
        #expect(!shownState(rollup: .state(.merged), clean: 28))
        #expect(shownState(rollup: .state(.clean), clean: 0))
    }
}
