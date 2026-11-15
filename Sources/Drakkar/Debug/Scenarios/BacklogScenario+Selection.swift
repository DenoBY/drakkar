#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Several tasks selected in the Backlog: with the mouse and the keys, in the card and on the pasteboard, in the row's
/// menu and held by their workspaces; the card's text selected as text.
extension BacklogScenario {
    /// What the steps work on.
    struct Place {
        let project: ProjectStore
        let backlog: BacklogStore
        let window: NSWindow
        /// The agent in main.
        let pane: PaneModel
        let screen: BacklogScreen
        /// Where ⌘C copies tasks to in this scenario.
        let pasteboard: NSPasteboard
    }

    private static let oneHints = "↑↓ select · ⇧↑↓ extend · ↵ open · ⌘C copy · ⌘F filter · Esc clear filters"
    private static let severalHints = "↑↓ select · ⇧↑↓ extend · ⌘C copy · ⌘⌫ delete · ⌘F filter · Esc one task"
    private static let heldHints = "↑↓ select · ⇧↑↓ extend · ⌘C copy · ⌘F filter · Esc one task"

    // MARK: - Several tasks

    /// Everything several tasks in Todo go through, from the third task the agent adds to Undo of their Delete.
    static func selectSeveral(_ place: Place, s: ScenarioContext) async throws {
        try await addIdea(place, s: s)
        try await noStartAgent(place, s: s)
        try await selectWithMouse(place, s: s)
        try await selectWithKeys(place, s: s)
        try await returnOpensNothing(place, s: s)
        try await doubleClickOpensOne(place, s: s)
        try await selectAllAndEscape(place, s: s)
        try await severalInMenu(place, s: s)
        try await moveAndFold(place, s: s)
        try await deleteSeveral(place, s: s)
    }

    /// The agent adds #3 while the Backlog is in front.
    private static func addIdea(_ place: Place, s: ScenarioContext) async throws {
        try await s.step("The agent adds a third task with backlog_add", within: .seconds(30)) {
            let arguments = #"{"title":"\#(ideaTitle)","label":"idea"}"#
            try callAgent(BacklogMCPTools.backlogAdd, arguments, place, s: s)
        } expect: {
            try requireAnswer("Added task #3 to the top of Todo.", place, s: s)
            try ScenarioCheckFailure.requireEqual(place.backlog.tasks.map(\.number), [3, 2, 1], "the tasks")
            _ = try row(3, in: place.window, s: s)
            try requireOne(1, place, s: s)
        }
    }

    /// Todo has no Start agent, on the card or in the menu; In progress in Move to says who takes a task.
    private static func noStartAgent(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await s.step("Click the #1 row") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try requireOne(1, place, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
            try s.check((try? s.ui.button("Start agent", in: window)) == nil, "no Start agent", got: "a button")
            _ = try s.ui.label(oneHints, in: window)
        }

        try await s.step("Right-click the #1 row") {
            try s.user.rightClick(try row(1, in: window, s: s))
        } expect: {
            for title in ["Open", "Copy", "Move to", "Label", "Delete"] {
                _ = try s.ui.menuItem(title, in: window)
            }
            for title in ["Start agent", "Start agent in new workspace", "Go to workspace", "Go to session"] {
                try s.check(!hasMenuItem(title, in: window, s: s), "no \(title) in the menu", got: "there")
            }
        }
        await s.shot("row-menu", of: window)

        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            let progress = try s.ui.menuItem("In progress", in: window)
            try s.check(!progress.isAccessibilityEnabled(), "In progress off", got: "on")
            _ = try s.ui.label("by an agent", in: window, inside: progress)
            // The ✓ is for the status they share.
            _ = try s.ui.label("✓", in: window, inside: try s.ui.menuItem("Todo", in: window))
        }

        try await closeMenus(window: window, s: s)
    }

    /// ⌘-click and ⇧-click, ⌘C of several and of one in the list's order, a click on the last one leaving one.
    private static func selectWithMouse(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await s.step("⌘-click the #3 row") {
            try click(3, holding: .command, place, s: s)
        } expect: {
            try requireSeveral([3, 1], place, s: s)
            _ = try s.ui.label(severalHints, in: window)
            // The card leaves what one task has: Status, Label and ✎.
            try s.check((try? s.ui.button("Edit", in: window)) == nil, "no ✎", got: "shown")
        }
        await s.shot("several", of: window)

        // #1 was selected first: the lines go in the list's order, not the clicks'.
        var saw = false
        try await s.step("Press ⌘C") {
            try pressCopy(place, s: s)
        } expect: {
            if !saw {
                _ = try s.notice("Copied 2 tasks", in: window)
                // After the place it comes from, as every notice says it.
                let told = "#3, #1 · paste with ⌘V"
                try s.check(s.noticeTells(told, in: window), "the notice saying “\(told)”", got: "another text")
                saw = true
            }
            try requireCopied(lines(of: [3, 1]), place)
            try requireOne(1, place, s: s)
        }

        try await s.step("⌘-click the #3 row after the copy") {
            try click(3, holding: .command, place, s: s)
        } expect: {
            try requireSeveral([3, 1], place, s: s)
        }

        try await s.step("⌘-click the #3 row again") {
            try click(3, holding: .command, place, s: s)
        } expect: {
            try requireOne(1, place, s: s)
            _ = try s.ui.label(oneHints, in: window)
        }

        saw = false
        try await s.step("Press ⌘C with one task") {
            try pressCopy(place, s: s)
        } expect: {
            if !saw {
                _ = try s.notice("Copied #1", in: window)
                saw = true
            }
            try requireCopied(lines(of: [1]), place)
        }

        try await s.step("Click the #3 row") {
            try s.user.press(try row(3, in: window, s: s))
        } expect: {
            try requireOne(3, place, s: s)
        }

        try await s.step("⇧-click the #1 row") {
            try click(1, holding: .shift, place, s: s)
        } expect: {
            try requireSeveral([3, 2, 1], place, s: s)
        }

        try await s.step("Click the #1 row, the last one selected") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try requireOne(1, place, s: s)
        }
    }

    /// ⇧↑ grows the range from #1 up, ⇧↓ shrinks it.
    private static func selectWithKeys(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        let up = String(Arrow.up)
        let down = String(Arrow.down)
        try await s.step("Press ⇧↑ twice") {
            s.user.pressInFocus(up, .shift, in: window)
            s.user.pressInFocus(up, .shift, in: window)
        } expect: {
            try requireSeveral([3, 2, 1], place, s: s)
        }
        try await s.step("Press ⇧↓") {
            s.user.pressInFocus(down, .shift, in: window)
        } expect: {
            try requireSeveral([2, 1], place, s: s)
        }
    }

    /// ↵ over several tasks opens nothing, in the list or in Filter.
    private static func returnOpensNothing(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await s.step("Press ↵ with several selected") {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try s.check(place.screen.opened == nil, "nothing opened", got: "#\(place.screen.opened ?? 0)")
            try requireSeveral([2, 1], place, s: s)
        }

        try await s.step("Press ⌘F (Filter)") {
            try s.user.press("f", .command, in: window)
        } expect: {
            try s.check(
                isEditing(try query(in: window, s: s), in: window),
                "Filter focused",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Press ↵ in Filter") {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try s.check(place.screen.opened == nil, "nothing opened", got: "#\(place.screen.opened ?? 0)")
            try requireSeveral([2, 1], place, s: s)
        }

        // An empty Filter gives the keys back and keeps what is selected.
        try await s.step("Press Esc in Filter") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
            try requireSeveral([2, 1], place, s: s)
        }
    }

    /// A double click leaves one task and opens it over the whole area, its title as text; Esc goes back to its row.
    private static func doubleClickOpensOne(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await s.step("Double-click the #3 row") {
            let spot = try UIProbe.emptySpot(of: try row(3, in: window, s: s))
            try s.user.doubleClick(at: spot, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(place.screen.opened, 3, "the task opened")
            try ScenarioCheckFailure.requireEqual(place.screen.selection, [3], "the tasks selected")
            try ScenarioCheckFailure.requireEqual(cardTexts(in: window, s: s), [ideaTitle], "the text over the area")
            // The bar over the task stands on the tab strip's line, as the bars of the other modes.
            let back = try s.ui.button("Backlog", in: window)
            let task = try s.found(back.superview, "the task over the area")
            // The bar is the task's backmost view, under its buttons.
            try s.ui.requireStripHigh(try s.found(task.subviews.first, "the bar over the task"), in: window)
            try s.ui.requireOnStripLine(back, in: window)
            try s.ui.requireOnStripLine(try s.ui.button("Edit", in: window, inside: task), in: window)
            try s.check(
                (window.firstResponder as? NSView)?.accessibilityLabel() == "Task",
                "the task with the keys",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(place.screen.opened == nil, "the task closed", got: "still open")
            try requireOne(3, place, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
        }
    }

    /// ⌘A takes every row a filter shows; a filter takes off what it hides; Esc leaves one, the next clears the filter.
    private static func selectAllAndEscape(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await s.step("Press ⌘A") {
            try s.user.press("a", .command, in: window)
        } expect: {
            try requireSeveral([3, 2, 1], place, s: s)
        }

        try await s.step("Press ⌘F and type workspace") {
            try s.user.press("f", .command, in: window)
            s.user.type("workspace", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try query(in: window, s: s).stringValue, "workspace", "Filter")
            try s.check((try? row(2, in: window, s: s)) == nil, "#2 hidden", got: "shown")
            // What is not seen is not selected.
            try requireSeveral([3, 1], place, s: s)
            try ScenarioCheckFailure.requireEqual(counts(in: window, s: s), ["2 of 3"], "N of M")
        }

        try await s.step("Click the #3 row") {
            try s.user.press(try row(3, in: window, s: s))
        } expect: {
            try requireOne(3, place, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⌘A under the filter") {
            try s.user.press("a", .command, in: window)
        } expect: {
            try requireSeveral([3, 1], place, s: s)
        }

        try await s.step("Press Esc: one task") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try requireOne(1, place, s: s)
            try ScenarioCheckFailure.requireEqual(try query(in: window, s: s).stringValue, "workspace", "Filter")
        }

        try await s.step("Press Esc: the filter clears") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try query(in: window, s: s).stringValue, "", "Filter")
            try s.check(counts(in: window, s: s).isEmpty, "no N of M", got: counts(in: window, s: s).joined())
            _ = try row(2, in: window, s: s)
            try requireOne(1, place, s: s)
        }
    }

    /// A right click inside the selection acts on all of it, outside on that row alone.
    private static func severalInMenu(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await selectTwo(3, 2, place, s: s)

        try await s.step("Right-click the #2 row, inside the selection") {
            try s.user.rightClick(try row(2, in: window, s: s))
        } expect: {
            try requireSeveral([3, 2], place, s: s)
            for title in ["Copy 2 tasks", "Move to", "Label", "Delete 2 tasks"] {
                _ = try s.ui.menuItem(title, in: window)
            }
            try s.check(!hasMenuItem("Open", in: window, s: s), "no Open for several", got: "there")
            let move = try s.ui.menuItem("Move to", in: window)
            try s.check(s.ui.labels("2 of 2", in: window).isEmpty, "no note on Move to", got: "2 of 2")
            try s.check(move.isAccessibilityEnabled(), "Move to on", got: "off")
        }
        await s.shot("several-menu", of: window)

        try await s.step("Click Copy 2 tasks") {
            place.pasteboard.clearContents()
            try leavingUsersPasteboard { try s.user.press(try s.ui.menuItem("Copy 2 tasks", in: window)) }
        } expect: {
            try requireCopied(lines(of: [3, 2]), place)
            try requireOne(2, place, s: s)
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }

        try await s.step("Right-click the #1 row, outside the selection") {
            try s.user.rightClick(try row(1, in: window, s: s))
        } expect: {
            try requireOne(1, place, s: s)
            for title in ["Open", "Copy", "Delete"] {
                _ = try s.ui.menuItem(title, in: window)
            }
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }
    }

    /// Move to Done moves all and the row below takes the selection; a folded group's rows leave it.
    private static func moveAndFold(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await selectTwo(3, 2, place, s: s)

        try await s.step("Right-click the #3 row") {
            try s.user.rightClick(try row(3, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Delete 2 tasks", in: window)
        }

        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            _ = try s.ui.label("by an agent", in: window, inside: try s.ui.menuItem("In progress", in: window))
            _ = try s.ui.label("✓", in: window, inside: try s.ui.menuItem("Todo", in: window))
            _ = try s.ui.menuItem("Done", in: window)
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.menuItem("Done", in: window))
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menus closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(place.backlog.task(3)?.status, .done, "the status of #3")
            try ScenarioCheckFailure.requireEqual(place.backlog.task(2)?.status, .done, "the status of #2")
            try ScenarioCheckFailure.requireEqual(place.backlog.task(1)?.status, .todo, "the status of #1")
            // Done is folded: both rows leave, the one below takes the selection.
            try requireOne(1, place, s: s)
        }

        try await s.step("Click the Done heading") {
            try s.user.press(try heading("Done", in: window, s: s))
        } expect: {
            _ = try row(3, in: window, s: s)
            _ = try row(2, in: window, s: s)
            try requireOne(1, place, s: s)
        }

        try await s.step("Press ⌘A") {
            try s.user.press("a", .command, in: window)
        } expect: {
            // Done lists the last one done first.
            try requireSeveral([1, 2, 3], place, s: s)
        }

        try await s.step("Click the Done heading again") {
            try s.user.press(try heading("Done", in: window, s: s))
        } expect: {
            try s.check((try? row(3, in: window, s: s)) == nil, "#3 folded", got: "shown")
            // The folded rows leave the selection: ⌘C would not copy what is not seen.
            try requireOne(1, place, s: s)
        }

        try await s.step("The agent puts #3 and #2 back in Todo with backlog_update", within: .seconds(30)) {
            try callAgent(BacklogMCPTools.backlogUpdate, #"{"number":3,"status":"todo"}"#, place, s: s)
            try callAgent(BacklogMCPTools.backlogUpdate, #"{"number":2,"status":"todo"}"#, place, s: s)
        } expect: {
            try ScenarioCheckFailure.requireEqual(place.backlog.task(3)?.status, .todo, "the status of #3")
            try ScenarioCheckFailure.requireEqual(place.backlog.task(2)?.status, .todo, "the status of #2")
            _ = try row(3, in: window, s: s)
            _ = try row(2, in: window, s: s)
        }
    }

    /// ⌘⌫ deletes all the selected without a question, one notice; its Undo brings them back in their places.
    private static func deleteSeveral(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await selectTwo(3, 2, place, s: s)

        try await s.step("Press ⌘⌫") {
            try s.user.press("\u{7f}", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(place.backlog.tasks.map(\.number), [1], "the tasks")
            _ = try s.ui.button("Undo", in: window, inside: try s.notice("Tasks deleted: 2", in: window))
            try requireOne(1, place, s: s)
        }

        try await s.step("Click Undo on the notice") {
            let notice = try s.notice("Tasks deleted: 2", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try ScenarioCheckFailure.requireEqual(place.backlog.tasks.map(\.number), [3, 2, 1], "the tasks")
            _ = try row(3, in: window, s: s)
            _ = try row(2, in: window, s: s)
            try requireOne(1, place, s: s)
        }
    }

    // MARK: - The card's text

    /// The title takes the keys and ⌘A selects it whole, a drag selects the text of the description's page, Esc gives
    /// the list the keys back and takes the selection off.
    ///
    /// ⌘C is not pressed here: it would go to the user's pasteboard.
    static func selectCardText(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await dismissNotices(window: window, s: s)

        try await s.step("Focus the title of #1") {
            try s.user.focus(try cardText(bugTitle, in: window, s: s))
        } expect: {
            let title = try cardText(bugTitle, in: window, s: s)
            try s.check(window.firstResponder === title, "the title with the keys", got: s.ui.focus(in: window))
            try requireOne(1, place, s: s)
        }

        try await s.step("Press ⌘A in the title") {
            try s.user.press("a", .command, in: window)
        } expect: {
            let title = try cardText(bugTitle, in: window, s: s)
            let whole = NSRange(location: 0, length: (bugTitle as NSString).length)
            try ScenarioCheckFailure.requireEqual(title.selectedRange(), whole, "the title's selection")
            // The list's selection stays: ⌘A went to the text.
            try requireOne(1, place, s: s)
        }

        try await s.step("Press Esc in the title") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let title = try cardText(bugTitle, in: window, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
            try ScenarioCheckFailure.requireEqual(title.selectedRange().length, 0, "the title's selection")
        }

        var shown: MarkdownPreviewView?
        try await s.step("Look at the description of #1", within: .seconds(30)) {
        } expect: {
            let page = try description(in: window, s: s)
            try s.check(page.isLoaded, "the description's page loaded", got: "not yet")
            // The card shows whole once its description is drawn, never its header over an empty description.
            try s.check(page.isDrawn, "the description's page drawn with its fonts", got: "not yet")
            let title = try cardText(bugTitle, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(title.alphaValue, 1, "the card's title shown")
            try ScenarioCheckFailure.requireEqual(page.alphaValue, 1, "the description shown")
            shown = page
        }
        let page = try s.found(shown, "the description's page")

        // A click would give the page the keys first; the drag below goes straight to the page.
        try await s.step("Focus the description") {
            try s.user.focus(page.focusView)
        } expect: {
            try s.check(window.firstResponder === page.focusView, "the page with the keys", got: s.ui.focus(in: window))
            // The answer also comes after the list's taking the selection off, which would drop one made now.
            try ScenarioCheckFailure.requireEqual(await page.selectedText(), "", "the description's selection")
        }

        try await s.step("Drag across the start of the description") {
            // The first line of the page, whose text stands flush with its edges.
            let start = page.convert(NSPoint(x: 1, y: 10), to: nil)
            try s.user.drag(at: start, by: NSSize(width: page.bounds.width / 2, height: 0), in: window)
        } expect: {
            let selected = await page.selectedText() ?? ""
            try s.check(
                selected.count > 3 && bugBody.hasPrefix(selected),
                "the start of “\(bugBody)” selected",
                got: "“\(selected)”"
            )
        }
        await s.shot("description-selected", of: window)

        try await s.step("Press Esc in the description") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
            let selected = await page.selectedText() ?? "no page"
            try ScenarioCheckFailure.requireEqual(selected, "", "the description's selection")
        }

        try await selectTwo(3, 2, place, s: s)
        let shownLines = lines(of: [3, 2])

        try await s.step("Focus the lines of the card") {
            try s.user.focus(try cardText(shownLines, in: window, s: s))
        } expect: {
            let text = try cardText(shownLines, in: window, s: s)
            try s.check(window.firstResponder === text, "the lines with the keys", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⌘A in the lines") {
            try s.user.press("a", .command, in: window)
        } expect: {
            let text = try cardText(shownLines, in: window, s: s)
            let whole = NSRange(location: 0, length: (shownLines as NSString).length)
            try ScenarioCheckFailure.requireEqual(text.selectedRange(), whole, "the selection of the lines")
            try requireSeveral([3, 2], place, s: s)
        }

        try await s.step("Press Esc in the lines") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
            try requireSeveral([3, 2], place, s: s)
        }
    }

    // MARK: - The agent takes tasks

    /// The agent in main takes #1 and #2 with `create_workspaces`, which asks nothing; the window stays in Backlog.
    static func takeByAgent(_ place: Place, s: ScenarioContext) async throws {
        let (project, window) = (place.project, place.window)
        try await s.step("Click the #1 row") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try requireOne(1, place, s: s)
            try s.check((try? s.ui.button("Go to workspace", in: window)) == nil, "nothing to go to", got: "a button")
        }

        try await s.step("The agent takes #1 and #2 with create_workspaces", within: .seconds(60)) {
            let arguments =
                #"{"tasks":[{"task":"Fix #1","name":"git-log-keeps","type":"fix","backlog_task":1},"#
                + #"{"task":"Do #2","name":"export-orders-csv","type":"feature","backlog_task":2}]}"#
            try callAgent(DrakkarMCPTools.createWorkspaces, arguments, place, s: s)
        } expect: {
            try requireAnswer("git-log-keeps", place, s: s)
            for (number, branch) in [(1, bugBranch), (2, featureBranch)] {
                let workspace = try s.found(
                    project.workspaces.first { $0.branch == branch },
                    "a workspace on \(branch)",
                    got: "workspaces: \(project.workspaces.map { $0.branch ?? $0.folderName })"
                )
                try s.check(!project.isPreparing(workspace), "\(branch) made", got: "still being made")
                let tab = try s.found(project.tab(for: workspace), "a tab of \(branch)")
                try s.check(tab.primaryKind == .defaultAgent, "an agent tab in it", got: "a \(tab.primaryKind) tab")
                try requireTaken(number, by: workspace, in: project, backlog: place.backlog, s: s)
                let label = try s.found(try row(number, in: window, s: s).accessibilityLabel(), "the label of the row")
                try s.check(label.contains(workspace.name), "the row naming \(workspace.name)", got: label)
            }
            try s.check(s.ui.dialog("Set up workspaces", in: window) == nil, "no question for an agent", got: "asked")
            // The window stays in Backlog; the agents' tabs open in the background.
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            try requireOne(1, place, s: s)
            _ = try s.ui.button("Go to workspace", in: window)
        }
        await s.shot("started", of: window)
    }

    /// What Move to and Delete do with the tasks their workspaces hold: #3 is free, #2 and #1 are not.
    static func selectHeld(_ place: Place, s: ScenarioContext) async throws {
        let window = place.window
        try await selectTwo(3, 2, place, s: s)

        try await s.step("Look at the card with #2 held") {
        } expect: {
            try requireSeveral([3, 2], place, s: s)
            _ = try s.ui.label("#2 is held by its workspace: Move to and Delete skip it.", in: window)
            _ = try s.ui.label(severalHints, in: window)
        }

        try await s.step("Right-click the #3 row") {
            try s.user.rightClick(try row(3, in: window, s: s))
        } expect: {
            _ = try s.ui.label("1 of 2", in: window, inside: try s.ui.menuItem("Move to", in: window))
            _ = try s.ui.menuItem("Delete 1 of 2 tasks", in: window)
            _ = try s.ui.menuItem("Copy 2 tasks", in: window)
        }
        await s.shot("held-menu", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }

        try await s.step("Press ⌘⌫") {
            try s.user.press("\u{7f}", .command, in: window)
        } expect: {
            try s.check(place.backlog.task(3) == nil, "#3 deleted", got: "still there")
            try s.check(place.backlog.task(2) != nil, "#2 skipped", got: "deleted")
            _ = try s.notice("Task deleted", in: window)
            // The held one stays selected.
            try ScenarioCheckFailure.requireEqual(selectedRows(in: window, s: s), [2], "the rows selected")
        }

        try await s.step("Click Undo on the notice") {
            let notice = try s.notice("Task deleted", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(place.backlog.task(3) != nil, "#3 back", got: "gone")
            _ = try row(3, in: window, s: s)
        }

        try await s.step("⌘-click the #1 row") {
            try click(1, holding: .command, place, s: s)
        } expect: {
            try requireSeveral([2, 1], place, s: s)
            _ = try s.ui.label("#2, #1 are held by their workspaces: Move to and Delete skip them.", in: window)
            _ = try s.ui.label(heldHints, in: window)
        }

        try await s.step("Right-click the #1 row") {
            try s.user.rightClick(try row(1, in: window, s: s))
        } expect: {
            let note = "delete their workspaces"
            let move = try s.ui.menuItem("Move to", in: window)
            try s.check(!move.isAccessibilityEnabled(), "Move to off", got: "on")
            _ = try s.ui.label(note, in: window, inside: move)
            let delete = try s.ui.menuItem("Delete 2 tasks", in: window)
            try s.check(!delete.isAccessibilityEnabled(), "Delete off", got: "on")
            _ = try s.ui.label(note, in: window, inside: delete)
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }

        try await s.step("Click the #2 row") {
            try s.user.press(try row(2, in: window, s: s))
        } expect: {
            try requireOne(2, place, s: s)
        }

        try await s.step("Right-click the #2 row") {
            try s.user.rightClick(try row(2, in: window, s: s))
        } expect: {
            let note = "delete its workspace"
            _ = try s.ui.menuItem("Go to workspace", in: window)
            let move = try s.ui.menuItem("Move to", in: window)
            try s.check(!move.isAccessibilityEnabled(), "Move to off", got: "on")
            _ = try s.ui.label(note, in: window, inside: move)
            let delete = try s.ui.menuItem("Delete", in: window)
            try s.check(!delete.isAccessibilityEnabled(), "Delete off", got: "on")
            _ = try s.ui.label(note, in: window, inside: delete)
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }
    }

    // MARK: - Doing

    /// Sends the agent in main a call of `tool`, while its terminal is off screen.
    private static func callAgent(_ tool: String, _ arguments: String, _ place: Place, s: ScenarioContext) throws {
        try s.ui.terminal(of: place.pane).sendText("mcp \(tool) \(arguments)", submit: true)
    }

    /// Fails unless the agent's terminal shows `answer`.
    private static func requireAnswer(_ answer: String, _ place: Place, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: place.pane).replacingOccurrences(of: "\n", with: "")
        try s.check(screen.contains(answer), "the answer “\(answer)”", got: s.tail(screen))
    }

    /// Clicks the row of task `number` with `modifiers` held.
    private static func click(
        _ number: Int,
        holding modifiers: NSEvent.ModifierFlags,
        _ place: Place,
        s: ScenarioContext
    ) throws {
        let spot = try UIProbe.emptySpot(of: try row(number, in: place.window, s: s))
        try s.user.click(at: spot, modifiers: modifiers, in: place.window)
    }

    /// Clicks the row of `first` and ⌘-clicks the row of `second`.
    private static func selectTwo(_ first: Int, _ second: Int, _ place: Place, s: ScenarioContext) async throws {
        try await s.step("Click the #\(first) row") {
            try s.user.press(try row(first, in: place.window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(selectedRows(in: place.window, s: s), [first], "the rows selected")
        }
        try await s.step("⌘-click the #\(second) row") {
            try click(second, holding: .command, place, s: s)
        } expect: {
            try requireSeveral([first, second], place, s: s)
        }
    }

    /// Presses ⌘C on an empty pasteboard of the scenario's.
    private static func pressCopy(_ place: Place, s: ScenarioContext) throws {
        place.pasteboard.clearContents()
        try leavingUsersPasteboard { try s.user.press("c", .command, in: place.window) }
    }

    /// Runs `copy`, which copies at once, and fails if the user's pasteboard changed meanwhile.
    private static func leavingUsersPasteboard(_ copy: () throws -> Void) throws {
        let before = NSPasteboard.general.changeCount
        try copy()
        try ScenarioCheckFailure.requireEqual(NSPasteboard.general.changeCount, before, "the user's pasteboard")
    }

    /// Esc closes the submenu, then the menu.
    private static func closeMenus(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try ScenarioCheckFailure.requireEqual(menus, 1, "the menus open")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!hasMenuOpen(in: window, s: s), "the menu closed", got: "still open")
        }
    }

    /// Closes the notices on screen: they would stand over what the mouse goes for next.
    private static func dismissNotices(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click × on the notices") {
            for notice in s.ui.views(in: window).compactMap({ $0 as? NoticeView }) where !notice.isLeaving {
                try s.user.press(try s.noticeCloseButton(of: notice))
            }
        } expect: {
            let notices = s.ui.views(in: window).count { $0 is NoticeView }
            try ScenarioCheckFailure.requireEqual(notices, 0, "the notices on screen")
        }
    }

    // MARK: - Looking

    /// `#N title` per task, as the card and ⌘C give them.
    private static func lines(of numbers: [Int]) -> String {
        numbers.map { "#\($0) \(title(of: $0))" }.joined(separator: "\n")
    }

    private static func title(of number: Int) -> String {
        [1: bugTitle, 2: featureTitle, 3: ideaTitle][number] ?? ""
    }

    /// The numbers of the rows selected, from the top of the list.
    private static func selectedRows(in window: NSWindow, s: ScenarioContext) -> [Int] {
        s.ui.views(in: window)
            .filter { $0.accessibilityRole() == .row && $0.isAccessibilitySelected() }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            .compactMap { $0.accessibilityLabel()?.prefix { $0 != "," }.dropFirst() }
            .compactMap { Int($0) }
    }

    /// Fails unless the row of `number` alone is selected and the card shows it.
    private static func requireOne(_ number: Int, _ place: Place, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(selectedRows(in: place.window, s: s), [number], "the rows selected")
        try requireSelected(number, title: title(of: number), in: place.window, s: s)
    }

    /// Fails unless the rows of `numbers` are selected and the card says how many and lists them as ⌘C copies them.
    private static func requireSeveral(_ numbers: [Int], _ place: Place, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(selectedRows(in: place.window, s: s), numbers, "the rows selected")
        try ScenarioCheckFailure.requireEqual(
            cardTexts(in: place.window, s: s),
            ["\(numbers.count) tasks selected", lines(of: numbers)],
            "the text of the card"
        )
    }

    /// Fails unless the scenario's pasteboard holds `text`.
    private static func requireCopied(_ text: String, _ place: Place) throws {
        try ScenarioCheckFailure.requireEqual(place.pasteboard.string(forType: .string), text, "the copied text")
    }

    /// The card, or the task over the whole area.
    private static func card(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(s.ui.views(in: window).first { $0.accessibilityLabel() == "Task" }, "the card of the selected task")
    }

    /// The selectable texts on screen in the card, from its top; the title is not a text field.
    private static func cardTexts(in window: NSWindow, s: ScenarioContext) throws -> [String] {
        selectable(in: try card(in: window, s: s)).map(\.string)
    }

    /// The selectable text of the card that reads `text`.
    private static func cardText(_ text: String, in window: NSWindow, s: ScenarioContext) throws -> SelectableText {
        let texts = selectable(in: try card(in: window, s: s))
        return try s.found(
            texts.first { $0.string == text },
            "“\(text)” in the card",
            got: texts.map(\.string).joined(separator: " | ")
        )
    }

    private static func selectable(in card: NSView) -> [SelectableText] {
        UIProbe.subtree(card).compactMap { $0 as? SelectableText }.filter(UIProbe.isOnScreen)
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// The description's page of the card.
    private static func description(in window: NSWindow, s: ScenarioContext) throws -> MarkdownPreviewView {
        try s.found(
            UIProbe.subtree(try card(in: window, s: s)).lazy.compactMap { $0 as? MarkdownPreviewView }
                .first(where: UIProbe.isOnScreen),
            "the description's page"
        )
    }

    private static func hasMenuOpen(in window: NSWindow, s: ScenarioContext) -> Bool {
        s.ui.views(in: window).contains { $0 is PopupMenu }
    }

    private static func hasMenuItem(_ title: String, in window: NSWindow, s: ScenarioContext) -> Bool {
        (try? s.ui.menuItem(title, in: window)) != nil
    }
}
#endif
