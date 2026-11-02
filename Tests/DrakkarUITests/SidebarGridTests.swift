import AppKit
import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Sidebar grid")
struct SidebarGridTests {
    /// The sidebar's default width.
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

    @Test("Each level is 16 further in: chevrons at 9, 25 and 41, icons at 22, 38 and 54, names at 38, 54 and 70")
    func levels() {
        #expect((1...3).map(SidebarGridMetrics.chevronX(level:)) == [9, 25, 41])
        #expect((1...3).map(SidebarGridMetrics.iconX(level:)) == [22, 38, 54])
        #expect((1...3).map(SidebarGridMetrics.nameX(level:)) == [38, 54, 70])
    }

    @Test("The status column is 71 wide, wider only for a word that does not fit")
    func statusColumn() {
        #expect(SidebarGridMetrics.statusWidth(40) == 71)
        #expect(SidebarGridMetrics.statusWidth(90) == 90)
    }

    @Test("The links under a copy start at the text of its name")
    func copyLinks() {
        #expect(WorktreeRowMetrics.copyActionIndent == 56)
    }

    @Test("The group's ⑂ stands in the tabs' glyph column, its copies' one step in; under a tab one more")
    func iconColumns() {
        let group = WorktreeGroupRow()
        group.show(count: 2, isOpen: true, rollup: nil, clean: nil)
        let copy = AgentCopyRow()
        copy.show(name: "agent-a19", state: .state(.clean), hint: "")
        // The chevron, then the ⑂ centred in its 14-point column.
        let groupIcons = frames(of: IconView.self, in: laidOut(group))
        #expect(groupIcons.map(\.minX) == [9, 22.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 38.5)

        group.tabIndent = SidebarGridMetrics.levelStep
        copy.tabIndent = SidebarGridMetrics.levelStep
        #expect(frames(of: IconView.self, in: laidOut(group)).map(\.minX) == [25, 38.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 54.5)
    }

    @Test("A copy's dot starts the status column 81 from the right; a long word moves only its own dot")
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
        // The counts, then the word.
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

    @Test("A copy's state word is caption whatever the state holds; only +N −M is mono")
    func wordFont() {
        let caption = DesignTokens.Text.caption.nsFont
        let mono = DesignTokens.Text.monoSmall.nsFont
        let displays: [CopyStateDisplay] = [
            .state(.working), .workingWithChanges(additions: 18, deletions: 2),
            .state(.unmerged(additions: 24, deletions: 3)), .agentFiles(2), .state(.clean),
        ]
        for display in displays {
            let state = CopyStateView()
            state.show(display)
            state.frame = NSRect(origin: .zero, size: state.intrinsicContentSize)
            state.layoutSubtreeIfNeeded()
            let labels = state.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }
            #expect(labels.last?.font == caption, "\(display)")
            let counts = labels.dropLast().map { $0.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) }
            #expect(counts.allSatisfy { $0 as? NSFont == mono }, "\(display)")
        }
    }

    @Test("In Review's target list a copy's ⑂ sits at 22, its name at 38 and its state 8 from the right")
    func targetListColumns() {
        let row = AgentCopyRow(level: 1, rightPadding: 8)
        row.show(name: "fix/flaky-stale-lock", state: .state(.working), hint: nil)
        _ = laidOut(row)
        #expect(frames(of: IconView.self, in: row).first?.minX == 22.5)
        #expect(frames(of: TextLabel.self, in: row).first?.minX == 38)
        let state = row.subviews.compactMap { $0 as? CopyStateView }.first
        #expect(state?.frame.maxX == width - 8)
    }

    /// A tab of two panes, the first running `first`.
    private func tab(first: AgentKind) -> TabModel {
        let folder = URL(filePath: "/tmp/repo", directoryHint: .isDirectory)
        let tab = TabModel(workspacePath: folder)
        tab.add(PaneModel(kind: first, directory: folder), beside: nil, axis: .sideBySide)
        tab.add(PaneModel(kind: .shell, directory: folder), beside: nil, axis: .sideBySide)
        return tab
    }

    /// The frame of "2 panes" on a tab row.
    private func countFrame(_ row: TabRowView) -> NSRect? {
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        return all(row).first { ($0 as? NSTextField)?.stringValue == "2 panes" && !$0.isHidden }?.frame
    }

    @Test("A shell tab's 2 panes starts where a word of the status column does; with a status, 8 before the dot")
    func paneCount() throws {
        typealias Grid = SidebarGridMetrics
        let column = width - Grid.rightPadding - Grid.statusColumn
        let shell = TabRowView()
        shell.show(tab: tab(first: .shell), title: "shell", isCurrent: false, context: nil)
        let shellCount = try #require(countFrame(laidOut(shell)))
        #expect(shellCount.minX == column + 7 + Grid.dotGap)

        let claude = TabRowView()
        claude.show(tab: tab(first: .claude), title: "claude", isCurrent: false, context: nil)
        let claudeCount = try #require(countFrame(laidOut(claude)))
        let dot = try #require(frames(of: StatusDotView.self, in: claude).first)
        #expect(dot.minX == column)
        #expect(claudeCount.maxX == column - Grid.countsGap)
    }
}
