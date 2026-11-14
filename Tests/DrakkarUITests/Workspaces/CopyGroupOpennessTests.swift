import DrakkarUI
import Foundation
import Testing

@Suite("Open ⑂ agent worktrees rows")
struct CopyGroupOpennessTests {
    private let main = URL(filePath: "/repo", directoryHint: .isDirectory)
    private let tab = UUID()

    @Test("Rows start closed; a click opens and closes one")
    func toggles() {
        var openness = CopyGroupOpenness()
        let row = CopyGroupKey(parentPath: main)
        let first = openness.show(row)
        let opened = openness.toggle(row)
        let afterOpen = openness.show(row)
        let reopened = openness.toggle(row)
        let afterClose = openness.show(row)
        #expect(!first && opened && afterOpen && !reopened && !afterClose)
    }

    @Test("A tab's row shown first takes the parent row's state, and keeps its own after")
    func tabRowInheritsOnce() {
        var openness = CopyGroupOpenness()
        let parent = CopyGroupKey(parentPath: main)
        let tabRow = CopyGroupKey(parentPath: main, tab: tab)
        openness.toggle(parent)
        let inherited = openness.show(tabRow)
        openness.toggle(tabRow)
        let ownState = openness.show(tabRow)
        let parentState = openness.show(parent)
        // Under a parent whose own row is closed the tab's row starts closed.
        let workspace = URL(filePath: "/ws", directoryHint: .isDirectory)
        let underClosed = openness.show(CopyGroupKey(parentPath: workspace, tab: tab))
        #expect(inherited)
        #expect(!ownState)
        #expect(parentState)
        #expect(!underClosed)
    }

    @Test("A gone tab's row is forgotten: a tab with its id would start from the parent row again")
    func forgetsGoneTabs() {
        var openness = CopyGroupOpenness()
        let parent = CopyGroupKey(parentPath: main)
        let tabRow = CopyGroupKey(parentPath: main, tab: tab)
        let first = openness.show(tabRow)
        openness.toggle(parent)
        let seenBefore = openness.show(tabRow)
        openness.keepTabs([])
        let afterForget = openness.show(tabRow)
        #expect(!first)
        #expect(!seenBefore)
        #expect(afterForget)
    }
}
