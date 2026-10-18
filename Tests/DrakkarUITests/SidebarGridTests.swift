import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Sidebar grid")
struct SidebarGridTests {
    /// The sidebar's default width, as the boards draw it.
    private let width: CGFloat = 280

    /// Lays `row` out at the sidebar's width.
    private func laidOut<Row: NSView>(_ row: Row) -> Row {
        row.frame = NSRect(x: 0, y: 0, width: width, height: 26)
        row.layoutSubtreeIfNeeded()
        return row
    }

    /// Frames of the views of type `T` in `row`, in its coordinates, in subview order.
    private func frames<T: NSView>(of type: T.Type, in row: NSView) -> [NSRect] {
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        return all(row).filter { $0 is T && !$0.isHidden && $0.frame.width > 0 }.map {
            $0.convert($0.bounds, to: row)
        }
    }

    @Test("Each level is 16 further in: icons at 30, 46 and 62, names at 52, 68 and 84")
    func levels() {
        #expect((1...3).map(SidebarGridMetrics.chevronX(level:)) == [14, 30, 46])
        #expect((1...3).map(SidebarGridMetrics.iconX(level:)) == [30, 46, 62])
        #expect((1...3).map(SidebarGridMetrics.nameX(level:)) == [52, 68, 84])
    }

    @Test("The status column is 64 wide, wider only for a word that does not fit")
    func statusColumn() {
        #expect(SidebarGridMetrics.statusWidth(40) == 64)
        #expect(SidebarGridMetrics.statusWidth(90) == 90)
    }

    @Test("The group's ⑂ stands in the tabs' glyph column, its copies' one step in; under a tab one more")
    func iconColumns() {
        let group = WorktreeGroupRow()
        group.show(count: 2, isOpen: true, rollup: nil, clean: nil)
        let copy = AgentCopyRow()
        copy.show(name: "agent-a19", state: .state(.clean), hint: "")
        // The chevron, then the ⑂ centred in its 14-point column.
        let groupIcons = frames(of: IconView.self, in: laidOut(group))
        #expect(groupIcons.map(\.minX) == [14, 30.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 46.5)

        group.tabIndent = SidebarGridMetrics.levelStep
        copy.tabIndent = SidebarGridMetrics.levelStep
        #expect(frames(of: IconView.self, in: laidOut(group)).map(\.minX) == [30, 46.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 62.5)
    }

    @Test("A copy's dot starts the status column 74 from the right; a long word moves only its own dot")
    func dotColumn() {
        let column = width - SidebarGridMetrics.rightPadding - SidebarGridMetrics.statusColumn
        func dotX(_ display: CopyStateDisplay) -> CGFloat? {
            let row = AgentCopyRow()
            row.show(name: "agent-a19", state: display, hint: "")
            return frames(of: StatusDotView.self, in: laidOut(row)).first?.minX
        }
        #expect(dotX(.state(.working)) == column)
        #expect(dotX(.state(.clean)) == column)
        #expect(dotX(.workingWithChanges(additions: 797, deletions: 77)) == column)
        #expect(dotX(.state(.abandoned)).map { $0 < column } == true)
    }

    @Test("A state without a dot keeps the dot's place empty before its word, its counts 8 before that place")
    func wordColumn() {
        let row = AgentCopyRow()
        row.show(name: "fix/io", state: .state(.unmerged(additions: 24, deletions: 3)), hint: "")
        let state = laidOut(row).subviews.compactMap { $0 as? CopyStateView }.first
        let labels = state.map { frames(of: TextLabel.self, in: $0) } ?? []
        let origin = state?.frame.minX ?? 0
        // The counts, then the word; `unmerged` in mono is a little wider than the column's word room.
        #expect(labels.count == 2)
        let countsEnd = labels.first.map { origin + $0.maxX } ?? 0
        let wordStart = labels.last.map { origin + $0.minX } ?? 0
        #expect(wordStart - countsEnd == SidebarGridMetrics.countsGap + 7 + SidebarGridMetrics.dotGap)
        #expect(labels.last.map { origin + $0.maxX } == width - SidebarGridMetrics.rightPadding)
        #expect(
            wordStart <= width - SidebarGridMetrics.rightPadding - SidebarGridMetrics.statusColumn + 7
                + SidebarGridMetrics.dotGap
        )
    }
}
