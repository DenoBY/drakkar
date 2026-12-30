#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The tabs of a project window: open, rename, close, Reopen Closed Tab, Close other tabs with a
/// program running, and more tabs than the strip holds (tabs keep their width, the strip scrolls, ▾
/// after a line lists every tab, "+" after it).
///
/// A shell's tab is `shell`, the command's title while one runs (`sleep 300`); two that read the same are numbered,
/// `shell 2`, and a tab the user named is not.
///
/// A reopened tab comes back to its place, between the tabs it was between. Move pane to tab… puts the only
/// pane of a tab right of another tab's shell, and its own tab closes.
enum TabsScenario {
    static let renamed = "notes"
    /// More tabs than this and the strip of a scenario's window would have to be far wider than a screen.
    static let tabLimit = 40

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarTerminal/",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Dialogs/ProjectDialogs.swift",
            "Sources/DrakkarUI/Dialogs/RunningPrograms.swift",
            "Sources/DrakkarUI/Tabs/PaneMoving.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+PaneMove.swift",
        ).adding(Scenarios.tabs),
        summary:
            "Three shell tabs read sleep 300, shell, shell 2; the middle one closed comes back to its place with ⇧⌘T; a "
            + "long name ends in … at 240 points; "
            + "Close other tabs asks about sleep 300; a full strip scrolls and ▾ lists every tab; ⇧⌃⌘T lists the "
            + "tabs to move a pane to under ↵ right half · ⇧↵ bottom half · Esc close, and 1 moves it into the first"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.step("Look at the tabs of the new project") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 0, "the open tabs")
        }

        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            try requireShellInFront(count: 1, project: project, window: window, s: s)
        }
        let first = try s.found(project.activeTab, "the first tab")

        var sleeper: Int32?
        // A title the shell sets right as its prompt shows is the prompt's: a command typed at once would not name
        // the tab.
        let prompted = Date()
        try await s.step("Wait a moment at the prompt") {
        } expect: {
            let waited = Date().timeIntervalSince(prompted)
            try s.check(waited > 0.5, "half a second at the prompt", got: "\(waited) s")
        }
        try await s.step("Type sleep 300 in the first tab") {
            s.user.type("sleep 300\n", in: window)
        } expect: {
            guard case .program(let pid?) = s.app.pool.foregrounds.ofFocusedPane(in: project) else {
                throw ScenarioCheckFailure(expected: "a program in front of the shell", actual: "the prompt")
            }
            let command = s.disk.commandLine(of: pid)
            try s.check(command.hasSuffix("sleep 300"), "sleep 300 running", got: "pid \(pid): \(command)")
            sleeper = pid
        }
        let sleep = try s.found(sleeper, "the pid of sleep")
        try await s.step("Look at the first tab") {
        } expect: {
            let strip = try s.ui.tabStrip(in: window)
            try ScenarioCheckFailure.requireEqual(strip.tabs.map(s.ui.title), ["sleep 300"], "the tabs")
        }

        for count in 2...3 {
            try await s.step("Choose File › New Shell Tab (tab \(count))", within: .seconds(30)) {
                try s.user.choose("File", "New Shell Tab", in: window)
            } expect: {
                try requireShellInFront(count: count, project: project, window: window, s: s)
            }
        }
        let third = try s.found(project.activeTab, "the third tab")
        let middle = try s.found(project.openTabs.dropFirst().first, "the middle tab")
        try await s.step("Look at the strip") {
        } expect: {
            let strip = try s.ui.tabStrip(in: window)
            try ScenarioCheckFailure.requireEqual(
                strip.tabs.map(s.ui.title),
                ["sleep 300", "shell", "shell 2"],
                "the tabs"
            )
            try s.check(!strip.overflows, "every tab in sight, no ▾", got: "▾ shows")
        }

        try await s.step("Right-click the middle tab") {
            try s.user.rightClick(try s.ui.tabStrip(in: window).tabs[1])
        } expect: {
            _ = try s.ui.menuItem("Rename tab…", in: window)
        }
        try await s.step("Click Rename tab…") {
            try s.user.press(try s.ui.menuItem("Rename tab…", in: window))
        } expect: {
            try s.check(
                window.firstResponder is NSTextView,
                "the name field focused",
                got: "\(window.firstResponder as Any)"
            )
        }
        try await s.step("Type \(renamed) and press Return") {
            s.user.type("\(renamed)\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.tabState.title(of: middle), renamed, "the middle tab's title")
            let strip = try s.ui.tabStrip(in: window)
            try ScenarioCheckFailure.requireEqual(
                strip.tabs.map(s.ui.title),
                ["sleep 300", renamed, "shell"],
                "the tabs"
            )
        }

        try await s.step("Right-click \(renamed)") {
            try s.user.rightClick(try tab(renamed, in: window, s: s))
        } expect: {
            let close = try s.ui.menuItem("Close tab", in: window)
            try s.check(close.isAccessibilityEnabled(), "Close tab enabled", got: "disabled")
        }
        try await s.step("Click Close tab") {
            try s.user.press(try s.ui.menuItem("Close tab", in: window))
        } expect: {
            try s.check(project.dialog == nil, "closed without a question", got: "\(project.dialog as Any)")
            try s.check(
                project.openTabs.map(\.id) == [first.id, third.id],
                "the first and the third tab left",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            let strip = try s.ui.tabStrip(in: window)
            try ScenarioCheckFailure.requireEqual(strip.tabs.map(s.ui.title), ["sleep 300", "shell"], "the tabs")
        }

        var reopened: TabModel?
        try await s.step("Press ⇧⌘T (Reopen Closed Tab)", within: .seconds(30)) {
            try s.user.press("T", .command, in: window)
        } expect: {
            let tab = try s.found(
                project.openTabs.first { project.tabState.title(of: $0) == renamed },
                "a tab named \(renamed)",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, 3, "the open tabs")
            try s.check(tab.primaryKind == .shell, "a shell tab", got: "a \(tab.primaryKind) tab")
            try s.check(project.activeTabID == tab.id, "\(renamed) in front", got: "another tab")
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "its shell at the prompt",
                got: "the shell still starting"
            )
            try s.check(
                project.openTabs.map(\.id) == [first.id, tab.id, third.id],
                "\(renamed) back between the first and the third tab",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            let titles = try s.ui.tabStrip(in: window).tabs.map(s.ui.title)
            try ScenarioCheckFailure.requireEqual(titles, ["sleep 300", renamed, "shell"], "the tabs")
            reopened = tab
        }
        let notes = try s.found(reopened, "the reopened tab")

        try await s.step("Right-click \(renamed)") {
            try s.user.rightClick(try tab(renamed, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Close other tabs", in: window)
        }
        let question = "Close 1 tab with a running program?"
        try await s.step("Click Close other tabs") {
            try s.user.press(try s.ui.menuItem("Close other tabs", in: window))
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
            // One question, with the list; the idle tab may close before the answer or with it.
            let open = Set(project.openTabs.map(\.id))
            try s.check(
                open.isSuperset(of: [first.id, notes.id]) && open.isSubset(of: [first.id, notes.id, third.id]),
                "\(renamed) and the tab running sleep still open, waiting for the answer",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            try s.check(s.disk.isRunning(sleep), "sleep still running", got: "it ended")
        }
        await s.shot("close-others", of: window)

        try await s.step("Click Close") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question answered", got: "still open")
            try s.check(
                project.openTabs.map(\.id) == [notes.id],
                "only \(renamed) left",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            try s.check(!s.disk.isRunning(sleep), "sleep ended", got: "pid \(sleep) still running")
            try ScenarioCheckFailure.requireEqual(try s.ui.tabStrip(in: window).tabs.count, 1, "the tabs in the strip")
        }

        // Each tab's width as it opened, by its title: the tabs of a full strip keep them.
        var widths: [String: CGFloat] = [:]
        var full = false
        var count = 1
        while !full {
            count += 1
            guard count <= tabLimit else {
                throw ScenarioCheckFailure(expected: "the strip full by \(tabLimit) tabs", actual: "room left")
            }
            try await s.step("Choose File › New Shell Tab (tab \(count))", within: .seconds(30)) {
                try s.user.choose("File", "New Shell Tab", in: window)
            } expect: {
                try ScenarioCheckFailure.requireEqual(project.openTabs.count, count, "the open tabs")
                let strip = try s.ui.tabStrip(in: window)
                try ScenarioCheckFailure.requireEqual(strip.tabs.count, count, "the tabs in the strip")
                let title = try s.found(project.activeTab.map(project.tabState.title), "the new tab")
                try ScenarioCheckFailure.requireEqual(title, count == 2 ? "shell" : "shell \(count - 1)", "its title")
                let new = try s.found(strip.tabs.last, "the new tab in the strip")
                try s.check(new.frame.width > 0, "the new tab laid out", got: "no width")
                widths[title] = new.frame.width
                full = strip.overflows
            }
        }

        try await s.step("Look at the full strip") {
        } expect: {
            let strip = try s.ui.tabStrip(in: window)
            for tab in strip.tabs {
                let title = s.ui.title(of: tab)
                guard let width = widths[title] else { continue }
                try ScenarioCheckFailure.requireEqual(tab.frame.width, width, "the width of \(title)")
            }
            let last = try s.found(strip.tabs.last, "the last tab")
            try s.check(project.activeTab === project.openTabs.last, "the newest tab in front", got: "another one")
            try s.check(
                strip.shows(last),
                "the tab in front scrolled into sight",
                got: "\(strip.visible) of \(last.frame)"
            )
            try s.check(strip.offset > 0, "the strip scrolled to its end", got: "at its start")
            let line = strip.scroller.frame.maxX
            try s.check(strip.overflow.frame.minX > line, "▾ after the strip's line", got: "\(strip.overflow.frame)")
            try s.check(strip.newTab.frame.minX >= strip.overflow.frame.maxX, "+ after ▾", got: "\(strip.newTab.frame)")
        }
        await s.shot("strip-full", of: window)

        var before: CGFloat = 0
        try await s.step("Scroll the strip back with the wheel") {
            let strip = try s.ui.tabStrip(in: window)
            before = strip.offset
            try s.user.scrollWheel(over: strip.scroller, lines: 3)
        } expect: {
            let strip = try s.ui.tabStrip(in: window)
            try s.check(
                strip.offset < before,
                "the strip moved towards its start",
                got: "offset \(strip.offset) of \(before)"
            )
            for tab in strip.tabs {
                let title = s.ui.title(of: tab)
                guard let width = widths[title] else { continue }
                try ScenarioCheckFailure.requireEqual(tab.frame.width, width, "the width of \(title)")
            }
        }

        try await s.step("Click ▾") {
            try s.user.press(try s.ui.tabStrip(in: window).overflow)
        } expect: {
            let items = s.ui.menuItems(in: window)
            try ScenarioCheckFailure.requireEqual(items.count, project.openTabs.count, "the tabs ▾ lists")
            try ScenarioCheckFailure.requireEqual(items.first?.accessibilityLabel(), renamed, "the first row of ▾")
            let selected = items.indices.filter { items[$0].isAccessibilitySelected() }
            try ScenarioCheckFailure.requireEqual(selected, [items.count - 1], "the row of the tab in front")
            let digits = items.flatMap(UIProbe.subtree).compactMap { ($0 as? NSTextField)?.stringValue }
                .filter { $0.count == 1 && $0.first?.isWholeNumber == true }
            try ScenarioCheckFailure.requireEqual(digits, [], "the digits on the rows of ▾")
            // The rows get their frames at once but come into sight only on the menu's next layout pass:
            // until then no row is on screen, and the next step would find nothing to choose.
            _ = try s.ui.menuItem(renamed, in: window)
        }
        await s.shot("tabs-menu", of: window)

        try await s.step("Press 1 in ▾") {
            s.user.pressInFocus("1", [], in: window)
        } expect: {
            // A row a key picks runs at once: the menu would be closed by the first look.
            _ = try s.ui.menuItem(renamed, in: window)
            let inFront = project.openTabs.last?.id == project.activeTabID
            try s.check(inFront, "the last tab still in front", got: "another tab")
        }

        try await s.step("Choose \(renamed) in ▾") {
            try s.user.press(try s.ui.menuItem(renamed, in: window))
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "▾ closed", got: "still open")
            try s.check(project.activeTabID == notes.id, "\(renamed) in front", got: "another tab")
            let strip = try s.ui.tabStrip(in: window)
            let shown = try tab(renamed, in: window, s: s)
            try s.check(strip.shows(shown), "\(renamed) scrolled into sight", got: "\(strip.visible) of \(shown.frame)")
        }

        try await movePane(of: notes, project: project, window: window, s: s)
        try await renameLong(project: project, window: window, s: s)
    }

    /// A long name ends in "…" at the most a name takes, the whole of it in the tab's tooltip.
    private static func renameLong(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        let long = "П12. The form after sign-up fails with 500 when the field other is filled in without its tick"
        try await s.step("Right-click the first tab") {
            try s.user.rightClick(try s.ui.tabStrip(in: window).tabs[0])
        } expect: {
            _ = try s.ui.menuItem("Rename tab…", in: window)
        }
        try await s.step("Click Rename tab…") {
            try s.user.press(try s.ui.menuItem("Rename tab…", in: window))
        } expect: {
            try s.check(
                window.firstResponder is NSTextView,
                "the name field focused",
                got: "\(window.firstResponder as Any)"
            )
        }
        try await s.step("Type a long name and press Return") {
            s.user.type("\(long)\n", in: window)
        } expect: {
            let shown = try tab(long, in: window, s: s)
            let name = try s.found(
                UIProbe.subtree(shown).compactMap { $0 as? NSTextField }.first { $0.stringValue == long },
                "the tab's name"
            )
            try s.check(name.frame.width <= 240.5, "the name at most 240 points wide", got: "\(name.frame.width)")
            try s.check(shown.frame.width < 400, "the tab under 400 points wide", got: "\(shown.frame.width)")
            try ScenarioCheckFailure.requireEqual(shown.toolTip, long, "the tab's tooltip")
        }
        await s.shot("long-name", of: window)
    }

    /// ⇧⌃⌘T lists the other tabs under its key hint line; 1 moves the only pane of `source` right of the
    /// first one's shell, and `source` closes.
    private static func movePane(
        of source: TabModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let pane = try s.found(source.orderedPanes.first, "the pane of \(renamed)")
        let target = try s.found(project.tabState.moveTargets(for: pane).first, "a tab to move the pane to")
        let tabs = project.openTabs.count
        try await s.step("Press ⇧⌃⌘T (Move Pane to Tab…)") {
            try s.user.press("T", [.command, .control], in: window)
        } expect: {
            _ = try s.ui.menuItem("New tab", in: window)
            _ = try s.ui.label("↵ right half · ⇧↵ bottom half · Esc close", in: window)
        }
        await s.shot("move-to", of: window)

        try await s.step("Press 1 in Move to") {
            s.user.pressInFocus("1", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "Move to closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(
                target.orderedPanes.map(\.id).last,
                pane.id,
                "the last pane of the first tab"
            )
            try ScenarioCheckFailure.requireEqual(target.orderedPanes.count, 2, "the panes of the first tab")
            try s.check(
                !project.openTabs.contains { $0 === source },
                "\(renamed) closed with its only pane gone",
                got: "still open"
            )
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs - 1, "the open tabs")
            try s.check(project.activeTabID == target.id, "the first tab in front", got: "another tab")
            // The strip draws its tabs anew a moment after the store: a click before that lands on the closed tab.
            let strip = try s.ui.tabStrip(in: window)
            try ScenarioCheckFailure.requireEqual(strip.tabs.count, tabs - 1, "the tabs in the strip")
            try ScenarioCheckFailure.requireEqual(
                strip.tabs.first.map(s.ui.title),
                project.tabState.title(of: target),
                "the strip's first tab"
            )
        }
    }

    /// Waits for `count` open tabs with a new shell in front, at its prompt.
    private static func requireShellInFront(
        count: Int,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) throws {
        try ScenarioCheckFailure.requireEqual(project.openTabs.count, count, "the open tabs")
        let tab = try s.found(project.activeTab, "a tab in front")
        try s.check(project.openTabs.last === tab, "the new tab in front", got: "another tab")
        try s.check(tab.primaryKind == .shell, "a shell tab", got: "a \(tab.primaryKind) tab")
        let pane = try s.found(tab.focusedPane, "a focused pane")
        try s.requireTyping(into: pane, in: window)
        // The shell marks its prompt (OSC 133) once its startup files ran: typing before that may be lost.
        try s.check(
            s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
            "the shell at its prompt",
            got: "the shell still starting"
        )
    }

    /// The tab of the strip named `title`.
    private static func tab(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let strip = try s.ui.tabStrip(in: window)
        return try s.found(
            strip.tabs.first { s.ui.title(of: $0) == title },
            "a tab named \(title)",
            got: strip.tabs.map(s.ui.title).joined(separator: ", ")
        )
    }
}
#endif
