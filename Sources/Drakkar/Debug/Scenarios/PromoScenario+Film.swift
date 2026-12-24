#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The film itself: every action a click on Drakkar's own controls, or keys for what runs in a terminal; the pointer
/// clicks into a terminal before it types there and rests near what happens while it waits.
extension PromoScenario {
    static func film(_ site: Site, s: ScenarioContext) async throws {
        let timeline = FilmTimeline(window: site.window)
        try await overview(site, s: s, timeline: timeline)
        try await newWorkspace(site, s: s, timeline: timeline)
        try await shellBeside(site, s: s, timeline: timeline)
        try await files(site, s: s, timeline: timeline)
        try await review(site, s: s, timeline: timeline)
        try await reviewNote(site, s: s, timeline: timeline)
        try await merge(site, s: s, timeline: timeline)
        try await answerApi(site, s: s, timeline: timeline)
        try await backlog(site, s: s, timeline: timeline)
        try await automationReport(site, s: s, timeline: timeline)
        timeline.beat("end", caption: "")
        try await pause(1.2)
        try timeline.write(beside: "promo", in: s.root.shots)
    }

    private static func pause(_ seconds: Double) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private static func middle(of view: NSView) -> NSPoint { SiteShotsScenario.middle(of: view) }

    /// The shortcut of the Keymap's command `id` in the app's settings, or nil when it has none.
    private static func keys(_ id: String, s: ScenarioContext) -> String? {
        let keys = s.app.store.settings.keymap[id] ?? Keymap.commands.first { $0.id == id }?.defaultKeys
        return keys?.isEmpty == false ? keys : nil
    }

    /// The frame of `view` in the coordinates of its window.
    private static func frame(of view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    /// Types `text` into `terminal` a letter at a time, as a person types, then Return.
    private static func type(_ text: String, into terminal: TerminalView, timeline: FilmTimeline) async {
        for character in text {
            terminal.sendText(String(character))
            try? await Task.sleep(for: .milliseconds(character == " " ? 60 : 38))
        }
        try? await Task.sleep(for: .milliseconds(380))
        timeline.key("↩")
        terminal.sendText("", submit: true)
    }

    /// A spot in the terminal of `pane`, whatever window it is in, in the coordinates of `window`: `x` and `y` as
    /// parts of its width and height from its top left.
    private static func spot(
        in pane: PaneModel,
        x: CGFloat,
        y: CGFloat,
        of window: NSWindow,
        s: ScenarioContext
    ) throws -> NSPoint {
        let terminal = try s.ui.terminal(of: pane)
        let own = try s.found(terminal.window, "the terminal's window")
        let area = frame(of: terminal)
        let local = NSPoint(x: area.minX + area.width * x, y: area.maxY - area.height * y)
        return window.convertPoint(fromScreen: own.convertPoint(toScreen: local))
    }

    /// A spot in the terminal of `pane`: `x` and `y` as parts of its width and height from its top left.
    private static func spot(in pane: PaneModel, x: CGFloat, y: CGFloat, s: ScenarioContext) throws -> NSPoint {
        let area = frame(of: try s.ui.terminal(of: pane))
        return NSPoint(x: area.minX + area.width * x, y: area.maxY - area.height * y)
    }

    // MARK: - Overview

    /// pagination's tests in front; meanwhile health-endpoint ends, and validate-urls makes its edit and ends too.
    private static func overview(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let project = site.project
        let status = { (agent: Agent) in site.workspaces[agent].flatMap { project.tabState.tab(for: $0)?.status } }
        let words = { (agent: Agent) in status(agent).map { "\($0)" } ?? "no tab" }
        timeline.beat("overview", caption: "Your agents, side by side", readme: true)
        if let pane = project.activeTab?.agentPane {
            timeline.move(to: try spot(in: pane, x: 0.62, y: 0.6, s: s))
        }
        try await pause(0.9)
        try await s.step("health-endpoint's claude ends its turn") {
            try Data().write(to: site.cues.appending(path: "health-done"))
        } expect: {
            try s.check(status(.health) == .done, "health-endpoint done", got: words(.health))
        }
        try await pause(1.2)
        try await s.step("validate-urls' claude makes its edit and ends its turn") {
            try Data().write(to: site.cues.appending(path: "validate-done"))
        } expect: {
            try s.check(status(.validation) == .done, "validate-urls done", got: words(.validation))
        }
        try await pause(1.0)
    }

    // MARK: - New workspace

    private static func newWorkspace(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let project = site.project
        let before = Set(project.workspaces.map { PathKey.normalized($0.path) })
        let made = { project.workspaces.first { !before.contains(PathKey.normalized($0.path)) } }
        timeline.beat("new", caption: "Start another task", keys: keys("newWorkspace", s: s), readme: true)
        try await pause(0.4)
        var tab: TabModel?
        try await s.step("Click New workspace in the sidebar", within: .seconds(30)) {
            let button = try s.ui.button("New workspace", in: window)
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            let workspace = try s.found(made(), "a new workspace", got: s.ui.summary(of: window))
            let found = try s.found(project.tabState.tab(for: workspace), "its tab")
            let pane = try s.found(found.agentPane, "its claude")
            try s.check(project.activeTab === found, "its tab in front", got: "another tab")
            try s.check(try s.ui.screen(of: pane).contains("Claude Code v"), "claude started", got: "not yet")
            tab = found
        }
        let claudeTab = try s.found(tab, "the new workspace's tab")
        let pane = try s.found(claudeTab.agentPane, "its claude")
        let terminal = try s.ui.terminal(of: pane)
        try await s.step("The new claude has the keyboard on its own") {
        } expect: {
            try s.check(window.firstResponder === terminal, "the keyboard in its claude", got: s.ui.focus(in: window))
        }
        // Out of the way of the text typed.
        timeline.move(to: try spot(in: pane, x: 0.55, y: 0.72, of: window, s: s))
        try await pause(0.75)
        try await s.step("Type the task to its claude and press Return", within: .seconds(30)) {
            await type(newTask, into: terminal, timeline: timeline)
        } expect: {
            try s.check(claudeTab.status == .working, "the new claude at work", got: "\(claudeTab.status)")
        }
        timeline.move(to: try spot(in: pane, x: 0.7, y: 0.32, s: s))
        try await s.step("Watch it read the page and add the box", within: .seconds(20)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Update(web/index.html)"), "its first edit", got: s.tail(screen))
        }
        try await pause(0.3)
    }

    // MARK: - A shell beside the agent

    /// Split right with a shell, beside the new workspace's claude, and its tests run there.
    private static func shellBeside(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let tab = try s.found(site.project.activeTab, "the new workspace's tab")
        timeline.beat("shell", caption: "A real terminal, right beside it", keys: keys("splitr", s: s))
        try await pause(0.3)
        try await s.step("Click Split right over the tabs") {
            let button = try s.found(
                s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first { button in
                    button.toolTip?.hasPrefix("Split right") == true && !button.isHiddenOrHasHiddenAncestor
                },
                "the Split right button"
            )
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }
        try await pause(0.6)
        var made: PaneModel?
        try await s.step("Click Shell in the menu", within: .seconds(30)) {
            let item = try s.ui.menuItem("Shell", in: window)
            timeline.click(at: middle(of: item))
            try s.user.press(item)
        } expect: {
            let shell = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "a shell beside the claude")
            let screen = try s.ui.screen(of: shell)
            try s.check(screen.contains("➜"), "the shell at its prompt", got: s.tail(screen))
            made = shell
        }
        let shell = try s.found(made, "the shell")
        let terminal = try s.ui.terminal(of: shell)
        try await s.step("The shell has the keyboard on its own") {
        } expect: {
            try s.check(window.firstResponder === terminal, "the keyboard in the shell", got: s.ui.focus(in: window))
        }
        timeline.move(to: try spot(in: shell, x: 0.55, y: 0.7, of: window, s: s))
        try await pause(0.85)
        try await s.step("Type “\(testCommand)” in the shell and press Return", within: .seconds(30)) {
            await type(testCommand, into: terminal, timeline: timeline)
        } expect: {
            let screen = try s.ui.screen(of: shell)
            let passed = screen.contains("Ran 2 tests") && screen.contains("OK")
            try s.check(passed, "the tests passed", got: s.tail(screen))
        }
        try await pause(0.8)
    }

    // MARK: - Files

    /// The Files tree of the new workspace, its changed page opened in an editor tab.
    private static func files(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let project = site.project
        timeline.beat("files", caption: "Files and editor, built in", keys: keys("files", s: s))
        try await pause(0.3)
        try await s.step("Click Files in the right rail", within: .seconds(30)) {
            let rail = try s.ui.railButton("Files", in: window)
            timeline.click(at: middle(of: rail))
            try s.user.press(rail)
        } expect: {
            try s.check(project.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
            _ = try s.ui.treeRow("web/", in: window)
        }
        try await pause(0.6)
        try await s.step("Click web/ in the tree", within: .seconds(30)) {
            let row = try s.ui.treeRow("web/", in: window)
            timeline.click(at: middle(of: row))
            try s.user.press(row)
        } expect: {
            _ = try s.ui.treeRow(startingWith: "web/index.html", in: window)
        }
        try await pause(0.45)
        try await s.step("Click index.html in the tree: it opens in a tab", within: .seconds(30)) {
            let row = try s.ui.treeRow(startingWith: "web/index.html", in: window)
            timeline.click(at: middle(of: row))
            try s.user.press(row)
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try s.check(tab.isFile, "index.html's tab in front", got: project.tabState.title(of: tab))
            _ = try s.ui.editorText(in: window)
        }
        try await editPage(project: project, window: window, s: s, timeline: timeline)
    }

    /// Scrolls the page a little, adds a placeholder to its search box by hand and saves it with ⌘S.
    private static func editPage(
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext,
        timeline: FilmTimeline
    ) async throws {
        let editor = try s.ui.editorText(in: window)
        let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
        let area = frame(of: scroll)
        let over = NSPoint(x: (area.minX + area.width * 0.5).rounded(), y: (area.maxY - area.height * 0.55).rounded())
        timeline.move(to: over)
        try await pause(0.5)
        try await s.step("Scroll the page a little with two fingers", within: .seconds(10)) {
            for step in 0..<8 {
                let phase: CGScrollPhase = step == 0 ? .began : step == 7 ? .ended : .changed
                try s.user.sendScroll(at: over, by: step == 7 ? 0 : 6, phase: phase, in: window)
                try await pause(0.035)
            }
        } expect: {
            let top = scroll.contentView.bounds.minY
            try s.check(top >= 30, "the page scrolled", got: "\(top)")
        }
        try await pause(0.12)
        let box = (editor.string as NSString).range(of: #"<input type="search""#)
        let end = box.location + box.length
        try await s.step("Click at the end of <input type=\"search\"", within: .seconds(10)) {
            var actual = NSRange()
            let caret = editor.firstRect(forCharacterRange: NSRange(location: end, length: 0), actualRange: &actual)
            let point = window.convertPoint(fromScreen: NSPoint(x: caret.minX - 2, y: caret.midY))
            let spot = NSPoint(x: point.x.rounded(), y: point.y.rounded())
            timeline.click(at: spot)
            try s.user.clickText(at: spot, in: window)
        } expect: {
            try s.check(window.firstResponder === editor, "the keyboard in the editor", got: s.ui.focus(in: window))
            let caret = editor.selectedRange()
            try s.check(caret == NSRange(location: end, length: 0), "the caret after search\"", got: "\(caret)")
        }
        let caret = try showCaret(in: editor, s: s)
        try await pause(0.3)
        let document = try s.found(try s.ui.files(of: project).active, "index.html's document")
        try await s.step("Type “\(placeholder)”", within: .seconds(20)) {
            for character in placeholder {
                s.user.type(String(character), in: window)
                try place(caret, in: editor, s: s)
                try await pause(character == " " ? 0.05 : 0.035)
            }
        } expect: {
            try s.check(document.isDirty, "the page edited, not saved", got: "saved")
        }
        try await pause(0.35)
        try await s.step("Press ⌘S", within: .seconds(10)) {
            timeline.key("⌘S")
            try s.user.press("s", [.command], in: window)
        } expect: {
            try s.check(!document.isDirty, "the page saved", got: "not saved")
            let disk = try String(contentsOf: document.url, encoding: .utf8)
            try s.check(disk.contains(#"type="search"\#(placeholder)>"#), "the placeholder on disk", got: s.tail(disk))
        }
        try await pause(0.6)
        caret.removeFromSuperview()
    }

    /// Shows at the editor's insertion point the caret AppKit draws there in the key window of the app in front.
    ///
    /// The run's window is never key, its app behind the user's: AppKit draws no caret in it.
    private static func showCaret(in editor: NSTextView, s: ScenarioContext) throws -> NSTextInsertionIndicator {
        let caret = NSTextInsertionIndicator()
        caret.color = editor.insertionPointColor
        caret.automaticModeOptions = []
        caret.displayMode = .visible
        editor.addSubview(caret)
        try place(caret, in: editor, s: s)
        return caret
    }

    /// Moves `caret` to the editor's insertion point.
    private static func place(_ caret: NSTextInsertionIndicator, in editor: NSTextView, s: ScenarioContext) throws {
        let window = try s.found(editor.window, "the editor's window")
        let offset = NSRange(location: editor.selectedRange().location, length: 0)
        let onScreen = editor.firstRect(forCharacterRange: offset, actualRange: nil)
        let rect = editor.convert(window.convertFromScreen(onScreen), from: nil)
        caret.frame = NSRect(x: rect.minX, y: rect.minY, width: 0, height: rect.height)
    }

    // MARK: - Review and Merge

    private static func review(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        timeline.beat("review", caption: "Review it like a PR", readme: true)
        try await pause(0.5)
        try await s.step("Click +N of health-endpoint in the sidebar: Changes", within: .seconds(30)) {
            let row = try s.ui.workspaceRow(health.name, in: window)
            let chip = try s.found(UIProbe.subtree(row).first { $0 is DiffStatChip }, "the +N of health-endpoint")
            let point = middle(of: chip)
            timeline.click(at: point)
            try s.user.click(at: point, in: window)
        } expect: {
            try s.check(
                site.project.viewState.isChangesPanelShown,
                "the Changes panel shown",
                got: "hidden"
            )
            let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review of bookmarks")
            try s.check(review.target === health, "health-endpoint in the panel", got: "another copy")
            _ = try s.ui.changedFileRow("bookmarks/app.py", in: window)
        }
        try await pause(0.6)
        try await clickAppInChanges("the diff in a tab", showing: "/health", in: window, s: s, timeline: timeline)
        let diff = frame(of: try s.ui.diffView(in: window))
        timeline.move(to: NSPoint(x: diff.minX + diff.width * 0.78, y: diff.maxY - diff.height * 0.4))
        try await pause(1.2)
    }

    /// Clicks app.py in CHANGED FILES; its diff in the preview tab has `words`.
    private static func clickAppInChanges(
        _ outcome: String,
        showing words: String,
        in window: NSWindow,
        s: ScenarioContext,
        timeline: FilmTimeline
    ) async throws {
        try await s.step("Click app.py in CHANGED FILES: \(outcome)", within: .seconds(30)) {
            let point = try UIProbe.spot(of: try s.ui.changedFileRow("bookmarks/app.py", in: window))
            timeline.click(at: point)
            try s.user.click(at: point, in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            let shown = diff.rows.contains { $0.line?.text.contains(words) == true }
            try s.check(shown, "“\(words)” in app.py's diff", got: "not there")
        }
    }

    /// A note on a line of health-endpoint's diff, sent to its claude, which fixes the line and commits.
    private static func reviewNote(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let project = site.project
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        let tab = try s.found(project.tabState.tab(for: health), "the tab of health-endpoint")
        let pane = try s.found(tab.agentPane, "its claude")
        let review = try s.found(s.app.store.reviews?.store(for: project), "the review of bookmarks")
        timeline.beat("note", caption: "Leave notes on the diff", readme: true)
        var field: NSTextView?
        try await s.step("Click the line number of \(notedLine) in the diff", within: .seconds(10)) {
            let diff = try s.ui.diffView(in: window)
            let line = try s.found(
                diff.rows.lazy.compactMap { $0.line?.text }.first { $0.contains(notedLine) },
                "the line \(notedLine)"
            )
            let document = try s.found(try ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: line, in: diff)
            let point = document.convert(NSPoint(x: 40, y: y), to: nil)
            let spot = NSPoint(x: point.x.rounded(), y: point.y.rounded())
            timeline.click(at: spot)
            try s.user.click(at: spot, in: window)
        } expect: {
            let editor = try s.found(
                s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first,
                "the note editor"
            )
            let text = try s.found(UIProbe.subtree(editor).lazy.compactMap { $0 as? NSTextView }.first, "its text")
            try s.check(window.firstResponder === text, "the keyboard in the note", got: s.ui.focus(in: window))
            field = text
        }
        let text = try s.found(field, "the note's text")
        let caret = try showCaret(in: text, s: s)
        try await pause(0.3)
        try await s.step("Type “\(note)”", within: .seconds(20)) {
            for character in note {
                s.user.type(String(character), in: window)
                try place(caret, in: text, s: s)
                try await pause(character == " " ? 0.05 : 0.035)
            }
        } expect: {
            try ScenarioCheckFailure.requireEqual(text.string, note, "the note's text")
        }
        try await pause(0.4)
        try await s.step("Press Return: the note saved", within: .seconds(10)) {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            let saved = review.notebook.notes.map(\.note.text)
            try ScenarioCheckFailure.requireEqual(saved, [note], "the review's notes")
            let shown = s.ui.views(in: window).contains { $0 is SavedNoteView && !$0.isHiddenOrHasHiddenAncestor }
            try s.check(shown, "the saved note under its line", got: "none")
        }
        caret.removeFromSuperview()
        try await pause(1.1)
        try await s.step("Click Send to claude in health-endpoint", within: .seconds(20)) {
            let button = try s.ui.finishButton(in: window).main
            try s.check(button.title.hasPrefix("Send to"), "Send in the Changes panel", got: button.title)
            timeline.beat("send", caption: "Send them to the agent at once", readme: true)
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            let inFront = project.viewState.mode == .workspaces && project.activeTab === tab
            try s.check(inFront, "its claude in front", got: "another tab")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Review comments"), "the note at its claude", got: s.tail(screen))
        }
        timeline.move(to: try spot(in: pane, x: 0.72, y: 0.3, s: s))
        try await s.step("Wait for its claude to fix the line and commit", within: .seconds(20)) {
        } expect: {
            try s.check(tab.status == .done, "health-endpoint's claude done", got: "\(tab.status)")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Brewed for 9s"), "the fix ended", got: s.tail(screen))
        }
        try await pause(0.5)
    }

    private static func merge(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        timeline.beat("merge", caption: "Merge when ready", readme: true)
        try await pause(0.2)
        // The Changes panel stayed open beside its claude: the fix is a click away.
        try await clickAppInChanges("the fix", showing: "store.count()", in: window, s: s, timeline: timeline)
        try await pause(0.8)
        try await s.step("Click Merge into main…", within: .seconds(30)) {
            let button = try s.ui.finishButton(in: window).main
            try ScenarioCheckFailure.requireEqual(button.title, "Merge into main…", "the panel's button")
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            let merge = try s.ui.button("Merge", in: window, inside: dialog)
            try s.check(merge.isEnabled, "Merge enabled", got: merge.toolTip ?? "disabled")
        }
        let dialog = try s.ui.requireDialog("Merge into", in: window)
        try await pause(0.9)
        try await s.step("Click Merge", within: .seconds(30)) {
            let button = try s.ui.button("Merge", in: window, inside: dialog)
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge closed", got: "open")
            try s.check(health.isMerged, "health-endpoint merged", got: "not merged")
            _ = try mergedNotice(in: window, s: s)
        }
        try await pause(0.8)
        try await s.step("Click × on the notice of the merge", within: .seconds(30)) {
            let close = try s.noticeCloseButton(of: try mergedNotice(in: window, s: s))
            timeline.click(at: middle(of: close))
            try s.user.press(close)
        } expect: {
            try s.check((try? mergedNotice(in: window, s: s)) == nil, "the notice closed", got: "still there")
        }
        try await pause(0.5)
        try await s.step("Click Git log in the rail: the merge on top", within: .seconds(30)) {
            let rail = try s.ui.railButton("Git log", in: window)
            timeline.click(at: middle(of: rail))
            try s.user.press(rail)
        } expect: {
            let rows = s.ui.drawnRows(inListLabeled: "Commits", in: window) ?? []
            let top = rows.first?.name ?? "no commits"
            try s.check(top.contains("Merge"), "the merge on top", got: top)
        }
        let list = try s.found(
            s.ui.views(in: window).first { $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Commits" },
            "the Commits list"
        )
        let commits = frame(of: list)
        try await pause(0.4)
        // Off the log, onto the empty bar above it.
        timeline.move(to: NSPoint(x: commits.midX + 120, y: commits.maxY + 80))
        try await pause(0.8)
    }

    /// The notice of the merge in the window.
    private static func mergedNotice(in window: NSWindow, s: ScenarioContext) throws -> NoticeView {
        let notices = s.ui.views(in: window).compactMap { $0 as? NoticeView }.filter { !$0.isHiddenOrHasHiddenAncestor }
        let merged = notices.first { notice in
            UIProbe.subtree(notice).contains { ($0 as? NSTextField)?.stringValue.hasPrefix("Merged ") == true }
        }
        return try s.found(merged, "the notice of the merge", got: "\(notices.count) other notices")
    }

    // MARK: - api asks

    private static func answerApi(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let pane = try s.found(site.apiTab.agentPane, "api's claude")
        try await s.prepare("Settings › Notifications: agents that need you show in the window") {
            var settings = s.app.store.settings
            settings.notifications[.needsYou].inWindow = true
            await s.app.store.appSettings.save(settings)
        }
        try await s.step("api's claude comes to its edit and asks", within: .seconds(30)) {
            try Data().write(to: site.cues.appending(path: "api-ask"))
        } expect: {
            try s.check(site.apiTab.status == .needsYou, "api's claude asking", got: "\(site.apiTab.status)")
            _ = try s.found(goToTabNotice(in: window, s: s), "the notice of api's claude")
        }
        timeline.beat("asks", caption: "It asks. You answer.", readme: true)
        try await pause(0.9)
        try await s.step("Click Go to tab on its notice", within: .seconds(30)) {
            let notice = try s.found(goToTabNotice(in: window, s: s), "the notice of api's claude")
            let button = try s.ui.button("Go to tab", in: window, inside: notice)
            timeline.click(at: middle(of: button))
            try s.user.press(button)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            let inFront = shown === site.api && site.api.activeTab === site.apiTab
            try s.check(inFront, "api's claude in front", got: window.title)
        }
        let terminal = try s.ui.terminal(of: pane)
        // Out of the way of the question, which is answered with the keyboard.
        timeline.move(to: try spot(in: pane, x: 0.82, y: 0.78, s: s))
        try await pause(1.2)
        try await s.step("Press Return: Yes") {
            window.makeFirstResponder(terminal)
            timeline.key("↩")
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try s.check(site.apiTab.status != .needsYou, "api's claude answered", got: "\(site.apiTab.status)")
        }
        try await s.step("Wait for api's claude to finish", within: .seconds(20)) {
        } expect: {
            try s.check(site.apiTab.status == .done, "api's claude done", got: "\(site.apiTab.status)")
        }
        try await pause(0.7)
    }

    /// The notice in `window` with Go to tab, of an agent that asks.
    private static func goToTabNotice(in window: NSWindow, s: ScenarioContext) -> NoticeView? {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.first { notice in
            !notice.isHiddenOrHasHiddenAncestor && (try? s.ui.button("Go to tab", in: window, inside: notice)) != nil
        }
    }

    // MARK: - Backlog from Scratch

    /// The notice in `window` of a task Scratch's claude added to a backlog.
    private static func backlogNotice(in window: NSWindow, s: ScenarioContext) -> NoticeView? {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.first { notice in
            !notice.isHiddenOrHasHiddenAncestor && (try? s.ui.button("Show", in: window, inside: notice)) != nil
        }
    }

    /// Scratch's claude puts a task on api's backlog; its red button hides Scratch, and the notice's Show opens the
    /// Backlog on it.
    private static func backlog(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let scratch = s.app.store.scratch
        try await s.prepare("Settings › Notifications: changes to a project show in the window") {
            var settings = s.app.store.settings
            settings.notifications[.projectChanged].inWindow = true
            await s.app.store.appSettings.save(settings)
        }
        timeline.beat("scratch", caption: "Ask an agent anything", keys: keys("scratch", s: s))
        try await pause(0.6)
        try await s.step("Click Scratch in the rail", within: .seconds(30)) {
            let rail = try s.ui.railButton("Scratch", in: window)
            timeline.click(at: middle(of: rail))
            try s.user.press(rail)
        } expect: {
            try s.check(scratch.isShown && site.scratch.isVisible, "Scratch on screen", got: "hidden")
            let over = window.frame.contains(site.scratch.frame)
            try s.check(over, "Scratch over the window", got: "at \(site.scratch.frame)")
        }
        try await s.prepare("Scratch counts as on the user's desktop") {
            // Kept behind the user's windows, the app's windows read as off the active desktop: Scratch's answer
            // would ring the rail's dot as unseen.
            ScratchOnDesktop.standIn(for: scratch)
        }
        try await pause(0.5)
        let pane = try s.found(scratch.activeTab?.pane, "the Scratch agent")
        let terminal = try s.ui.terminal(of: pane)
        try await s.step("Scratch's claude has the keyboard on its own") {
        } expect: {
            let own = try s.found(terminal.window, "the Scratch window")
            let focus = own.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing"
            try s.check(own.firstResponder === terminal, "the keyboard in Scratch's claude", got: focus)
        }
        timeline.move(to: try spot(in: pane, x: 0.7, y: 0.8, of: window, s: s))
        try await pause(0.35)
        try await s.step("Type “\(backlogAsk)” in Scratch and press Return", within: .seconds(30)) {
            await type(backlogAsk, into: terminal, timeline: timeline)
        } expect: {
            try s.check(scratch.status == .working, "Scratch's claude at work", got: "\(scratch.status)")
        }
        try await s.step("Wait for the task on api's backlog and the answer", within: .seconds(20)) {
        } expect: {
            try s.check(scratch.status == .done, "Scratch's claude answered", got: "\(scratch.status)")
            let titles = (site.api.rootBacklog?.tasks ?? []).map(\.title)
            try s.check(titles.contains(backlogTitle), "“\(backlogTitle)” on the backlog", got: "\(titles)")
            _ = try s.found(backlogNotice(in: window, s: s), "the notice of the task added")
        }
        try await pause(1.6)
        timeline.beat("backlog", caption: "Agents keep your backlog", keys: keys("backlog", s: s))
        try await pause(0.2)
        let added = try s.found(site.api.rootBacklog?.tasks.first { $0.title == backlogTitle }, "the new task")
        try await s.step("Click Scratch's red button: Scratch hides, the notice of the task added stays") {
            let red = try s.found(site.scratch.standardWindowButton(.closeButton), "Scratch's red button")
            timeline.click(at: window.convertPoint(fromScreen: site.scratch.convertPoint(toScreen: middle(of: red))))
            // AppKit's window buttons answer no accessibility press.
            red.performClick(nil)
        } expect: {
            try s.check(!scratch.isShown && !site.scratch.isVisible, "Scratch hidden", got: "shown")
            let seen =
                "unseen \(scratch.unseenEvent.map { "\($0)" } ?? "none"), active \(s.app.store.appWindows.isActive)"
            try s.check(scratch.unseenEvent == nil, "no ring on the Scratch icon", got: seen)
            _ = try s.found(backlogNotice(in: window, s: s), "the notice of the task added")
        }
        // The film's hand glides to a click for up to 1.25 s before it: it sets off for Show only once Scratch is gone.
        try await pause(1.5)
        var row: NSView?
        try await s.step("Click Show on the notice of the task added: the Backlog on it", within: .seconds(30)) {
            let notice = try s.found(backlogNotice(in: window, s: s), "the notice of the task added")
            let show = try s.ui.button("Show", in: window, inside: notice)
            timeline.click(at: middle(of: show))
            try s.user.press(show)
        } expect: {
            try s.check(site.api.viewState.mode == .backlog, "the Backlog mode", got: "\(site.api.viewState.mode)")
            row = try BacklogScenario.row(added.number, in: window, s: s)
        }
        try await pause(0.5)
        let line = frame(of: try s.found(row, "the row of the new task"))
        timeline.move(to: NSPoint(x: line.minX + line.width * 0.55, y: line.minY - 14))
        // The page of a window out of sight draws late: the automation's notice waits for it.
        try await s.step("Wait for the task's description", within: .seconds(10)) {
        } expect: {
            let preview = s.ui.views(in: window).lazy.compactMap { $0 as? MarkdownPreviewView }.first
            try s.check(try s.found(preview, "the task's description").isDrawn, "the description drawn", got: "not yet")
        }
        try await pause(0.4)
    }

    // MARK: - An automation's report

    /// The notice in `window` of a result of api's automation.
    private static func reportNotice(in window: NSWindow, s: ScenarioContext) -> NoticeView? {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.first { notice in
            !notice.isHiddenOrHasHiddenAncestor
                && UIProbe.subtree(notice).contains { ($0 as? NSTextField)?.stringValue == automationName }
        }
    }

    /// A run of api's automation ends; its notice's Show opens its report in the Inbox.
    ///
    /// The task's text and the report's are pages that go dark in the film about 3 s after they load: the take keeps
    /// each on screen for less, and the edit holds them longer.
    private static func automationReport(_ site: Site, s: ScenarioContext, timeline: FilmTimeline) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        try await s.prepare("Settings › Notifications: finished work shows in the window") {
            var settings = s.app.store.settings
            settings.notifications[.finished].inWindow = true
            await s.app.store.appSettings.save(settings)
        }
        timeline.beat("automation", caption: "Automations report to your Inbox", keys: keys("inbox", s: s))
        try await pause(0.2)
        let item = try await reportRun(of: site.automation, s: s)
        try await s.step("The notice of the report comes", within: .seconds(10)) {
        } expect: {
            _ = try s.found(reportNotice(in: window, s: s), "the notice of \(automationName)")
        }
        try await pause(1.1)
        try await s.step("Click Show on the notice: the report in the Inbox", within: .seconds(30)) {
            let notice = try s.found(reportNotice(in: window, s: s), "the notice of \(automationName)")
            let show = try s.ui.button("Show", in: window, inside: notice)
            timeline.click(at: middle(of: show))
            try s.user.press(show)
        } expect: {
            try s.check(site.api.viewState.isInboxOpen, "the Inbox open over api", got: "closed")
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, item.id, "the selection")
            _ = try s.ui.label(report.title, in: window)
            for task in report.tasks { _ = try s.ui.label(task.title, in: window) }
        }
        try await pause(0.5)
        let task = frame(of: try s.ui.label(report.tasks[0].title, in: window))
        timeline.move(to: NSPoint(x: task.maxX + 140, y: task.midY + 40))
        try await pause(1.5)
        try await s.step("The film ends with no agent waiting for the user") {
        } expect: {
            let waiting = (site.project.tabs + site.api.tabs).filter { $0.status == .needsYou }
            try s.check(waiting.isEmpty, "no tab needs the user", got: "\(waiting.count) waiting")
        }
    }
}
#endif
