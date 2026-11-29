#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// ⌘F in a shell with long output: the find card counts the matches from the top, ↵ and ⌘G go up the output,
/// ⇧⌘G down, a jump lands below the card, more output keeps the current number, ⌘G works from the terminal
/// where Esc goes to the shell, Esc in the field closes; the wheel shows the thin scroller, ⌘F scrolled up
/// starts from the last match on screen, and dragging the scroller's knob takes the screen down.
enum TerminalFindScenario {
    /// Printed on every tenth of 200 rows; the typed command spells it `mark-$((6*7))`, so it never matches.
    static let word = "mark-42"
    static let matches = 20

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarTerminal/",
            "Sources/DrakkarUI/Tabs/TerminalFindCard.swift",
            "Sources/DrakkarUI/Tabs/TerminalScroller.swift",
            "Sources/DrakkarUI/Tabs/TerminalLink.swift",
            "Sources/DrakkarUI/Files/FilesControls.swift",
            "Sources/DrakkarUI/Sessions/SessionsControls.swift",
        ).adding(Scenarios.tabs),
        summary:
            "A shell prints 200 rows, every tenth with mark-42; ⌘F and mark-42 show 20 of 20, ↵ and ⌘G go up, "
            + "⇧⌘G down, Esc closes; the wheel shows the scroller, its knob dragged down shows the last row"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let pane = try await openShell(project: project, window: window, s: s)
        let terminal = try s.ui.terminal(of: pane)

        try await s.step("Print 200 rows, every tenth with \(word)") {
            s.user.type(
                "for i in $(seq 200); do (( i % 10 )) && echo \"row $i\" || echo \"row $i mark-$((6*7))\"; done\n",
                in: window
            )
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("row 200 \(word)"), "the last row on screen", got: s.tail(screen))
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell back at its prompt",
                got: "still printing"
            )
        }

        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let card = try findCard(in: window, s: s)
            try s.check(card.hasFocus, "the find field focused", got: s.ui.focus(in: window))
        }

        try await s.step("Type \(word)") {
            s.user.type(word, in: window)
        } expect: {
            // At the bottom of the output the newest match is current, counted from the top.
            try requireCurrent(matches, of: terminal, in: window, s: s)
        }
        await s.shot("find", of: window)

        try await s.step("Press Return") {
            s.user.type("\n", in: window)
        } expect: {
            try requireCurrent(matches - 1, of: terminal, in: window, s: s)
        }

        try await s.step("Press ⌘G") {
            try s.user.press("g", .command, in: window)
        } expect: {
            try requireCurrent(matches - 2, of: terminal, in: window, s: s)
        }

        try await s.step("Press ⇧⌘G") {
            try s.user.press("G", .command, in: window)
        } expect: {
            try requireCurrent(matches - 1, of: terminal, in: window, s: s)
        }

        try await s.prepare("The shell prints ten rows more, one with \(word)") {
            terminal.sendText(
                "for i in $(seq 201 210); do (( i % 10 )) && echo \"row $i\" || echo \"row $i mark-$((6*7))\"; done",
                submit: true
            )
        }
        try await s.step("Look at the counter") {
        } expect: {
            // The new match is counted, the current one keeps its number.
            try requireCurrent(matches - 1, of: terminal, afterOutput: true, in: window, s: s)
        }

        let older = matches - 1 - 15
        try await s.step("Press Return 15 times") {
            for _ in 0..<15 { s.user.type("\n", in: window) }
        } expect: {
            try requireCurrent(older, of: terminal, afterOutput: true, in: window, s: s)
            try requireClearOfCard(row: older * 10, of: terminal, pane: pane, in: window, s: s)
        }
        await s.shot("find-older", of: window)
        try await moveFromTerminal(terminal, pane: pane, current: older, in: window, s: s)

        try await s.step("Press ⌘A in the find field and type “ 40 \(word)” with a space first") {
            try s.user.press("a", .command, in: window)
            s.user.type(" 40 \(word)", in: window)
        } expect: {
            // The spaces reach libghostty as typed: row 40 matches, row 140 does not.
            let search = try s.found(terminal.search, "find open")
            try ScenarioCheckFailure.requireEqual(search.total, 1, "the matches")
            _ = try s.ui.label("1 of 1", in: window, inside: findCard(in: window, s: s))
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(terminal.search == nil, "find closed", got: "\(terminal.search as Any)")
            try s.check(visibleCard(in: window, s: s) == nil, "the find card gone", got: "still on screen")
            try s.requireTyping(into: pane, in: window)
        }
        try await scroll(terminal, pane: pane, in: window, s: s)
    }

    /// With find open, a click puts the keyboard in the terminal: ⌘G still moves, Esc goes to the shell and
    /// leaves find open, ⌘F goes back to the field.
    private static func moveFromTerminal(
        _ terminal: TerminalView,
        pane: PaneModel,
        current: Int,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the terminal") {
            let middle = terminal.convert(NSPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: nil)
            try s.user.click(at: middle, in: window)
        } expect: {
            try s.requireTyping(into: pane, in: window)
            _ = try findCard(in: window, s: s)
        }

        try await s.step("Press ⌘G in the terminal") {
            try s.user.press("g", .command, in: window)
        } expect: {
            try requireCurrent(current - 1, of: terminal, afterOutput: true, in: window, s: s)
            try s.requireTyping(into: pane, in: window)
        }

        try await s.step("Press Esc in the terminal") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            // Esc belongs to the program there; find stays open.
            try requireCurrent(current - 1, of: terminal, afterOutput: true, in: window, s: s)
        }

        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let card = try findCard(in: window, s: s)
            try s.check(card.hasFocus, "the find field focused", got: s.ui.focus(in: window))
            try requireCurrent(current - 1, of: terminal, afterOutput: true, in: window, s: s)
        }
    }

    /// ⌘F scrolled up to the first row: the current match is the last one on screen, which stays put.
    private static func findFromTop(_ terminal: TerminalView, pane: PaneModel, in window: NSWindow, s: ScenarioContext)
        async throws
    {
        let rows = try s.ui.screen(of: pane).components(separatedBy: "\n").compactMap { line in
            line.hasPrefix("row ") ? Int(line.dropFirst(4).prefix { $0.isNumber }) : nil
        }
        let lastOnScreen = try s.found(rows.max(), "rows on screen") / 10
        try await s.step("Press ⌘F and type \(word)") {
            try s.user.press("f", .command, in: window)
            s.user.type(word, in: window)
        } expect: {
            try requireCurrent(lastOnScreen, of: terminal, afterOutput: true, in: window, s: s)
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("row 1\n"), "the screen still at the first row", got: s.tail(screen))
        }
        await s.shot("find-scrolled-up", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(terminal.search == nil, "find closed", got: "\(terminal.search as Any)")
        }
    }

    /// The match on `row` is on screen below the find card, not under it.
    private static func requireClearOfCard(
        row: Int,
        of terminal: TerminalView,
        pane: PaneModel,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let lines = try s.ui.screen(of: pane).components(separatedBy: "\n")
        let card = try findCard(in: window, s: s)
        let covered = Int((card.frame.maxY / terminal.rowHeight).rounded(.up))
        let line = try s.found(lines.firstIndex(of: "row \(row) \(word)"), "row \(row) on screen")
        try ScenarioCheckFailure.requireEqual(line, covered, "the screen line of row \(row), the first below the card")
    }

    /// Scrolls up with the wheel, then drags the scroller's knob to the bottom.
    private static func scroll(_ terminal: TerminalView, pane: PaneModel, in window: NSWindow, s: ScenarioContext)
        async throws
    {
        let middle = terminal.convert(NSPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: nil)
        try await s.step("Scroll up over the terminal") {
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: -100_000), in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("row 1\n"), "the first row on screen", got: s.tail(screen))
            try requireScroller(shown: true, in: window, s: s)
        }
        await s.shot("scroller", of: window)
        try await findFromTop(terminal, pane: pane, in: window, s: s)

        try await s.step("Drag the scroller's knob to the bottom") {
            let scroller = try s.found(scroller(in: window, s: s), "the scroller")
            let knob = scroller.convert(scroller.knobFrame, to: nil)
            try s.user.drag(
                at: NSPoint(x: knob.midX, y: knob.midY),
                by: NSSize(width: 0, height: scroller.bounds.height),
                in: window
            )
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("row 210 \(word)"), "the last row on screen", got: s.tail(screen))
        }
    }

    private static func openShell(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> PaneModel
    {
        try await s.step("Choose File › New Shell Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            let pane = try s.found(project.activeTab?.focusedPane, "a focused pane")
            try s.check(pane.kind == .shell, "a shell pane", got: "a \(pane.kind) pane")
            try s.requireTyping(into: pane, in: window)
            // The shell marks its prompt (OSC 133) once its startup files ran: typing before that may be lost.
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell at its prompt",
                got: "the shell still starting"
            )
        }
        return try s.found(project.activeTab?.focusedPane, "the shell pane")
    }

    private static func visibleCard(in window: NSWindow, s: ScenarioContext) -> TerminalFindCard? {
        s.ui.views(in: window).lazy.compactMap { $0 as? TerminalFindCard }.first { !$0.isHiddenOrHasHiddenAncestor }
    }

    private static func findCard(in window: NSWindow, s: ScenarioContext) throws -> TerminalFindCard {
        try s.found(visibleCard(in: window, s: s), "the find card")
    }

    private static func scroller(in window: NSWindow, s: ScenarioContext) -> TerminalScroller? {
        s.ui.views(in: window).lazy.compactMap { $0 as? TerminalScroller }.first { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The counter and libghostty agree that match `position` is current, of ``matches``, or of one more
    /// once the shell printed ten more rows.
    private static func requireCurrent(
        _ position: Int,
        of terminal: TerminalView,
        afterOutput: Bool = false,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let search = try s.found(terminal.search, "find open")
        let total = afterOutput ? matches + 1 : matches
        try ScenarioCheckFailure.requireEqual(search.total, total, "the matches of \(word)")
        try ScenarioCheckFailure.requireEqual(search.position, position, "the current match")
        _ = try s.ui.label("\(position) of \(total)", in: window, inside: findCard(in: window, s: s))
    }

    /// The scroller shows or not.
    private static func requireScroller(shown: Bool, in window: NSWindow, s: ScenarioContext) throws {
        let scroller = try s.found(scroller(in: window, s: s), "the scroller")
        try s.check(scroller.isScrollable, "output that does not fit the screen", got: "no scrollback reported")
        try s.check(scroller.isShown == shown, "the scroller \(shown ? "shown" : "hidden")", got: "the other way")
    }
}
#endif
