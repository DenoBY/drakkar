#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Review's Send with two claude tabs on your branch.
///
/// A note on the branch's uncommitted change: Send is a split button that names the agent it goes to by its tab's
/// title, `Send to ✻ New session 2`, and its ⌄ lists both agents under Send to, ✓ at that one, then Copy as markdown
/// and Clear notes. Picking the other sends the note to it at once: the window goes to its tab, its prompt gets the
/// notes and Review's are gone, the last line of the panel with them, the panel staying. The next note's Send names
/// that agent, and goes to it.
enum ReviewSendScenario {
    static let file = "app.py"
    static let committed = "alpha\nbeta\ngamma\n"
    static let noted = "gamma(1)"
    static let edited = "alpha\nbeta\n\(noted)\n"
    static let first = "Say why"
    static let second = "And a test"
    /// The titles of the two claudes' tabs, which nothing was sent to yet.
    static let titles = ["New session", "New session 2"]

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarState/Review/SendAgent.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
        ),
        summary:
            "Send with two claude tabs on your branch is a split button naming its agent by its tab's title; its ⌄ "
            + "lists both, ✓ at that one, and a pick sends the note to the other at once, its tab shown; the next "
            + "Send names it"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file), then change its third line, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: committed], in: repo)
            try s.disk.write(edited, to: file, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var agents: [PaneModel] = []
        for _ in 1...2 {
            try await s.step("Choose File › New Claude Tab") {
                try s.user.choose("File", "New Claude Tab", in: window)
            } expect: {
                let pane = try s.runningClaude(in: project)
                try s.check(!agents.contains { $0 === pane }, "a new claude", got: "the same one")
                agents.append(pane)
            }
        }
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == noted }, "\(noted) in the diff", got: "not yet")
        }
        try await writeNote(first, in: window, s: s)

        var named: PaneModel?
        try await s.step("Look at Send") {
        } expect: {
            let send = try s.ui.finishButton(in: window)
            try s.check(send.hasMenu, "Send with its ⌄", got: "a plain button")
            let chosen = try s.found(review.targetAgent, "the agent Send names")
            let name = titles[try s.found(agents.firstIndex { $0 === chosen }, "one of the two claudes")]
            try ScenarioCheckFailure.requireEqual(send.main.title, title(name), "Send's title")
            try s.check(
                send.main.toolTip?.hasPrefix("Send the notes to \(AgentKind.claude.mark) \(name) in ") == true,
                "the tooltip naming \(name) and the place",
                got: send.main.toolTip ?? "none"
            )
            named = chosen
        }
        let chosen = try s.found(named, "the agent Send names")
        let other = try s.found(agents.first { $0 !== chosen }, "the other claude")
        let otherName = titles[try s.found(agents.firstIndex { $0 === other }, "its place")]
        try await s.step("Click Send's ⌄") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            _ = try s.ui.label("SEND TO", in: window)
            let rows = menuRows(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                rows.map { $0.accessibilityLabel() ?? "" },
                titles + ["Copy as markdown", "Clear notes"],
                "the menu's agents and the other actions"
            )
            let ticked = rows.filter { $0.isAccessibilitySelected() }.compactMap { $0.accessibilityLabel() }
            try s.check(!ticked.contains(otherName) && ticked.count == 1, "✓ at the agent Send names", got: "\(ticked)")
        }
        await s.shot("send-menu", of: window)
        try await s.step("Click \(otherName)") {
            try s.user.press(try s.ui.menuItem(otherName, in: window))
        } expect: {
            try requireSent(to: other, not: chosen, times: 1, in: project, s: s)
            try s.check(review.notebook.notes.isEmpty, "Review's notes gone", got: "\(review.notebook.notes.count)")
            _ = try s.ui.changedFileRow(file, in: window)
            let line = try? s.ui.finishButton(in: window)
            try s.check(line == nil, "no last line for your branch without notes", got: line?.main.title ?? "")
        }
        await s.shot("sent", of: window)

        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == noted }, "\(noted) in the diff", got: "not yet")
            let saved = s.ui.views(in: window).contains { $0 is SavedNoteView && !$0.isHiddenOrHasHiddenAncestor }
            try s.check(!saved, "the sent note gone from the diff", got: "still under its line")
        }
        try await writeNote(second, in: window, s: s)
        try await s.step("Click Send") {
            let send = try s.ui.finishButton(in: window)
            try ScenarioCheckFailure.requireEqual(send.main.title, title(otherName), "Send's title")
            try s.user.press(send.main)
        } expect: {
            try requireSent(to: other, not: chosen, times: 2, in: project, s: s)
        }
    }

    /// `Send to ✻ New session 2`.
    private static func title(_ label: String) -> String {
        "Send to \(AgentKind.claude.mark) \(label)"
    }

    /// Clicks the line number of the changed line, types `text` in the note's editor and saves it.
    private static func writeNote(_ text: String, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the line number of \(noted)") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try ReviewWideLineScenario.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: noted, in: diff)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let focused = (window.firstResponder as? NSView)?.isDescendant(of: editor) == true
            try s.check(focused, "the note editor taking the keyboard", got: "\(s.ui.focus(in: window)) focused")
        }
        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let field = UIProbe.subtree(editor).lazy.compactMap { $0 as? NSTextView }.first
            try ScenarioCheckFailure.requireEqual(field?.string, text, "the note's text")
            // The editor's buttons get their place on its first layout pass, which may come after the text.
            _ = try s.ui.button("Save", in: window, inside: editor)
        }
        try await s.step("Press Save") {
            try s.user.press(try s.ui.button("Save", in: window, inside: try editor(in: window, s: s)))
        } expect: {
            _ = try s.ui.finishButton(in: window)
        }
    }

    /// Fails unless the window shows the tab of `agent`, whose prompt got the notes `times` times.
    ///
    /// The prompt of `other` got none.
    private static func requireSent(
        to agent: PaneModel,
        not other: PaneModel,
        times: Int,
        in project: ProjectStore,
        s: ScenarioContext
    ) throws {
        try s.check(project.viewState.mode == .workspaces, "the window on its tabs", got: "\(project.viewState.mode)")
        try s.check(project.activeTab === project.tab(of: agent), "the tab of the picked claude", got: "another")
        let screen = try s.ui.screen(of: agent)
        let sent = screen.components(separatedBy: "# Review comments").count - 1
        try s.check(sent == times, "the notes in its prompt \(times) times", got: "\(sent): \(s.tail(screen))")
        let untouched = try s.ui.screen(of: other)
        try s.check(!untouched.contains("# Review comments"), "nothing at the other claude", got: s.tail(untouched))
    }

    private static func menuRows(in window: NSWindow, s: ScenarioContext) -> [NSView] {
        s.ui.views(in: window).compactMap { $0 as? PopupMenu }.flatMap { UIProbe.subtree($0) }
            .filter { $0.accessibilityRole() == .menuItem }
    }

    private static func editor(in window: NSWindow, s: ScenarioContext) throws -> NoteEditorView {
        try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first, "the note editor")
    }
}
#endif
