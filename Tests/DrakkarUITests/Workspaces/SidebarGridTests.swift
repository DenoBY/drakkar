import AppKit
import DrakkarCore
import DrakkarModel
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

    @Test("Each level is 17 further in: chevrons at 15, 32 and 49, icons at 30, 47 and 64, names at 47, 64 and 81")
    func levels() {
        #expect((1...3).map { SidebarGridMetrics.chevronX(level: $0) } == [15, 32, 49])
        #expect((1...3).map { SidebarGridMetrics.iconX(level: $0) } == [30, 47, 64])
        #expect((1...3).map { SidebarGridMetrics.nameX(level: $0) } == [47, 64, 81])
    }

    @Test("A group's chevron stands centred under the icon one level up: under a tab, at 37 under its glyph")
    func chevronUnderParentIcon() {
        typealias Grid = SidebarGridMetrics
        for level in 2...3 {
            let chevronMid = Grid.chevronX(level: level) + Grid.chevronSlot / 2
            #expect(chevronMid == Grid.iconX(level: level - 1) + Grid.iconColumn / 2)
        }
        #expect(Grid.chevronX(level: 2) + Grid.chevronSlot / 2 == 37)
    }

    @Test("The status column is the dot alone, wider only by a word before it")
    func statusColumn() {
        #expect(SidebarGridMetrics.statusColumn == Metrics.dotMedium)
        #expect(SidebarGridMetrics.statusWidth(0) == Metrics.dotMedium)
        #expect(SidebarGridMetrics.statusWidth(90) == 90)
    }

    @Test("The links under a copy start at the text of its name")
    func copyLinks() {
        #expect(WorktreeRowMetrics.copyActionIndent == 66)
    }

    @Test("The group's ⑂ stands in the tabs' glyph column, its copies' one step in; under a tab one more")
    func iconColumns() {
        let group = WorktreeGroupRow()
        group.show(count: 2, isOpen: true, rollup: nil, clean: nil)
        let copy = AgentCopyRow()
        copy.show(name: "agent-a19", state: .state(.clean), hint: "")
        // The chevron, then the ⑂ centred in its 14-point column.
        let groupIcons = frames(of: IconView.self, in: laidOut(group))
        #expect(groupIcons.map(\.minX) == [15, 30.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 47.5)

        group.tabIndent = SidebarGridMetrics.levelStep
        copy.tabIndent = SidebarGridMetrics.levelStep
        #expect(frames(of: IconView.self, in: laidOut(group)).map(\.minX) == [32, 47.5])
        #expect(frames(of: IconView.self, in: laidOut(copy)).first?.minX == 64.5)
    }

    @Test("A copy's dot ends 10 from the right whatever its word, which stands before it")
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
        #expect(dotX(.state(.abandoned)) == column)
    }

    @Test("A state without a dot keeps the dot's place empty after its word, its counts 8 before the word")
    func wordColumn() {
        let row = AgentCopyRow()
        row.show(name: "fix/io", state: .state(.unmerged(additions: 24, deletions: 3)), hint: "")
        let state = laidOut(row).subviews.compactMap { $0 as? CopyStateView }.first
        let labels = state.map { frames(of: TextLabel.self, in: $0) } ?? []
        let origin = state?.frame.minX ?? 0
        // The additions, the deletions, then the word.
        #expect(labels.count == 3)
        let countsEnd = labels.dropLast().last.map { origin + $0.maxX } ?? 0
        let wordStart = labels.last.map { origin + $0.minX } ?? 0
        #expect(wordStart - countsEnd == SidebarGridMetrics.countsGap)
        #expect(
            labels.last.map { origin + $0.maxX }
                == width - SidebarGridMetrics.rightPadding - Metrics.dotMedium - SidebarGridMetrics.dotGap
        )
    }

    @Test("A copy's state word is caption whatever the state holds, none while it works; only +N −M is mono")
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
            let shown = state.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }
            let hasWord = !display.shownWord.isEmpty
            if hasWord { #expect(shown.last?.font == caption, "\(display)") }
            let counts = (hasWord ? Array(shown.dropLast()) : shown).map {
                $0.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil)
            }
            #expect(counts.allSatisfy { $0 as? NSFont == mono }, "\(display)")
        }
    }

    @Test("In Review's target list a copy's ⑂ sits at 30, its name at 47 and its state 8 from the right")
    func targetListColumns() {
        let row = AgentCopyRow(level: 1, rightPadding: 8)
        row.show(name: "fix/flaky-stale-lock", state: .state(.working), hint: nil)
        _ = laidOut(row)
        #expect(frames(of: IconView.self, in: row).first?.minX == 30.5)
        #expect(frames(of: TextLabel.self, in: row).first?.minX == 47)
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

    @Test("A shell tab's 2 panes ends where a word of the status column does; with a calm status, 8 before the dot")
    func paneCount() throws {
        typealias Grid = SidebarGridMetrics
        let column = width - Grid.rightPadding - Grid.statusColumn
        let shell = TabRowView()
        shell.show(tab: tab(first: .shell), title: "shell", isCurrent: false, context: nil)
        let shellCount = try #require(countFrame(laidOut(shell)))
        #expect(shellCount.maxX == column - Grid.dotGap)

        let claude = TabRowView()
        claude.show(tab: tab(first: .claude), title: "claude", isCurrent: false, context: nil)
        let claudeCount = try #require(countFrame(laidOut(claude)))
        let dot = try #require(frames(of: StatusDotView.self, in: claude).first)
        #expect(dot.minX == column)
        #expect(claudeCount.maxX == column - Grid.countsGap)
    }

    /// A tab row of one agent pane `status` and `shells` shell panes, named `title`, laid out `rowWidth` wide.
    private func agentRow(
        _ status: AgentStatus = .idle,
        title: String = "claude",
        context: Int? = nil,
        isCurrent: Bool = false,
        shells: Int = 0,
        rowWidth: CGFloat
    ) -> TabRowView {
        let folder = URL(filePath: "/tmp/repo", directoryHint: .isDirectory)
        let tab = TabModel(workspacePath: folder)
        let pane = PaneModel(kind: .claude, directory: folder)
        pane.status = status
        tab.add(pane, beside: nil, axis: .sideBySide)
        for _ in 0..<shells {
            tab.add(PaneModel(kind: .shell, directory: folder), beside: nil, axis: .sideBySide)
        }
        let row = TabRowView()
        row.show(tab: tab, title: title, isCurrent: isCurrent, context: context.flatMap(ContextMeter.init(percent:)))
        row.frame = NSRect(x: 0, y: 0, width: rowWidth, height: 26)
        row.layoutSubtreeIfNeeded()
        return row
    }

    /// The visible text label of `row` reading `text`.
    private func label(_ text: String, in row: NSView) -> NSTextField? {
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        return all(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == text && !$0.isHidden }
    }

    private func meter(in row: NSView) -> ContextMeterView? {
        row.subviews.compactMap { $0 as? ContextMeterView }.first { !$0.isHidden }
    }

    /// The tooltip of the status column of `row`.
    private func statusHint(_ row: NSView) -> String? {
        row.subviews.compactMap { $0 as? StatusWordView }.first?.toolTip
    }

    @Test("A tab row of a working agent shows the dot alone, the word only in its tooltip")
    func calmRowDotOnly() {
        let row = agentRow(.working, rowWidth: width)
        #expect(label("working", in: row) == nil)
        #expect(statusHint(row) == "working")
    }

    @Test(
        "The bar stays while the whole name fits, from 175 at 81%; the share while the name keeps three letters, from 124",
        arguments: [(81, 175.0, 124.0), (53, 177.0, 126.0), (100, 182.0, 131.0)]
    )
    func meterGivesWay(percent: Int, withBar: CGFloat, withShare: CGFloat) throws {
        let whole = agentRow(context: percent, rowWidth: withBar)
        #expect(showsBar(whole))
        let wholeName = try #require(label("claude", in: whole))
        #expect(wholeName.frame.width >= wholeName.fittingSize.width)

        let shareOnly = agentRow(context: percent, rowWidth: withBar - 1)
        #expect(meter(in: shareOnly) != nil && !showsBar(shareOnly))
        #expect(statusHint(shareOnly) == "idle")

        let kept = agentRow(context: percent, rowWidth: withShare)
        #expect(meter(in: kept) != nil && !showsBar(kept))
        #expect(try #require(label("claude", in: kept)).frame.width >= 21)
        #expect(statusHint(kept) == "idle")

        let gone = agentRow(context: percent, rowWidth: withShare - 1)
        #expect(meter(in: gone) == nil)
        #expect(statusHint(gone) == "idle · Context \(percent)% full")
        let name = try #require(label("claude", in: gone))
        #expect(name.frame.width >= name.fittingSize.width)
    }

    @Test("The background work stands 8 before the dot, in caption; waiting is only in the tooltip")
    func backgroundWorkBeforeTheDot() throws {
        typealias Grid = SidebarGridMetrics
        let row = agentRow(.waiting(agents: 1), rowWidth: width)
        let column = width - Grid.rightPadding - Grid.statusColumn
        let work = try #require(label("1 agent", in: row))
        #expect(work.frame.maxX == column - Grid.countsGap)
        #expect(work.font == DesignTokens.Text.caption.nsFont)
        #expect(label("waiting", in: row) == nil)
        #expect(label("waiting · 1 agent", in: row) == nil)
        #expect(statusHint(row) == "waiting · 1 agent")
    }

    @Test("The background work goes as soon as the name would be cut; its tooltip stays")
    func backgroundWorkGivesWay() {
        let row = agentRow(
            .waiting(agents: 1),
            title: "a tab with a rather long name that runs on and on",
            rowWidth: width
        )
        #expect(label("1 agent", in: row) == nil)
        #expect(frames(of: StatusDotView.self, in: row).count == 1)
        #expect(statusHint(row) == "waiting · 1 agent")
    }

    @Test("On the selected row the background work is body text; muted fails on the selection")
    func backgroundWorkOnTheSelection() throws {
        let plain = try #require(label("1 agent", in: agentRow(.waiting(agents: 1), rowWidth: width)))
        let lit = try #require(label("1 agent", in: agentRow(.waiting(agents: 1), isCurrent: true, rowWidth: width)))
        #expect(plain.textColor == Theme.Color.textMuted.nsColor)
        #expect(lit.textColor == Theme.Color.textBody.nsColor)
    }

    @Test("2 panes is in the status tooltip once the row hides it, after the status and before the context share")
    func hiddenPanesInTheHint() {
        let narrow = agentRow(.waiting(agents: 1), context: 81, shells: 1, rowWidth: 76)
        #expect(label("2 panes", in: narrow) == nil)
        #expect(label("2", in: narrow) == nil)
        #expect(statusHint(narrow) == "waiting · 1 agent · 2 panes · Context 81% full")

        let wide = agentRow(.waiting(agents: 1), context: 81, shells: 1, rowWidth: 500)
        #expect(label("2 panes", in: wide) != nil)
        #expect(statusHint(wide) == "waiting · 1 agent")
    }

    @Test("The usage limit: a grey dot and limit with its time; narrow, limit alone with the time in the tooltip")
    func usageLimit() throws {
        let reset = try #require(Calendar.current.date(byAdding: .hour, value: 2, to: Date()))
        let status = AgentStatus.limit(resetsAt: reset)
        let timed = try #require(status.wordParts.timedWord)
        let wide = agentRow(status, rowWidth: width)
        let word = try #require(label(timed, in: wide))
        #expect(word.textColor == Theme.Color.textMuted.nsColor)
        let column = wide.subviews.compactMap { $0 as? StatusWordView }.first
        let dot = try #require(column?.subviews.first as? StatusDotView)
        #expect(dot.style == .limit)
        #expect(DotStyle.limit.fill == Theme.Color.statusIdle)
        #expect(statusHint(wide) == timed)
        let wholeName = try #require(label("claude", in: wide))
        #expect(wholeName.frame.width >= wholeName.fittingSize.width)

        // The time goes only where the name would keep less than three letters.
        let narrow = agentRow(status, title: "a tab with a rather long name", rowWidth: 150)
        #expect(label(timed, in: narrow) == nil)
        #expect(label("limit", in: narrow) != nil)
        #expect(statusHint(narrow) == timed)
        let cut = agentRow(status, title: "a tab with a rather long name", rowWidth: 180)
        #expect(label(timed, in: cut) != nil)
        #expect(try #require(label("a tab with a rather long name", in: cut)).frame.width >= 21)

        #expect(label("limit", in: agentRow(.limit(resetsAt: nil), rowWidth: width)) != nil)
    }

    @Test("A bare 2 on the row still leaves 2 panes to the tooltip")
    func shortPanesInTheHint() {
        let row = agentRow(shells: 1, rowWidth: 136)
        #expect(label("2", in: row) != nil)
        #expect(label("2 panes", in: row) == nil)
        #expect(statusHint(row) == "idle · 2 panes")
    }

    @Test("A tab of one pane names no panes in its tooltip, however narrow")
    func onePaneHint() {
        #expect(statusHint(agentRow(rowWidth: 140)) == "idle")
    }

    @Test("A tab without a status column says 2 panes over the row while it hides them, nothing while it shows them")
    func shellTabHint() {
        let row = TabRowView()
        row.show(tab: tab(first: .shell), title: "shell", isCurrent: false, context: nil)
        row.frame = NSRect(x: 0, y: 0, width: 100, height: 26)
        row.layoutSubtreeIfNeeded()
        #expect(label("2 panes", in: row) == nil)
        #expect(row.toolTip == "2 panes")
        #expect(statusHint(row) == nil)

        row.frame = NSRect(x: 0, y: 0, width: width, height: 26)
        row.layoutSubtreeIfNeeded()
        #expect(label("2 panes", in: row) != nil)
        #expect(row.toolTip == nil)
        #expect(statusHint(row) == nil)
    }

    @Test("A tab with a status column keeps its hints there, none over the row")
    func agentTabHasNoRowHint() {
        #expect(agentRow(shells: 1, rowWidth: 140).toolTip == nil)
    }

    /// True when the row's meter shows its bar.
    private func showsBar(_ row: NSView) -> Bool {
        meter(in: row)?.subviews.contains { !($0 is NSTextField) && !$0.isHidden } == true
    }

    @Test(
        "A row keeps the share and the work without the bar from 197 at 81%; 29 more bring the bar back",
        arguments: [(81, 197.0, 225.0), (53, 199.0, 227.0), (100, 204.0, 232.0)]
    )
    func barGivesWayToTheWork(percent: Int, least: CGFloat, withBar: CGFloat) throws {
        let row = agentRow(.waiting(agents: 1), context: percent, rowWidth: least)
        let shown = try #require(meter(in: row))
        #expect(!showsBar(row))
        #expect(shown.toolTip == "Context \(percent)% full")
        let name = try #require(label("claude", in: row))
        let work = try #require(label("1 agent", in: row))
        #expect(name.frame.width >= name.fittingSize.width)
        #expect(name.frame.maxX <= shown.frame.minX && shown.frame.maxX <= work.frame.minX)
        #expect(statusHint(row) == "waiting · 1 agent")

        let narrower = agentRow(.waiting(agents: 1), context: percent, rowWidth: least - 1)
        #expect(label("1 agent", in: narrower) == nil && showsBar(narrower))
        #expect(!showsBar(agentRow(.waiting(agents: 1), context: percent, rowWidth: withBar)))
        #expect(showsBar(agentRow(.waiting(agents: 1), context: percent, rowWidth: withBar + 1)))
    }

    @Test("The share keeps its level's colour without the bar")
    func shareColourWithoutTheBar() {
        let row = agentRow(.waiting(agents: 1), context: 81, rowWidth: 200)
        #expect(!showsBar(row))
        #expect(label("81%", in: row)?.textColor == Theme.Color.statusError.nsColor)
    }

    @Test("On a wide row the bar stands beside everything else")
    func barOnAWideRow() {
        let row = agentRow(.waiting(agents: 1), context: 81, shells: 1, rowWidth: 500)
        #expect(showsBar(row))
        #expect(label("81%", in: row) != nil && label("1 agent", in: row) != nil && label("2 panes", in: row) != nil)
    }

    @Test("A long name sends the work to the tooltip; the bar stays, as going would not show the name whole")
    func longNameKeepsTheBar() {
        let row = agentRow(
            .waiting(agents: 1),
            title: "a tab with a rather long name that runs on and on",
            context: 81,
            rowWidth: width
        )
        #expect(label("1 agent", in: row) == nil)
        #expect(showsBar(row))
        #expect(statusHint(row) == "waiting · 1 agent")
    }

    @Test("A very narrow row has no share, in the tooltip instead; the name stays")
    func veryNarrowRow() throws {
        let row = agentRow(.waiting(agents: 1), context: 81, rowWidth: 106)
        #expect(meter(in: row) == nil)
        #expect(try #require(label("claude", in: row)).frame.width > 0)
        #expect(statusHint(row) == "waiting · 1 agent · Context 81% full")
    }

    /// Rows of one group at `rowWidth`, the last one's tab indent `tabIndent`.
    private func group(
        _ displays: [CopyStateDisplay],
        tabIndent: CGFloat = 0,
        rowWidth: CGFloat? = nil
    ) -> [AgentCopyRow] {
        let columns = CopyCountColumns(displays)
        return displays.enumerated().map { index, display in
            let row = AgentCopyRow()
            row.tabIndent = tabIndent
            row.show(name: "agent-a319683d467afcdd\(index)", state: display, columns: columns, hint: "claude's copy")
            row.frame = NSRect(x: 0, y: 0, width: rowWidth ?? width, height: 26)
            row.layoutSubtreeIfNeeded()
            return row
        }
    }

    private func nameFrame(_ row: AgentCopyRow) -> NSRect? {
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        return all(row).compactMap { $0 as? TextLabel }.first { $0.stringValue.hasPrefix("agent-") }?.frame
    }

    private func labelEnd(_ text: String, in row: AgentCopyRow) -> CGFloat? {
        func all(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(all) }
        let label = all(row).compactMap { $0 as? TextLabel }.first { $0.stringValue == text && !$0.isHidden }
        return label.map { $0.convert($0.bounds, to: row).maxX }
    }

    @Test("Copies with counts share columns: one width of name, plus and minus ending on one line")
    func countColumns() throws {
        let unmerged = CopyStateDisplay.state(.unmerged(additions: 327, deletions: 31))
        let displays: [CopyStateDisplay] = [
            unmerged, .state(.unmerged(additions: 13, deletions: 2)), .state(.unmerged(additions: 0, deletions: 0)),
        ]
        let rows = group(displays, rowWidth: 300)
        let names = rows.compactMap(nameFrame).map(\.width)
        #expect(names[0] == names[1])
        #expect(names[2] > names[1])
        #expect(labelEnd("−31", in: rows[0]) == labelEnd("−2", in: rows[1]))
        #expect(labelEnd("+327", in: rows[0]) == labelEnd("+13", in: rows[1]))
        #expect(rows[1].spokenState == "+13 −2  unmerged")
        #expect(rows[1].toolTip == "agent-a319683d467afcdd1 · claude's copy")
    }

    @Test("A copy's neighbour grows from +13 to +327: the row that kept its own state still moves its name")
    func columnsRegrow() throws {
        let display = CopyStateDisplay.state(.unmerged(additions: 13, deletions: 2))
        let row = AgentCopyRow()
        row.show(name: "agent-a1", state: display, columns: CopyCountColumns([display]), hint: nil)
        row.frame = NSRect(x: 0, y: 0, width: width, height: 26)
        row.layoutSubtreeIfNeeded()
        let before = try #require(nameFrame(row)).width
        let wider = CopyCountColumns([display, .state(.unmerged(additions: 327, deletions: 2))])
        row.show(name: "agent-a1", state: display, columns: wider, hint: nil)
        row.layoutSubtreeIfNeeded()
        #expect(try #require(nameFrame(row)).width < before)
    }

    @Test("Under a tab on 280 a group with +327 −31 sends its counts to the tooltip; under the workspace it keeps them")
    func countsGiveWay() throws {
        // The sidebar's 280 is a row of 256.
        let displays: [CopyStateDisplay] = [
            .state(.unmerged(additions: 327, deletions: 31)), .state(.unmerged(additions: 13, deletions: 2)),
        ]
        let underTab = group(displays, tabIndent: SidebarGridMetrics.levelStep, rowWidth: 256)
        #expect(labelEnd("+327", in: underTab[0]) == nil)
        #expect(labelEnd("+13", in: underTab[1]) == nil)
        #expect(underTab[0].toolTip == "agent-a319683d467afcdd0 · +327 −31 · claude's copy")
        #expect(underTab[0].spokenState == "+327 −31  unmerged")
        let name = try #require(nameFrame(underTab[0]))
        #expect(name.width > WorktreeRowMetrics.minCopyName)

        // Enough more to leave the name its 33.
        let barely = group(displays, tabIndent: SidebarGridMetrics.levelStep, rowWidth: 268)
        #expect(labelEnd("+327", in: barely[0]) != nil)
        #expect(labelEnd("+13", in: barely[1]) != nil)

        let underWorkspace = group(displays, rowWidth: 256)
        #expect(labelEnd("+327", in: underWorkspace[0]) != nil)
        #expect(underWorkspace[0].toolTip == "agent-a319683d467afcdd0 · claude's copy")
    }

    @Test("Only a subagent's folder loses agent-: a workflow's copy and any branch read as they are")
    func shownNames() {
        let names = [SubagentCopyNames(agentPrefix: "agent-", workflowPrefix: "wf_")]
        func shown(_ name: String, folder: String) -> String {
            AgentCopyRow.shownName(name, folder: folder, copyNames: names)
        }
        #expect(shown("agent-a7c1fc", folder: "agent-a7c1fc") == "a7c1fc")
        #expect(shown("wf_run-1", folder: "wf_run-1") == "wf_run-1")
        #expect(shown("fix/io", folder: "agent-a7c1fc") == "fix/io")
        #expect(shown("agent-fix", folder: "agent-a7c1fc") == "agent-fix")
    }

    @Test("The row shows the short name and reads the whole one to VoiceOver and in its tooltip")
    func fullNameStays() {
        let row = AgentCopyRow()
        row.show(name: "agent-a7c1fc", shownName: "a7c1fc", state: .state(.clean), hint: nil)
        _ = laidOut(row)
        #expect(label("a7c1fc", in: row) != nil)
        #expect(row.accessibilityLabel() == "agent-a7c1fc")
        #expect(row.toolTip == "agent-a7c1fc")
    }

    @Test("A copy's ⑂ stands under its parent's text: the drawing's edge at the text of the group's title")
    func copyIconUnderParentText() throws {
        let copy = AgentCopyRow()
        copy.show(name: "agent-a19", state: .state(.clean), hint: nil)
        let icon = try #require(frames(of: IconView.self, in: laidOut(copy)).first)
        // The ⑂ has 1.68 of air at 13 points; the title's label 2 of inset from its frame.
        let titleText = SidebarGridMetrics.nameX(level: 1) + ContextMeterMetrics.labelInset
        #expect(abs(icon.minX + 1.68 - titleText) < 0.5)
    }

    @Test("A workspace row's chip and × end on the status column's right edge, its text at 30")
    func chipAndStopOnTheGrid() throws {
        func row(_ change: (inout WorkspaceRowContent) -> Void) -> WorkspaceRowView {
            var content = WorkspaceRowContent(
                name: "cart",
                note: "working",
                status: .idle,
                noteColor: Theme.Color.textMuted,
                isCurrent: false
            )
            change(&content)
            let row = WorkspaceRowView()
            row.show(content)
            row.frame = NSRect(x: 0, y: 0, width: width, height: 44)
            row.layoutSubtreeIfNeeded()
            return row
        }
        let edge = width - SidebarGridMetrics.rightPadding
        let withChip = row { $0.diff = (additions: 66, deletions: 117) }
        let chip = try #require(withChip.subviews.compactMap { $0 as? DiffStatChip }.first)
        #expect(chip.frame.maxX == edge)
        #expect(label("cart", in: withChip)?.frame.minX == 30)

        let running = row { $0.runningSetup = "make" }
        let stop = try #require(running.subviews.compactMap { $0 as? ChromeButton }.first { !$0.isHidden })
        #expect(stop.frame.maxX == edge)
    }

    @Test("The +N −M chip's border lightens under the pointer and goes back once the pointer is not over it")
    func chipHover() throws {
        let chip = DiffStatChip()
        chip.show(additions: 66, deletions: 117)
        chip.frame = NSRect(origin: .zero, size: chip.fittingSize)
        let event = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
        #expect(chip.border == Theme.Color.borderControl)
        #expect(chip.background == nil)
        chip.mouseEntered(with: event)
        #expect(chip.border == Theme.Color.textDisabled)
        #expect(chip.background == nil)
        chip.mouseExited(with: event)
        #expect(chip.border == Theme.Color.borderControl)

        // Moved from under the pointer by a scroll or a layout, it gets no `mouseExited`.
        chip.mouseEntered(with: event)
        chip.updateTrackingAreas()
        #expect(chip.border == Theme.Color.borderControl)
    }

    @Test("EXTERNAL: the label where YOUR BRANCH's is, its count 8 after it, the chevron in New workspace's ⌄ column")
    func externalHeader() throws {
        let header = ExternalHeader()
        header.show(count: 3, isOpen: false)
        header.frame = NSRect(x: 0, y: 0, width: width, height: WorkspacesSidebarMetrics.labelHeight)
        header.layoutSubtreeIfNeeded()
        let own = SectionLabel()
        own.text = "YOUR BRANCH"
        own.frame = header.frame
        own.layoutSubtreeIfNeeded()
        let inset = ContextMeterMetrics.labelInset
        let name = try #require(label("EXTERNAL", in: header) as? TextLabel)
        let ownName = try #require(label("YOUR BRANCH", in: own))
        #expect(name.convert(name.bounds, to: header).minX == ownName.convert(ownName.bounds, to: own).minX)
        let count = try #require(label("3", in: header))
        let nameEnd = name.convert(name.bounds, to: header).minX + name.fittingWidth - inset
        #expect(abs(count.frame.minX + inset - (nameEnd + DesignTokens.Space.s8)) < 0.01)

        let split = SplitChromeButton("New workspace", onMain: {}, onMore: { _ in })
        split.frame = NSRect(x: 0, y: 0, width: width, height: Metrics.modeRowHeight)
        split.layoutSubtreeIfNeeded()
        let chevron = try #require(header.subviews.compactMap { $0 as? IconView }.first)
        #expect(split.more.frame.maxX == width)
        let statusDotMidX = width - SidebarGridMetrics.rightPadding - Metrics.dotMedium / 2
        #expect(abs(split.more.frame.midX - statusDotMidX) <= 0.5)
        #expect(chevron.icon == .chevronRight)
        #expect(abs(chevron.frame.midX - split.more.frame.midX) < 0.01)
        #expect(chevron.frame.minX > count.frame.maxX)

        header.show(count: 3, isOpen: true)
        #expect(chevron.icon == .chevronDown)
    }

    @Test("A child workspace's ring stands at 30, in the column of its parent's tab glyphs")
    func childRing() {
        #expect(WorkspaceRowContent.indent(ofDepth: 1) + 14 == SidebarGridMetrics.iconX(level: 1))
    }

    @Test("While a workspace is renamed its row has no dot, the field's text where the name was")
    func renameRow() {
        let row = WorkspaceRenameRow(name: "cart")
        row.frame = NSRect(x: 0, y: 0, width: width, height: 74)
        row.layoutSubtreeIfNeeded()
        #expect(frames(of: StatusDotView.self, in: row).isEmpty)
        #expect(row.field.frame.minX == WorkspaceRowContent.textX - 7)
    }

    @Test("+ New workspace: the plus centred under the rows' rings, the title on the line of their text")
    func newWorkspaceButton() {
        let button = ChromeButton("New workspace", icon: .plus, style: .row)
        WorkspaceRowContent.alignWithRows(button)
        let iconX = button.leadingPadding ?? 0
        #expect(iconX + button.iconSize / 2 == 18)
        #expect(iconX + button.iconSize + (button.iconTitleGap ?? 0) == 32)
    }
}
