import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A setup that never ends, stopped from the row's menu and by Delete.
///
/// shop's setup runs a server that does not exit. ⌘N shows ws-1 "creating…"; its right-click menu is
/// Stop setup alone, which makes ws-1 with Setup stopped, claude not started and the row "setup stopped".
/// Run again shows "setting up · …" with Stop setup first in the full menu; Stop setup stops it again.
/// Run again once more, then Delete workspace… names the running setup and Delete anyway stops it and
/// deletes the workspace.
enum SetupStopScenario {
    static let command = "echo dev server ready on :$PORT; sleep 600"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/SetupStrip.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "shop's setup never ends: ws-1's creating… row offers only Stop setup, which makes it with Setup "
            + "stopped and no claude; Run again shows setting up · … with Stop setup first in its menu; Delete "
            + "workspace… during the setup names it, stops it and deletes ws-1"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Set up shop with a setup that starts a server and never ends") {
            let shown = project.workspaceSettings()
            try s.check(
                project.saveWorkspaceSettings(setup: command, teardown: nil, copy: shown.copy, shown: shown),
                "the setup saved",
                got: "refused"
            )
            project.markWorkspaceSetupAnswered()
        }

        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let pending = try s.found(project.creatingWorkspaces.first, "the creating workspace")
            try s.check(pending.setupCommand == command, "its setup running", got: "\(pending.setupCommand ?? "files")")
            let row = try s.ui.workspaceRow(pending.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(pending.name) row laid out", got: "not yet")
        }
        let name = try s.found(project.creatingWorkspaces.first?.name, "the creating workspace")

        try await s.step("Right-click the creating \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Stop setup", in: window)
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try s.check(titles == ["Stop setup"], "Stop setup alone", got: titles.joined(separator: ", "))
        }
        await s.shot("creating-menu", of: window)

        var made: WorkspaceModel?
        try await s.step("Click Stop setup", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Stop setup", in: window))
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
            try s.check(project.runningSetup(at: workspace.path) == nil, "no setup running", got: "still running")
        }
    }

    /// Fails unless `workspace`'s tab shows Setup stopped over a shell, claude not started, and its row
    /// reads "setup stopped".
    private static func requireStopped(
        _ workspace: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) throws {
        guard case .stopped(let stop) = project.setupStatus(at: workspace.path), !stop.isRunning else {
            throw ScenarioCheckFailure(
                expected: "Setup stopped",
                actual: String(describing: project.setupStatus(at: workspace.path))
            )
        }
        try s.check(stop.output.hasPrefix("dev server ready on :"), "the output so far kept", got: stop.output)
        let kinds = project.tabs(for: workspace).flatMap(\.orderedPanes).map(\.kind)
        try s.check(kinds == [.shell], "a shell in place of claude", got: "\(kinds)")
        _ = try s.ui.label("Setup stopped", in: window)
        _ = try s.ui.label("claude was not started.", in: window)
        for title in ["Show output", "Edit settings…", "Start claude anyway", "Run again"] {
            _ = try s.ui.button(title, in: window)
        }
        _ = try s.ui.label("setup stopped", in: window)
    }
}
