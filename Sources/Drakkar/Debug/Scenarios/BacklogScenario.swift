import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Backlog (⌘5) from the first task to Undo: ⇧⌘B adds a bug, the agent in main adds a feature through
/// `backlog_add`, Start agent takes each to a workspace of its own, a merge into main finishes one, and a
/// Delete of the other's workspace sends it back to Todo until Undo brings it back in progress.
///
/// A task stays selected, its card beside the list: the first one added without a click, through Esc in the
/// list, and the one Filter or the Label filter leaves when it hides the selected one. Esc in the list clears
/// the filters.
///
/// The first Start agent of a project that was never set up asks "Set up workspaces for shop?" first; the task
/// goes in progress once Nothing to set up makes the workspace. The agent in main lists the backlog tools
/// while it runs, as every agent gets them from the server's `tools/list`.
enum BacklogScenario {
    static let bugTitle = "Git log keeps the old branch after checkout in a workspace"
    static let bugBody = "Steps: check out another branch in a workspace, open the Git log."
    /// The branch Start agent makes for ``bugTitle`` with the bug label: three words, the type from the label.
    static let bugBranch = "fix/git-log-keeps"
    static let featureTitle = "Export the orders as CSV"
    static let featureBranch = "feature/export-orders-csv"
    static let question = "Set up workspaces for shop?"

    static let scenario = Scenario(
        block: .backlog,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Backlog/",
            "Sources/DrakkarState/Backlog/",
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Backlog ⌘5: empty, ⇧⌘B adds #1 bug with ⌘↵ add · Esc cancel, ↵ in the title moves to the description; "
            + "#1 is selected with its card and the list has the keys without a click, Esc in the list with no filter "
            + "keeps both; the agent in main lists the backlog tools and adds #2 with backlog_add at the top of Todo, "
            + "no task count under the list; Filter Export hides #1, selects #2 and shows 1 of 2, Esc in Filter "
            + "clears it and the count; Label › bug hides #2, selects #1 and shows Label: bug and 1 of 2, Esc in the "
            + "list clears the filter and the count, #1 stays selected; ⌘⌫ on the selected #2 selects #1 below it, "
            + "Undo brings #2 back; Start "
            + "agent on #1 asks Set up workspaces for shop?, Nothing to set up makes fix/git-log-keeps and puts #1 "
            + "in progress, the window stays in Backlog; the row menu's Start agent in new workspace takes #2 to "
            + "feature/export-orders-csv; Merge into main from Review puts #1 in Done with the merge commit; Delete "
            + "of #2's workspace puts #2 back in Todo, #1 stays done, Undo brings #2 back in progress"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let backlog = try s.found(project.rootBacklog, "the backlog of shop")

        try await s.step("Press ⌘5 (Backlog)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            try s.check(backlog.isLoaded, "the saved backlog read", got: "not yet")
            _ = try s.ui.label("Backlog is empty", in: window)
            _ = try s.ui.button("New task", in: window)
        }
        await s.shot("empty", of: window)

        try await addBug(backlog: backlog, window: window, s: s)
        try await addByAgent(project: project, backlog: backlog, window: window, s: s)
        try await startBug(project: project, backlog: backlog, window: window, s: s)
        try await startFeature(project: project, backlog: backlog, window: window, s: s)
        try await mergeBug(project: project, backlog: backlog, repo: repo, window: window, s: s)
        try await deleteAndUndo(project: project, backlog: backlog, window: window, s: s)
    }

    // MARK: - Adding

    /// ⇧⌘B from the empty Backlog: a title, ↵ to the description, the bug label, ⌘↵ adds #1 to Todo.
    private static func addBug(backlog: BacklogStore, window: NSWindow, s: ScenarioContext) async throws {
        let title = "Add to Backlog"
        try await s.step("Press ⇧⌘B (Add to Backlog…)") {
            try s.user.press("B", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            // A description is several lines: ⌘↵ adds.
            _ = try s.ui.label("⌘↵ add · Esc cancel", in: window, inside: dialog)
            _ = try s.ui.label("shop · Todo · #1", in: window, inside: dialog)
            let add = try s.ui.button("Add", in: window, inside: dialog)
            try s.check(!add.isEnabled, "Add off without a title", got: "on")
            try s.check(window.firstResponder is NSTextView, "the title focused", got: s.ui.focus(in: window))
        }

        try await s.step("Type the title and press ↵") {
            s.user.type(bugTitle + "\n", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.check(s.ui.button("Add", in: window, inside: dialog).isEnabled, "Add on", got: "off")
            // ↵ in the title moves to the description rather than adding.
            try s.check(backlog.tasks.isEmpty, "nothing added on ↵", got: "\(backlog.tasks.map(\.title))")
            let editor = try s.found(window.firstResponder as? NSTextView, "a text view focused")
            try s.check(
                editor.accessibilityLabel() == "Description",
                "the description focused",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Type the description and pick the bug label") {
            s.user.type(bugBody, in: window)
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try labelSegment("bug", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let bug = try labelSegment("bug", in: dialog, s: s)
            try s.check(bug.accessibilityValue() as? Bool == true, "bug picked", got: "not picked")
        }
        await s.shot("add-dialog", of: window)

        try await s.step("Press ⌘↵ to add") {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            let task = try s.found(backlog.task(1), "task #1")
            try ScenarioCheckFailure.requireEqual(task.title, bugTitle, "the title of #1")
            try ScenarioCheckFailure.requireEqual(task.body, bugBody, "the description of #1")
            try ScenarioCheckFailure.requireEqual(task.label, .bug, "the label of #1")
            try ScenarioCheckFailure.requireEqual(task.status, .todo, "the status of #1")
            // The only task is selected without a click, its card beside the list.
            try requireSelected(1, title: bugTitle, in: window, s: s)
            // The list hidden under the empty backlog takes the keyboard back with its row, no click needed;
            // without it, Esc below would go elsewhere and prove nothing.
            try s.check(listHasKeys(in: window, s: s), "the list with the keyboard", got: s.ui.focus(in: window))
            // No filter: no `N of M`.
            try s.check(counts(in: window, s: s).isEmpty, "no N of M", got: counts(in: window, s: s).joined())
        }
        await s.shot("added", of: window)

        try await s.step("Press Esc in the list") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            // The card cannot be closed: Esc leaves the task selected and its card shown.
            try ScenarioCheckFailure.requireEqual(backlog.tasks.count, 1, "the tasks")
            try requireSelected(1, title: bugTitle, in: window, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list with the keyboard", got: s.ui.focus(in: window))
        }
    }

    /// The agent of the main checkout lists the backlog tools, then adds #2 with `backlog_add`.
    private static func addByAgent(
        project: ProjectStore,
        backlog: BacklogStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let newAgentTab = "New \(AgentKind.defaultAgent.name.capitalized) Tab"
        var agent: PaneModel?
        try await s.step("Choose File › \(newAgentTab)", within: .seconds(30)) {
            try s.user.choose("File", newAgentTab, in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            agent = pane
        }
        let pane = try s.found(agent, "the agent pane in main")

        try await s.step("The agent, already running, asks Drakkar for its tools") {
        } expect: {
            let names = try await toolNames(as: pane, s: s)
            for tool in BacklogMCPTools.names.sorted() {
                try s.check(
                    names.contains(tool),
                    "\(tool) among the tools",
                    got: names.sorted().joined(separator: ", ")
                )
            }
        }

        try await s.step("The agent adds a task with backlog_add", within: .seconds(30)) {
            let arguments = #"{"title":"\#(featureTitle)","label":"feature"}"#
            s.user.type("mcp \(BacklogMCPTools.backlogAdd) \(arguments)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Added task #2 to the top of Todo."),
                "the answer naming #2",
                got: s.tail(screen)
            )
            let task = try s.found(backlog.task(2), "task #2")
            try ScenarioCheckFailure.requireEqual(task.label, .feature, "the label of #2")
            // A new task goes to the top of Todo.
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [2, 1], "the order of the tasks")
        }

        try await s.step("Press ⌘5 (Backlog)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            let feature = try row(2, in: window, s: s)
            let bug = try row(1, in: window, s: s)
            try s.check(
                feature.convert(feature.bounds, to: nil).maxY > bug.convert(bug.bounds, to: nil).maxY,
                "#2 above #1",
                got: "below"
            )
            // #1 stays selected: the new task does not take the card.
            try requireSelected(1, title: bugTitle, in: window, s: s)
            // The status bar keeps only the key hints, and no filter shows no `N of M`.
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                !texts.contains { $0.contains(" tasks · ") || $0.contains(" in Todo") },
                "no task count under the list",
                got: texts.filter { $0.contains(" tasks") || $0.contains(" in Todo") }.joined(separator: " | ")
            )
            try s.check(counts(in: window, s: s).isEmpty, "no N of M", got: counts(in: window, s: s).joined())
        }
        await s.shot("agent-added", of: window)

        try await filterHidesSelected(backlog: backlog, window: window, s: s)
        try await filterByLabel(backlog: backlog, window: window, s: s)
        try await deleteSelected(backlog: backlog, window: window, s: s)
    }

    /// Filter Export hides the selected #1: #2 is selected, `1 of 2` shows; Esc in Filter clears it.
    private static func filterHidesSelected(backlog: BacklogStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘F (Filter)") {
            try s.user.press("f", .command, in: window)
        } expect: {
            try s.check(
                isEditing(try query(in: window, s: s), in: window),
                "Filter focused",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Type Export") {
            s.user.type("Export", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try query(in: window, s: s).stringValue, "Export", "Filter")
            try s.check((try? row(1, in: window, s: s)) == nil, "#1 hidden", got: "shown")
            // The selected task hidden, the first one shown takes its place and the card.
            try requireSelected(2, title: featureTitle, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(counts(in: window, s: s), ["1 of 2"], "N of M")
        }
        await s.shot("filtered", of: window)

        try await s.step("Press Esc in Filter") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try query(in: window, s: s).stringValue, "", "Filter")
            _ = try row(1, in: window, s: s)
            try requireSelected(2, title: featureTitle, in: window, s: s)
            try s.check(counts(in: window, s: s).isEmpty, "no N of M", got: counts(in: window, s: s).joined())
            try ScenarioCheckFailure.requireEqual(backlog.tasks.count, 2, "the tasks")
        }
    }

    /// Label › bug over the list hides #2: #1 is selected, the chip reads `Label: bug`, `1 of 2` shows; Esc in
    /// the list clears the filter and the count, #1 stays selected.
    private static func filterByLabel(backlog: BacklogStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the Label filter") {
            try s.user.press(try chip("Label", in: window, s: s))
        } expect: {
            for title in ["Any"] + BacklogLabel.allCases.map(\.rawValue) {
                _ = try s.ui.menuItem(title, in: window)
            }
        }
        await s.shot("label-menu", of: window)

        try await s.step("Click bug") {
            try s.user.press(try s.ui.menuItem("bug", in: window))
        } expect: {
            try s.check(
                !s.ui.views(in: window).contains { $0 is PopupMenu },
                "the menu closed",
                got: "still open"
            )
            try s.check((try? row(2, in: window, s: s)) == nil, "#2 hidden", got: "shown")
            // The selected task hidden, the first one shown takes its place and the card.
            try requireSelected(1, title: bugTitle, in: window, s: s)
            let label = try chip("Label", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.accessibilityValue() as? String, "bug", "the Label filter")
            _ = try s.ui.label("Label:", in: window, inside: label)
            _ = try s.ui.label("bug", in: window, inside: label)
            try ScenarioCheckFailure.requireEqual(counts(in: window, s: s), ["1 of 2"], "N of M")
        }

        // Esc in Filter left the keyboard in the field: Esc there would not reach the list.
        try await s.step("Click the #1 row") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try requireSelected(1, title: bugTitle, in: window, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
        }

        try await s.step("Press Esc in the list") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let label = try chip("Label", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.accessibilityValue() as? String, "Any", "the Label filter")
            _ = try row(2, in: window, s: s)
            try requireSelected(1, title: bugTitle, in: window, s: s)
            try s.check(counts(in: window, s: s).isEmpty, "no N of M", got: counts(in: window, s: s).joined())
            try ScenarioCheckFailure.requireEqual(backlog.tasks.count, 2, "the tasks")
        }
    }

    /// ⌘⌫ on the selected #2 selects #1, the row below, with its card; Undo brings #2 back, #1 stays selected.
    private static func deleteSelected(backlog: BacklogStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the #2 row") {
            try s.user.press(try row(2, in: window, s: s))
        } expect: {
            try requireSelected(2, title: featureTitle, in: window, s: s)
            try s.check(listHasKeys(in: window, s: s), "the list has the keys", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⌘⌫ (Delete)") {
            try s.user.press("\u{7f}", .command, in: window)
        } expect: {
            try s.check(backlog.task(2) == nil, "#2 deleted", got: "still there")
            try requireSelected(1, title: bugTitle, in: window, s: s)
            _ = try s.ui.label("Task deleted", in: window)
            _ = try s.ui.button("Undo", in: window)
        }

        try await s.step("Click Undo") {
            try s.user.press(try s.ui.button("Undo", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [2, 1], "the tasks")
            _ = try row(2, in: window, s: s)
            try requireSelected(1, title: bugTitle, in: window, s: s)
        }
    }

    // MARK: - Start agent

    /// Start agent in #1's card asks the setup question first; Nothing to set up makes `fix/git-log-keeps`.
    private static func startBug(
        project: ProjectStore,
        backlog: BacklogStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the #1 row") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try s.check(try row(1, in: window, s: s).isAccessibilitySelected(), "#1 selected", got: "not selected")
            let start = try s.ui.button("Start agent", in: window)
            try s.check(start.isEnabled, "Start agent on", got: "off")
            _ = try s.ui.label(bugTitle, in: window)
        }
        await s.shot("card", of: window)

        try await s.step("Click Start agent", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Start agent", in: window))
        } expect: {
            // shop was never set up: the first workspace asks first.
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.button("Nothing to set up", in: window, inside: dialog)
            try s.check(project.workspaces.isEmpty, "no workspace before the answer", got: "one made")
        }

        try await s.step("Click Nothing to set up", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            let workspace = try s.found(
                project.workspaces.first { $0.branch == bugBranch },
                "a workspace on \(bugBranch)",
                got: "workspaces: \(project.workspaces.map { $0.branch ?? $0.folderName })"
            )
            try s.check(!project.isPreparing(workspace), "\(bugBranch) made", got: "still being made")
            let tab = try s.found(project.tab(for: workspace), "a tab of \(bugBranch)")
            try s.check(tab.primaryKind == .defaultAgent, "an agent tab in it", got: "a \(tab.primaryKind) tab")
            try requireTaken(1, by: workspace, in: project, backlog: backlog, s: s)
            try s.check(backlog.starting.isEmpty, "no start under way", got: "\(backlog.starting)")
            // The window stays in Backlog; the agent's tab opens in the background.
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            let label = try s.found(try row(1, in: window, s: s).accessibilityLabel(), "the label of #1's row")
            try s.check(label.contains(workspace.name), "the row naming \(workspace.name)", got: label)
            _ = try s.ui.button("Go to workspace", in: window)
        }
        await s.shot("started", of: window)
    }

    /// The row menu of #2: Start agent in new workspace makes `feature/export-orders-csv`.
    private static func startFeature(
        project: ProjectStore,
        backlog: BacklogStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let item = "Start agent in new workspace"
        try await s.step("Right-click the #2 row") {
            try s.user.rightClick(try row(2, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem(item, in: window)
            _ = try s.ui.menuItem("Delete", in: window)
        }
        await s.shot("row-menu", of: window)

        try await s.step("Click \(item)", within: .seconds(40)) {
            try s.user.press(try s.ui.menuItem(item, in: window))
        } expect: {
            let workspace = try s.found(
                project.workspaces.first { $0.branch == featureBranch },
                "a workspace on \(featureBranch)",
                got: "workspaces: \(project.workspaces.map { $0.branch ?? $0.folderName })"
            )
            try s.check(!project.isPreparing(workspace), "\(featureBranch) made", got: "still being made")
            try requireTaken(2, by: workspace, in: project, backlog: backlog, s: s)
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
        }
    }

    // MARK: - Merge

    /// #1's workspace commits; Go to workspace and Review's Merge into main put #1 in Done with the merge.
    private static func mergeBug(
        project: ProjectStore,
        backlog: BacklogStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(project.workspaces.first { $0.branch == bugBranch }, "the workspace of #1")
        try await s.prepare("The agent in \(workspace.name) commits the fix") {
            try await s.disk.commit("Fix the git log", writing: ["log.txt": "fixed\n"], in: workspace.path)
        }

        try await s.step("Click the #1 row") {
            try s.user.press(try row(1, in: window, s: s))
        } expect: {
            try s.check(try row(1, in: window, s: s).isAccessibilitySelected(), "#1 selected", got: "not selected")
            // The card follows on the next pass: its Go to workspace is #1's once its title shows.
            let card = try s.ui.label(bugTitle, in: window)
            try s.check(UIProbe.isOnScreen(card), "#1's card", got: "another card")
            _ = try s.ui.button("Go to workspace", in: window)
        }

        try await s.step("Click Go to workspace") {
            try s.user.press(try s.ui.button("Go to workspace", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(
                same(tab.workspacePath, workspace.path),
                "the tab of \(workspace.name) in front",
                got: "another"
            )
        }

        try await s.step("Press ⌘3 (Review of \(workspace.name))", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… on", got: "off")
        }

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Merge into", in: window)
        }

        try await s.step("Click Merge", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(s.disk.exists(repo.appending(path: "log.txt")), "the fix in main", got: "not merged")
            let task = try s.found(backlog.task(1), "task #1")
            try ScenarioCheckFailure.requireEqual(task.status, .done, "the status of #1")
            let commit = try s.found(task.commit, "the commit of #1")
            let head = try await s.disk.git(["rev-parse", "HEAD"], in: repo)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try s.check(head.hasPrefix(commit) || commit.hasPrefix(head), "main's HEAD \(head)", got: commit)
        }

        try await s.step("Press ⌘5 and unfold Done") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            // Done starts folded: its heading only.
            try s.check((try? row(1, in: window, s: s)) == nil, "#1 under the folded Done", got: "shown")
            _ = try heading("Done", in: window, s: s)
        }

        try await s.step("Click the Done heading") {
            try s.user.press(try heading("Done", in: window, s: s))
        } expect: {
            let label = try s.found(try row(1, in: window, s: s).accessibilityLabel(), "the label of #1's row")
            try s.check(label.hasSuffix("merged"), "#1 merged", got: label)
        }
        await s.shot("done", of: window)
    }

    // MARK: - Delete

    /// Delete of #2's workspace from its row's menu puts #2 back in Todo; Undo brings it back in progress.
    private static func deleteAndUndo(
        project: ProjectStore,
        backlog: BacklogStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(project.workspaces.first { $0.branch == featureBranch }, "the workspace of #2")
        let name = workspace.name
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            try s.check(UIProbe.isOnScreen(try s.ui.workspaceRow(name, in: window)), "the \(name) row", got: "not yet")
        }

        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("⌘↵ delete · Esc cancel", in: window, inside: dialog)
        }

        var undoSeen = false
        try await s.step("Press ⌘↵ to delete", within: .seconds(40)) {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(workspace.path), "the folder in the trash", got: "still there")
            let task = try s.found(backlog.task(2), "task #2")
            try ScenarioCheckFailure.requireEqual(task.status, .todo, "the status of #2")
            try s.check(task.link == nil, "#2 linked to nothing", got: "\(String(describing: task.link))")
            try s.check(task.deletion != nil, "#2 remembering the Delete", got: "no batch")
            // A Delete of another task's workspace leaves a done task as it is.
            try ScenarioCheckFailure.requireEqual(backlog.task(1)?.status, .done, "the status of #1")
            _ = try s.ui.label("\(name) deleted", in: window)
            _ = try s.ui.button("Undo", in: window)
            undoSeen = true
        }
        await s.shot("deleted", of: window)
        try s.check(undoSeen, "Undo on the notice", got: "none")

        try await s.step("Click Undo", within: .seconds(40)) {
            try s.user.press(try s.ui.button("Undo", in: window))
        } expect: {
            let back = try s.found(
                project.workspaces.first { $0.branch == featureBranch && s.disk.exists($0.path) },
                "\(name) listed again"
            )
            try requireTaken(2, by: back, in: project, backlog: backlog, s: s)
            try s.check(backlog.task(2)?.deletion == nil, "the Delete forgotten", got: "still remembered")
        }

        try await s.step("Press ⌘5 (Backlog)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            let label = try s.found(try row(2, in: window, s: s).accessibilityLabel(), "the label of #2's row")
            try s.check(label.contains(name), "#2 in \(name) again", got: label)
        }
        await s.shot("restored", of: window)
    }

    // MARK: - Looking

    /// Fails unless task `number` is in progress in `workspace`.
    @MainActor
    private static func requireTaken(
        _ number: Int,
        by workspace: WorkspaceModel,
        in project: ProjectStore,
        backlog: BacklogStore,
        s: ScenarioContext
    ) throws {
        let task = try s.found(backlog.task(number), "task #\(number)")
        try ScenarioCheckFailure.requireEqual(task.status, .inProgress, "the status of #\(number)")
        let linked = try s.found(task.link?.workspace, "#\(number) linked to a workspace")
        let expected = project.backlogLink(of: workspace).workspace
        try ScenarioCheckFailure.requireEqual(linked.path, expected?.path, "the workspace of #\(number)")
        try ScenarioCheckFailure.requireEqual(linked.branch, workspace.branch, "the branch of #\(number)")
    }

    /// The row of task `number` in the Backlog's list, by its accessibility label `#N, …`.
    @MainActor
    private static func row(_ number: Int, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = s.ui.views(in: window).filter { $0.accessibilityRole() == .row && UIProbe.isOnScreen($0) }
        return try s.found(
            rows.first { $0.accessibilityLabel()?.hasPrefix("#\(number), ") == true },
            "the row of #\(number)",
            got: rows.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        )
    }

    /// Fails unless task `number` is selected in the list and the card beside it shows it.
    @MainActor
    private static func requireSelected(
        _ number: Int,
        title: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let selected = try row(number, in: window, s: s)
        try s.check(selected.isAccessibilitySelected(), "#\(number) selected", got: "not selected")
        let card = try s.found(
            s.ui.views(in: window).first { $0.accessibilityLabel() == "Task" },
            "the card of the selected task"
        )
        _ = try s.ui.label("#\(number)", in: window, inside: card)
        _ = try s.ui.label(title, in: window, inside: card)
    }

    /// True while the list of tasks has the keyboard: the view that holds the rows.
    @MainActor
    private static func listHasKeys(in window: NSWindow, s: ScenarioContext) -> Bool {
        let rows = s.ui.views(in: window).filter {
            $0.accessibilityRole() == .row && $0.accessibilityLabel()?.hasPrefix("#") == true
        }
        guard let list = window.firstResponder as? NSView else { return false }
        return !rows.isEmpty && rows.allSatisfy { $0.superview === list }
    }

    /// The `N of M` texts over the list: shown only while a filter narrows it.
    @MainActor
    private static func counts(in window: NSWindow, s: ScenarioContext) -> [String] {
        s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }.filter { text in
            let parts = text.components(separatedBy: " of ")
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        }
    }

    /// The filter chip `name` over the list: Status, Label or Project.
    @MainActor
    private static func chip(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> FilterChip {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? FilterChip }.first { $0.name == name },
            "the \(name) filter"
        )
    }

    /// Filter by title or #number over the list.
    @MainActor
    private static func query(in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "Filter by title or #number"
            },
            "Filter by title or #number"
        )
    }

    /// True while the keyboard is in `field`: its field editor has it.
    private static func isEditing(_ field: NSTextField, in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.delegate === field
    }

    /// The heading of a status group of the list, such as Done.
    @MainActor
    private static func heading(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let headings = s.ui.views(in: window).filter { $0.accessibilityRole() == .disclosureTriangle }
        return try s.found(
            headings.first { $0.accessibilityLabel()?.caseInsensitiveCompare(name) == .orderedSame },
            "the \(name) heading",
            got: headings.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        )
    }

    /// The segment of Add to Backlog's Label named `label`.
    @MainActor
    private static func labelSegment(_ label: String, in dialog: DialogView, s: ScenarioContext) throws -> NSView {
        try s.found(
            UIProbe.subtree(dialog).first {
                $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == label
            },
            "the label \(label) in the dialog"
        )
    }

    /// The names of the tools Drakkar's MCP server lists to the agent in `pane`, asked as the agent asks.
    @MainActor
    private static func toolNames(as pane: PaneModel, s: ScenarioContext) async throws -> Set<String> {
        let environment = try s.found(pane.command?.environment, "the agent pane's environment")
        let url = try s.found(environment[DrakkarEnvironment.hookURL].flatMap { URL(string: $0) }, "the hook URL")
        let token = try s.found(environment[DrakkarEnvironment.token], "the token")
        var request = URLRequest(url: HookEndpoint(url: url, token: token).mcpURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: HookHeader.token)
        request.setValue(pane.agentID, forHTTPHeaderField: HookHeader.agent)
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to 127.0.0.1, whatever proxy the Mac has.
        configuration.connectionProxyDictionary = [:]
        let (data, _) = try await URLSession(configuration: configuration).data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let tools = (json?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        return Set(tools.compactMap { $0["name"] as? String })
    }

    private static func same(_ one: URL, _ other: URL) -> Bool {
        one.resolvingSymlinksInPath().standardizedFileURL == other.resolvingSymlinksInPath().standardizedFileURL
    }
}
