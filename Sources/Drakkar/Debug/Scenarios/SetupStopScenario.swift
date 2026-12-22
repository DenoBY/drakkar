#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A setup that never ends, stopped from the row's menu and by Delete.
///
/// shop's setup runs a server that does not exit. ⌘N shows ws-1 "creating…" with a × that stops the
/// setup and no right-click menu; the × makes ws-1 with Setup stopped, claude not started and the row
/// "setup stopped". Run again shows "setting up · …" with the × and Stop setup first in the full menu;
/// Stop setup stops it again. Run again: the setup shows in the right corner of the status bar, and Cancel in its
/// list stops it, with a reply that says so. Run again once more, then Delete workspace… names the running setup and
/// Delete anyway stops it and deletes the workspace. Then a setup that fails: Ask ✻ claude to fix on the
/// Setup failed strip opens a workspace setup tab in the main checkout with the failure in its request.
enum SetupStopScenario {
    static let command = "echo dev server ready on :$PORT; sleep 600"
    static let failing = "echo no database for $DRAKKAR_WORKSPACE; exit 1"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/SetupStrip.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarUI/Workspaces/SidebarParts.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Menus.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Scripts.swift",
            "Sources/DrakkarHost/Workspaces/ScriptRuns.swift",
            "Sources/DrakkarModel/Process/CommandOutputTail.swift",
            "Sources/DrakkarProtocol/Workspaces/HostWorkspaceMaker+Scripts.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SetupAssistant.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Fix.swift",
            "Sources/DrakkarState/App/SetupActivities.swift",
            "Sources/DrakkarUI/Components/ActivityPopover.swift",
            "Sources/DrakkarUI/Components/ActivityCorner.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "shop's setup never ends: ws-1's creating… row has a × and no menu; the × makes it with Setup "
            + "stopped and no claude; Run again shows setting up · … with the × and Stop setup first in its menu; "
            + "the setup in the status bar's corner, Cancel in its list stops it; "
            + "Delete workspace… during the setup names it, stops it and deletes ws-1; a failing setup's Ask ✻ "
            + "claude to fix opens a workspace setup tab in the main checkout naming the failure"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Set up shop with a setup that starts a server and never ends") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(setup: command, teardown: nil, copy: shown.copy, shown: shown),
                "the setup saved",
                got: "refused"
            )
            project.settings.markWorkspaceSetupAnswered()
        }

        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let pending = try s.found(project.creations.pending.first, "the creating workspace")
            try s.check(pending.setupCommand == command, "its setup running", got: "\(pending.setupCommand ?? "files")")
            let row = try s.ui.workspaceRow(pending.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(pending.name) row laid out", got: "not yet")
            let stop = try stopButton(in: row, s: s)
            try s.check(UIProbe.isOnScreen(stop), "the × laid out", got: "not yet")
            try s.check(
                stop.toolTip == "Stop setup · \(command)",
                "the × names the setup",
                got: stop.toolTip ?? "no tooltip"
            )
        }
        let name = try s.found(project.creations.pending.first?.name, "the creating workspace")
        await s.shot("creating", of: window)

        try await s.step("Right-click the creating \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "no menu", got: "a menu opened")
        }

        var made: WorkspaceModel?
        try await s.step("Click the × on the \(name) row", within: .seconds(30)) {
            try s.user.press(try stopButton(in: try s.ui.workspaceRow(name, in: window), s: s))
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try requireStopped(workspace, project: project, window: window, s: s)
            made = workspace
        }
        await s.shot("stopped", of: window)
        let workspace = try s.found(made, "the new workspace")

        try await s.step("Click Run again") {
            try s.user.press(try s.ui.button("Run again", in: window))
        } expect: {
            _ = try s.ui.label("running again…", in: window)
            _ = try s.ui.label("setting up · \(command)", in: window)
            let stop = try stopButton(in: try s.ui.workspaceRow(name, in: window), s: s)
            try s.check(UIProbe.isOnScreen(stop), "the × on the setting-up row", got: "not yet")
        }

        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try s.check(
                titles.first == "Stop setup" && titles.last == "Delete workspace…",
                "Stop setup first in the full menu",
                got: titles.joined(separator: ", ")
            )
            // The rows come into sight only on the menu's next layout pass: until then the next step
            // would find nothing to click.
            _ = try s.ui.menuItem("Stop setup", in: window)
        }
        await s.shot("row-menu", of: window)

        try await s.step("Click Stop setup", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Stop setup", in: window))
        } expect: {
            try requireStopped(workspace, project: project, window: window, s: s)
        }

        try await s.step("Click Run again") {
            try s.user.press(try s.ui.button("Run again", in: window))
        } expect: {
            _ = try s.ui.label("setting up · \(command)", in: window)
        }
        try await s.step("Look at the right corner of the status bar") {
        } expect: {
            let corner = try s.ui.activityCorner(in: window)
            try ScenarioCheckFailure.requireEqual(corner.toolTip, "Setting up \(name)", "the corner's tooltip")
        }
        try await s.step("Click the corner") {
            try s.user.press(try s.ui.activityCorner(in: window))
        } expect: {
            let list = try s.found(s.ui.activityList(in: window), "the list of background tasks")
            for text in ["THIS MAC", "Setting up \(name)"] { _ = try s.ui.label(text, in: window, inside: list) }
            _ = try s.ui.label("\(repo.lastPathComponent) · \(command)", in: window, inside: list)
            _ = try s.ui.button("Cancel", in: window, inside: list)
            let corner = try s.ui.activityCorner(in: window)
            // Window coordinates grow upward.
            let below = corner.convert(corner.bounds, to: nil)
            let shown = list.convert(list.bounds, to: nil)
            try s.check(
                abs(shown.maxX - below.maxX) < 1 && shown.minY > below.maxY,
                "the list over the corner, right edges aligned",
                got: "\(shown) over \(below)"
            )
        }
        await s.shot("tasks-list", of: window)
        try await s.step("Click Cancel in the list", within: .seconds(30)) {
            let list = try s.found(s.ui.activityList(in: window), "the list of background tasks")
            try s.user.press(try s.ui.button("Cancel", in: window, inside: list))
        } expect: {
            try requireStopped(workspace, project: project, window: window, s: s)
            _ = try s.notice("Setup of \(name) stopped", in: window)
            try s.check(s.ui.activityList(in: window) == nil, "the list closed with its last task", got: "open")
            try s.check(s.ui.hasNoActivityCorner(in: window), "no corner", got: "the corner")
        }
        await s.shot("task-cancelled", of: window)

        try await s.step("Click Run again") {
            try s.user.press(try s.ui.button("Run again", in: window))
        } expect: {
            _ = try s.ui.label("setting up · \(command)", in: window)
        }
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label(
                "Setup \(command) runs in \(workspace.path.lastPathComponent) — Delete anyway? It is stopped first.",
                in: window,
                inside: dialog
            )
            _ = try s.ui.button("Delete anyway", in: window, inside: dialog)
        }
        await s.shot("delete", of: window)

        try await s.step("Click Delete anyway", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Delete anyway", in: window, inside: dialog))
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the worktree folder gone", got: "it is still there")
            _ = try s.ui.label("\(name) deleted", in: window)
            try s.check(
                project.setups.runningSetup(at: workspace.path) == nil,
                "no setup running",
                got: "still running"
            )
        }
        try await askToFix(repo: repo, project: project, window: window, s: s)
    }

    /// A setup that fails holds the next workspace's claude behind Setup failed; Ask ✻ claude to fix opens a
    /// workspace setup tab of its own in the main checkout with the failure in its request, the strip kept.
    private static func askToFix(repo: URL, project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("shop's setup now fails: \(failing)") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(setup: failing, teardown: nil, copy: shown.copy, shown: shown),
                "the setup saved",
                got: "refused"
            )
        }
        var made: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            guard case .failed = project.setups.status(at: workspace.path) else {
                throw ScenarioCheckFailure(
                    expected: "Setup failed",
                    actual: String(describing: project.setups.status(at: workspace.path))
                )
            }
            _ = try s.ui.label("Setup failed", in: window)
            _ = try s.ui.button("Ask ✻ claude to fix", in: window)
            made = workspace
        }
        await s.shot("setup-failed", of: window)
        let workspace = try s.found(made, "the new workspace")

        try await s.step("Click Ask ✻ claude to fix", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Ask ✻ claude to fix", in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try ScenarioCheckFailure.requireEqual(
                project.tabState.title(of: tab),
                "workspace setup",
                "the new tab's title"
            )
            try s.check(
                project.workspace(of: tab).isMain,
                "the tab in the main checkout",
                got: tab.workspacePath.path()
            )
            let pane = try s.runningClaude(in: project)
            let command = pane.command?.command ?? ""
            try s.check(
                command.contains("Setup of shop failed in \(workspace.name) (code 1)."),
                "the request naming the failure",
                got: command
            )
            try s.check(
                command.contains("no database for \(workspace.path.lastPathComponent)"),
                "the setup's output in the request",
                got: command
            )
            try s.check(
                project.tabState.tab(for: workspace)?.agentPane == nil,
                "\(workspace.name)'s own tab still without claude",
                got: "a claude there"
            )
            guard case .failed = project.setups.status(at: workspace.path) else {
                throw ScenarioCheckFailure(expected: "Setup failed kept", actual: "gone")
            }
        }
        await s.shot("ask-to-fix", of: window)
    }

    /// The × of `row` that stops its setup, while it shows.
    private static func stopButton(in row: WorkspaceRowView, s: ScenarioContext) throws -> ChromeButton {
        let button = UIProbe.subtree(row).compactMap { $0 as? ChromeButton }.first {
            $0.accessibilityLabel() == "Stop setup" && !$0.isHiddenOrHasHiddenAncestor
        }
        return try s.found(button, "the × that stops the setup")
    }

    /// Fails unless `workspace`'s tab shows Setup stopped over a shell, claude not started, and its row
    /// reads "setup stopped".
    private static func requireStopped(
        _ workspace: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) throws {
        guard case .stopped(let stop) = project.setups.status(at: workspace.path), !stop.isRunning else {
            throw ScenarioCheckFailure(
                expected: "Setup stopped",
                actual: String(describing: project.setups.status(at: workspace.path))
            )
        }
        let kinds = project.tabs(for: workspace).flatMap(\.orderedPanes).map(\.kind)
        try s.check(kinds == [.shell], "a shell in place of claude", got: "\(kinds)")
        _ = try s.ui.label("Setup stopped", in: window)
        _ = try s.ui.label("claude was not started.", in: window)
        for title in ["Show output", "Edit settings…", "Start claude anyway", "Run again"] {
            _ = try s.ui.button(title, in: window)
        }
        _ = try s.ui.label("setup stopped", in: window)
        let row = try s.ui.workspaceRow(workspace.name, in: window)
        try s.check((try? stopButton(in: row, s: s)) == nil, "no × once stopped", got: "it is still there")
    }
}
#endif
