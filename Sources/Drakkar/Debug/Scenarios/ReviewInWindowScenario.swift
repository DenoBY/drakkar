#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Review beside the tabs: the Changes panel on the right, the diffs of its files in tabs in the centre.
///
/// The `+N −M` of a workspace's row opens the panel for it and brings its tab forward; no diff opens until a file is
/// clicked. A click shows the file in one tab at the end of the strip, its name in italics, the next click another file
/// in the same tab, the keyboard staying in the list; a double click on the file or on the tab keeps it, and the next
/// file opens beside it. A note belongs to the workspace, not to the tab: it is there in the kept tab, and in a new one
/// after that is closed. Another target picked in the panel's header changes the panel alone, its file opens with the
/// workspace's name in front, and a click on a workspace on the left leads the panel again.
///
/// The panel's last line follows the state of what it shows: nothing for your branch, Send with the other actions in
/// its menu while there are notes, Merge without them, Resolve… of a rebase stopped halfway with Abort in its menu, and
/// Delete once merged.
enum ReviewInWindowScenario {
    static let conn = "src/conn.py"
    static let pool = "src/pool.py"
    static let retry = "src/retry.py"
    static let report = "report.py"
    static let committed = [
        conn: "host = 1\n", pool: "size = 1\n", retry: "times = 1\n", report: "rows = 1\n",
    ]
    static let edited = [conn: "host = 2\n", pool: "size = 2\n", retry: "times = 2\n"]
    static let noted = "size = 2"
    static let note = "Why two"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/",
            "Sources/DrakkarState/Review/",
            "Sources/DrakkarUI/Tabs/TabStripView.swift",
            "Sources/DrakkarUI/Tabs/TabContentView.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+Diffs.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/Drakkar/Debug/ReviewProbes.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "The +N −M of a row opens Changes beside its tab; files open in one preview tab, a double click on the file "
            + "or the tab keeps it, a note outlives the tab; another target changes the panel alone and its file names "
            + "its workspace, a row on the left leads the panel again; the last line: none, notes, merge, rebase "
            + "stopped, merged",
        timeLimit: .seconds(180)
    ) { s in
        let repo = try await s.prepare("Make shop with four Python files") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the shop", writing: committed, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (first, _) = try await MergeToolScenario.claudeInNewWorkspace(window: window, project: project, s: s)
        let second = try await anotherWorkspace(than: first, project: project, window: window, s: s)
        try await s.prepare("claude in \(first.name) changes three files; the one in \(second.name) commits a fourth") {
            for (file, text) in edited { try s.disk.write(text, to: file, in: first.path) }
            try await s.disk.commit("Report twice", writing: [report: "rows = 2\n"], in: second.path)
        }
        let run = Run(window: window, project: project, first: first, second: second, repo: repo, s: s)
        try await run.openFromCounter()
        try await run.previewTab()
        try await run.noteOutlivesTab()
        try await run.lineWithNotes()
        try await run.otherTarget()
        try await run.yourBranch()
        try await run.mergedLine()
        try await run.stoppedRebase()
    }

    /// ⌘N once the project is set up: another workspace with claude, its tab in front.
    private static func anotherWorkspace(
        than first: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> WorkspaceModel {
        var made: WorkspaceModel?
        try await s.step("Press ⌘N again", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first { $0 !== first }, "a second workspace")
            _ = try s.runningClaude(in: project)
            try s.check(
                project.activeTab.map(project.workspace(of:)) === workspace,
                "its tab in front",
                got: "another tab"
            )
            made = workspace
        }
        return try s.found(made, "the second workspace")
    }
}

@MainActor
private struct Run {
    typealias Names = ReviewInWindowScenario
    let window: NSWindow
    let project: ProjectStore
    let first: WorkspaceModel
    let second: WorkspaceModel
    let repo: URL
    let s: ScenarioContext

    // MARK: - Tabs of diffs

    func openFromCounter() async throws {
        let tabs = project.openTabs.count
        try await s.step("Wait for the +3 −3 of \(first.name)") {
        } expect: {
            _ = try s.ui.label("+3 −3", in: window, inside: try counter(of: first))
        }
        try await s.step("Click it, with \(second.name) in front") {
            let chip = try counter(of: first)
            try s.user.click(at: chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil), in: window)
        } expect: {
            try requirePanel(on: first)
            try requireInFront(first)
            for file in [Names.conn, Names.pool, Names.retry] { _ = try s.ui.changedFileRow(file, in: window) }
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs, "the tabs: no diff opened by itself")
            try s.check(project.activeTab?.content == .panes, "the workspace's own tab in front", got: "another")
            _ = try s.ui.label("+3 −3", in: window, inside: try s.ui.reviewTargetChip(in: window).superview)
        }
        await s.shot("changes-beside-the-terminal", of: window)
    }

    func previewTab() async throws {
        let tabs = project.openTabs.count
        var preview: TabModel?
        try await s.step("Click \(Names.conn) in CHANGED FILES") {
            try clickFile(Names.conn)
        } expect: {
            let tab = try requireShown(Names.conn, isPreview: true)
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs + 1, "the tabs in the strip")
            try ScenarioCheckFailure.requireEqual(try s.ui.diffHeader(in: window).name, "conn.py", "the name over it")
            try s.check(
                window.firstResponder is ChangedFilesTree,
                "the keyboard in the list",
                got: s.ui.focus(in: window)
            )
            preview = tab
        }
        await s.shot("preview-tab", of: window)
        try await s.step("Click \(Names.pool): the same tab shows it") {
            try clickFile(Names.pool)
        } expect: {
            let tab = try requireShown(Names.pool, isPreview: true)
            try s.check(tab === preview, "the same tab", got: "another")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs + 1, "the tabs in the strip")
        }
    }

    func noteOutlivesTab() async throws {
        try await writeNote()
        let tabs = project.openTabs.count
        let kept = try s.found(project.activeTab, "the tab of \(Names.pool)")
        try await s.step("Double-click \(Names.pool) in CHANGED FILES: its tab stays") {
            let row = try s.ui.changedFileRow(Names.pool, in: window)
            try s.user.doubleClick(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            let tab = try requireShown(Names.pool, isPreview: false)
            try s.check(tab === kept, "the same tab", got: "another")
            try requireNote(shown: true)
        }
        try await s.step("Click \(Names.conn): a new tab beside it") {
            try clickFile(Names.conn)
        } expect: {
            let tab = try requireShown(Names.conn, isPreview: true)
            try s.check(tab !== kept, "another tab", got: "the kept one")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs + 1, "the tabs in the strip")
            try requireNote(shown: false)
        }
        await s.shot("kept-and-preview-tabs", of: window)
        let conn = try s.found(project.activeTab, "the tab of \(Names.conn)")
        try await s.step("Double-click its tab: it stays too") {
            let tab = try s.ui.tab("conn.py", in: window)
            let name = NSPoint(x: tab.bounds.midX, y: tab.bounds.midY)
            try s.user.doubleClickTracked(at: tab.convert(name, to: nil), in: window)
        } expect: {
            let tab = try requireShown(Names.conn, isPreview: false)
            try s.check(tab === conn, "the same tab", got: "another")
        }
        try await s.step("Click \(Names.retry): one more tab, a preview") {
            try clickFile(Names.retry)
        } expect: {
            _ = try requireShown(Names.retry, isPreview: true)
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs + 2, "the tabs in the strip")
        }
        try await s.step("Click \(Names.pool): its kept tab comes forward, the note in it") {
            try clickFile(Names.pool)
        } expect: {
            try s.check(try requireShown(Names.pool, isPreview: false) === kept, "the kept tab", got: "another")
            try ScenarioCheckFailure.requireEqual(project.openTabs.count, tabs + 2, "the tabs in the strip")
            try requireNote(shown: true)
        }
        try await s.step("Press ⌘W: the tab goes, the note stays with the workspace") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(!project.openTabs.contains { $0 === kept }, "the tab closed", got: "still there")
            let hint = try s.ui.finishLine(in: window).hint
            try s.check(hint.hasPrefix("1 note in 1 file"), "1 note in the panel", got: hint)
        }
        try await s.step("Click \(Names.pool) again: the note under its line") {
            try clickFile(Names.pool)
        } expect: {
            _ = try requireShown(Names.pool, isPreview: true)
            try requireNote(shown: true)
        }
        await s.shot("note-in-a-new-tab", of: window)
    }

    private func writeNote() async throws {
        try await s.step("Click the line number of “\(Names.noted)”") {
            let diff = try s.ui.diffView(in: window)
            let rows = try s.found(try ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: Names.noted, in: diff)
            try s.user.click(at: rows.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            let editor = s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first
            let focused = editor.map { (window.firstResponder as? NSView)?.isDescendant(of: $0) == true } == true
            try s.check(focused, "the note editor taking the keyboard", got: "\(s.ui.focus(in: window)) focused")
        }
        try await s.step("Type “\(Names.note)”") {
            s.user.type(Names.note, in: window)
        } expect: {
            _ = try s.ui.button("Save", in: window)
        }
        try await s.step("Press Save") {
            try s.user.press(try s.ui.button("Save", in: window))
        } expect: {
            try requireNote(shown: true)
        }
    }

    // MARK: - Targets

    func otherTarget() async throws {
        let front = try s.found(project.activeTab, "the tab in front")
        try await pickTarget(second.name, on: second) {
            try s.check(project.activeTab === front, "the tab in front left", got: "another")
            try requireInFront(first)
            try requireShown(Names.pool)
            _ = try s.ui.changedFileRow(Names.report, in: window)
            let line = try s.ui.finishLine(in: window)
            try s.check(line.hint.hasPrefix("No notes yet"), "the notes of \(second.name): none", got: line.hint)
            let main = try s.ui.finishButton(in: window).main
            try ScenarioCheckFailure.requireEqual(main.title, "Merge into main…", "the button of the last line")
            try s.check(main.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        await s.shot("other-target-tab-stays", of: window)
        try await s.step("Click ⌄ beside Merge into main…") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            let titles = s.ui.menuTitles(in: window)
            try ScenarioCheckFailure.requireEqual(titles, ["Push branch", "Delete workspace…"], "its menu")
        }
        await s.shot("line-without-notes-menu", of: window)
        try await pressEsc()

        try await s.step("Click \(Names.report): the diff names its workspace") {
            try clickFile(Names.report)
        } expect: {
            let tab = try requireShown(Names.report, isPreview: true)
            try s.check(tab === front, "in the preview tab", got: "another")
            let name = try s.ui.diffHeader(in: window).name
            try ScenarioCheckFailure.requireEqual(name, "\(second.name) · report.py", "the name over it")
            try requireInFront(first)
            try requirePanel(on: second)
        }
        await s.shot("file-of-another-workspace", of: window)

        try await s.step("Click the \(second.name) row") {
            try s.user.press(try s.ui.workspaceRow(second.name, in: window))
        } expect: {
            try requireInFront(second)
            try requirePanel(on: second)
        }
        try await s.step("Click the \(first.name) row: the panel follows") {
            try s.user.press(try s.ui.workspaceRow(first.name, in: window))
        } expect: {
            try requireInFront(first)
            try requirePanel(on: first)
            _ = try s.ui.changedFileRow(Names.conn, in: window)
        }
        await s.shot("panel-follows-the-row", of: window)
    }

    private func pickTarget(
        _ name: String,
        on workspace: WorkspaceModel,
        expect: @escaping () throws -> Void
    ) async throws {
        try await s.step("Click the target in the panel's header") {
            try s.user.press(try s.ui.reviewTargetChip(in: window))
        } expect: {
            _ = try target(name)
        }
        try await s.step("Pick \(name)") {
            try s.user.press(try target(name))
        } expect: {
            try requirePanel(on: workspace)
            try expect()
        }
    }

    private func target(_ name: String) throws -> NSView {
        let targets = s.ui.reviewTargets(in: window)
        let labels = targets.compactMap { $0.accessibilityLabel() }
        return try s.found(
            targets.first { $0.accessibilityLabel().map { $0 == name || $0.hasPrefix(name + ", ") } == true },
            "\(name) in the list of targets",
            got: labels.joined(separator: " | ")
        )
    }

    // MARK: - The last line

    func lineWithNotes() async throws {
        try await s.step("Click ⌄ beside Send") {
            let button = try s.ui.finishButton(in: window)
            try s.check(button.main.title.hasPrefix("Send to ✻ "), "Send in front", got: button.main.title)
            try s.check(button.isPrimary, "Send filled", got: "outlined")
            try s.user.press(button.more)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuTitles(in: window),
                ["Copy as markdown", "Clear notes", "Merge into main…", "Push branch", "Delete workspace…"],
                "its menu"
            )
        }
        await s.shot("line-with-notes-menu", of: window)
        try await pressEsc()
    }

    func yourBranch() async throws {
        try await pickTarget("main", on: project.main) {
            _ = try s.ui.label("main has no uncommitted changes.", in: window)
            let line = try? s.ui.finishButton(in: window)
            try s.check(line == nil, "no last line", got: line?.main.title ?? "")
        }
        await s.shot("line-none-your-branch", of: window)
    }

    func mergedLine() async throws {
        try await s.step("Click the \(second.name) row") {
            try s.user.press(try s.ui.workspaceRow(second.name, in: window))
        } expect: {
            try requirePanel(on: second)
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.check(try s.ui.button("Merge", in: window, inside: dialog).isEnabled, "Merge enabled", got: "off")
        }
        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "the dialog closed", got: "still open")
            let line = try s.ui.finishLine(in: window)
            try ScenarioCheckFailure.requireEqual(line.hint, "merged into main · nothing left to merge", "the line")
            let button = try s.ui.finishButton(in: window)
            try ScenarioCheckFailure.requireEqual(button.main.title, "Delete workspace…", "its button")
            try s.check(!button.hasMenu, "no menu", got: "a ⌄")
            _ = try s.ui.label("Everything in \(second.name) is in main now.", in: window)
        }
        await s.shot("line-merged", of: window)
    }

    /// claude commits and rebases onto a main that changed the same line: git stops, the note still there.
    func stoppedRebase() async throws {
        try await s.prepare("claude in \(first.name) commits, main changes conn.py too, and its rebase stops") {
            try await s.disk.commit("Host two", writing: [:], in: first.path)
            try await s.disk.commit("Host three", writing: [Names.conn: "host = 3\n"], in: repo)
            try await s.disk.stopOnConflict(["rebase", "main"], leaving: "rebase-merge", in: first.path)
        }
        try await s.step("Click the \(first.name) row", within: .seconds(30)) {
            try s.user.press(try s.ui.workspaceRow(first.name, in: window))
        } expect: {
            try requirePanel(on: first)
            let line = try s.ui.finishLine(in: window)
            try s.check(
                line.text?.hasPrefix("Rebasing · 1 conflict") == true,
                "“Rebasing · 1 conflict” in the last line",
                got: line.text ?? "no words"
            )
            let sentence = "Rebase onto main stopped at commit 1 of 1 · 1 file with conflicts · 1 note"
            try ScenarioCheckFailure.requireEqual(line.hint, sentence, "its tooltip")
            let button = try s.ui.finishButton(in: window)
            try ScenarioCheckFailure.requireEqual(button.main.title, "Resolve…", "its button")
        }
        await s.shot("line-rebase-stopped", of: window)
        try await s.step("Click ⌄ beside Resolve…") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            let titles = s.ui.menuTitles(in: window)
            try ScenarioCheckFailure.requireEqual(titles.first, "Abort", "the first item")
            try ScenarioCheckFailure.requireEqual(
                Array(titles.dropFirst()),
                ["Send 1 note to claude", "Copy as markdown", "Clear notes", "Delete workspace…"],
                "the others"
            )
        }
        await s.shot("line-rebase-stopped-menu", of: window)
    }

    // MARK: - Looking

    private func clickFile(_ path: String) throws {
        let row = try s.ui.changedFileRow(path, in: window)
        try s.user.click(at: try UIProbe.spot(of: row), in: window)
    }

    private func pressEsc() async throws {
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuTitles(in: window).isEmpty, "the menu closed", got: "still open")
        }
    }

    private func counter(of workspace: WorkspaceModel) throws -> DiffStatChip {
        let row = try s.ui.workspaceRow(workspace.name, in: window)
        let chip = UIProbe.subtree(row).lazy.compactMap { $0 as? DiffStatChip }.first
        return try s.found(chip.flatMap { UIProbe.isOnScreen($0) ? $0 : nil }, "the +N −M of \(workspace.name)")
    }

    /// Fails unless the diff of `path` is on screen.
    private func requireShown(_ path: String) throws {
        let shown = try s.found(try s.ui.diffView(in: window).document, "a file in the diff")
        try ScenarioCheckFailure.requireEqual(shown.diff.change.path, path, "the file in the diff")
    }

    /// Fails unless the diff of `path` is in the tab in front, marked diff, its name in italics while a preview.
    @discardableResult
    private func requireShown(_ path: String, isPreview: Bool) throws -> TabModel {
        try requireShown(path)
        let tab = try s.found(project.activeTab, "the tab in front")
        try ScenarioCheckFailure.requireEqual(tab.reviewDiff?.path, path, "the file of the tab in front")
        let button = try s.found(
            try s.ui.tabStrip(in: window).tabs.first { $0.isAccessibilitySelected() },
            "the selected tab"
        )
        let name = path.split(separator: "/").last.map(String.init) ?? path
        try ScenarioCheckFailure.requireEqual(button.accessibilityLabel(), "\(name) diff", "the selected tab")
        try ScenarioCheckFailure.requireEqual(s.ui.isPreview(button), isPreview, "its name in italics")
        return tab
    }

    private func requireNote(shown: Bool) throws {
        let notes = s.ui.views(in: window).compactMap { $0 as? SavedNoteView }.filter {
            !$0.isHiddenOrHasHiddenAncestor
        }
        try ScenarioCheckFailure.requireEqual(notes.count, shown ? 1 : 0, "the notes under the lines")
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        try ScenarioCheckFailure.requireEqual(review.notebook.notes.map(\.note.text), [Names.note], "the notes kept")
    }

    /// Fails unless the panel shows the changes of `workspace`, named in its header.
    private func requirePanel(on workspace: WorkspaceModel) throws {
        try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        try s.check(review.target === workspace, "the changes of \(workspace.name)", got: review.target?.name ?? "none")
        let label = try s.ui.reviewTargetChip(in: window).accessibilityLabel() ?? ""
        let name = review.name(of: workspace)
        try s.check(label.hasPrefix("Review target: \(name),"), "\(name) in the panel's header", got: label)
    }

    /// Fails unless the tab in front belongs to `workspace` and its row on the left is the one lit.
    private func requireInFront(_ workspace: WorkspaceModel) throws {
        let copy = project.activeTab.map(project.workspace(of:))
        try s.check(copy === workspace, "a tab of \(workspace.name) in front", got: copy?.name ?? "no tab")
        let row = try s.ui.workspaceRow(workspace.name, in: window)
        try s.check(row.isAccessibilitySelected(), "its row lit", got: "not lit")
    }
}
#endif
