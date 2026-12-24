#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The full setup: claude sets it, the user allows it and runs it from the workspace's menu, it fails and
/// runs again, then claude runs it with `run_workspace_setup`.
///
/// shop's light setup makes ws-1. Its claude saves a full setup with `save_workspace_settings`; until the
/// user's Allow, `run_workspace_setup` with `full: true` is refused. After Allow, Run full setup sits after
/// Review in the row's menu; it shows "full setup…" on the row, then fails without the dump it needs:
/// the Full setup failed strip under the running claude, "full setup failed" on the row, Show output titled
/// Full setup output. With the dump in place Run again reads "running again…" with Stop full setup first in
/// the menu, and passing clears the strip; claude's own run then succeeds.
enum FullSetupScenario {
    static let setup = "touch .setup-ran"
    /// Fails with code 1 until `.dump` is in the workspace; long enough to be seen running.
    static let fullSetup = "sleep 4; test -f .dump"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+FullSetup.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
            "Sources/DrakkarState/Project/Setup/SetupQuestionCommands.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SetupStrip.swift",
            "Sources/DrakkarUI/WorkspaceSettings/RunSetupDialog.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Run.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Scripts.swift",
            "Sources/DrakkarHost/Storage/WorkspaceRunFile.swift",
            "Sources/DrakkarProtocol/Workspaces/HostWorkspaceRunLog.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceRuns.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude saves shop's full setup, run_workspace_setup full: true is refused until Allow; Run full setup "
            + "after Review in ws-1's menu shows full setup…, fails with code 1: the Full setup failed strip under "
            + "claude, full setup failed on the row, Full setup output; Run again with Stop full setup in the menu "
            + "passes and clears the strip; claude's run_workspace_setup full: true succeeds"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Set up shop with a light setup of the user's own") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(setup: setup, teardown: nil, copy: shown.copy, shown: shown),
                "the setup saved",
                got: "refused"
            )
            project.settings.markWorkspaceSetupAnswered()
            s.ui.exposeSwiftUIAccessibility()
        }

        var made: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try s.check(!project.isPreparing(workspace), "its setup ended", got: "still preparing")
            let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "its claude pane")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "claude ready", got: s.tail(screen))
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the workspace's claude pane")

        try await claudeSetsFullSetup(project: project, pane: pane, window: window, s: s)
        try await allow(project: project, window: window, s: s)
        try await runAndFail(project: project, workspace: workspace, window: window, s: s)
        try await runAgain(project: project, workspace: workspace, window: window, s: s)

        try await s.step("claude runs the full setup with run_workspace_setup full: true", within: .seconds(30)) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.runWorkspaceSetup) {\"full\":true}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""full_setup":true"#), "the full setup's run in the pane", got: s.tail(screen))
            try s.check(screen.contains(#""result":"succeeded""#), "it succeeded", got: s.tail(screen))
        }
    }

    /// The workspace's claude saves the full setup; it waits for Allow, and claude's run is refused meanwhile.
    private static func claudeSetsFullSetup(
        project: ProjectStore,
        pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let tool = WorkspaceSettingsMCPTools.saveWorkspaceSettings
        try await s.step("claude saves the full setup with save_workspace_settings", within: .seconds(30)) {
            s.user.type("mcp \(tool) {\"full_setup\":\"\(fullSetup)\"}\n", in: window)
        } expect: {
            let asked = try s.found(project.settings.snapshot().asked, "a request waiting for Allow")
            try ScenarioCheckFailure.requireEqual(asked.commands.fullSetup, fullSetup, "the full setup asked for")
        }
        try await s.step("claude runs it with run_workspace_setup full: true before Allow", within: .seconds(30)) {
            s.user.type("mcp \(WorkspaceSettingsMCPTools.runWorkspaceSetup) {\"full\":true}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Not run: the full setup you, the agent, saved waits for the user's Allow"),
                "the refusal in the pane",
                got: s.tail(screen)
            )
        }
    }

    /// Workspace settings shows the full setup waiting for Allow; Allow makes it the project's.
    private static func allow(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await WorkspaceSettingsScenario.clickMore(in: window, s: s)
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try WorkspaceSettingsScenario.requireSheet(
                "The agent wants to add this command. It works only after you allow it:",
                in: window,
                s: s
            )
            try WorkspaceSettingsScenario.requireSheet("Full setup", in: window, s: s)
        }
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            let settings = project.settings.snapshot()
            try s.check(settings.asked == nil, "nothing waiting", got: "still waiting")
            try ScenarioCheckFailure.requireEqual(settings.fullSetup, fullSetup, "the full setup")
        }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// Run full setup from the row's menu: "full setup…" on the row, then the Full setup failed strip.
    private static func runAndFail(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let name = workspace.name
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            let review = titles.firstIndex(of: "Review")
            try s.check(
                review.map { titles.indices.contains($0 + 1) && titles[$0 + 1] == "Run full setup" } == true,
                "Run full setup right after Review",
                got: titles.joined(separator: ", ")
            )
            let item = try s.ui.menuItem("Run full setup", in: window)
            try s.check(item.isAccessibilityEnabled(), "Run full setup enabled", got: "disabled")
        }
        await s.shot("menu", of: window)

        try await s.step("Click Run full setup") {
            try s.user.press(try s.ui.menuItem("Run full setup", in: window))
        } expect: {
            _ = try s.ui.label("full setup…", in: window)
        }

        try await s.step("Wait for the full setup to fail without .dump", within: .seconds(30)) {
        } expect: {
            guard case .fullSetupFailed(let failure) = project.setups.status(at: workspace.path), !failure.isRunning
            else {
                throw ScenarioCheckFailure(
                    expected: "Full setup failed",
                    actual: String(describing: project.setups.status(at: workspace.path))
                )
            }
            try ScenarioCheckFailure.requireEqual(failure.code, 1, "its exit code")
            _ = try s.ui.label("Full setup failed", in: window)
            _ = try s.ui.label("the workspace stays light.", in: window)
            for title in ["Show output", "Edit settings…", "Run again"] {
                _ = try s.ui.button(title, in: window)
            }
            try s.check(
                (try? s.ui.button("Start claude anyway", in: window)) == nil,
                "no Start claude anyway",
                got: "it is there"
            )
            _ = try s.ui.label("full setup failed", in: window)
            let kinds = project.tabs(for: workspace).flatMap(\.orderedPanes).map(\.kind)
            try s.check(kinds == [.claude], "claude still in its tab, no shell", got: "\(kinds)")
        }
        await s.shot("strip", of: window)

        try await s.step("Click Show output") {
            try s.user.press(try s.ui.button("Show output", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Full setup output", in: window)
        }
        try await s.step("Click Close") {
            let dialog = try s.ui.requireDialog("Full setup output", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Full setup output", in: window) == nil, "the output closed", got: "still open")
        }
    }

    /// Run again with the dump in place: "running again…", Stop full setup first in the menu, and the
    /// strip gone once it passed.
    private static func runAgain(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let name = workspace.name
        try await s.prepare("Put the dump the full setup needs into \(name)") {
            try s.disk.write("dump\n", to: ".dump", in: workspace.path)
        }
        try await s.step("Click Run again") {
            try s.user.press(try s.ui.button("Run again", in: window))
        } expect: {
            _ = try s.ui.label("running again…", in: window)
            _ = try s.ui.label("full setup…", in: window)
        }
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try s.check(
                titles.first == "Stop full setup" && !titles.contains("Run full setup"),
                "Stop full setup first, no Run full setup",
                got: titles.joined(separator: ", ")
            )
            _ = try s.ui.menuItem("Stop full setup", in: window)
        }
        await s.shot("menu-running", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "the menu closed", got: "still open")
        }
        try await s.step("Wait for the full setup to pass", within: .seconds(30)) {
        } expect: {
            try s.check(project.setups.status(at: workspace.path) == nil, "no strip", got: "still shown")
            try s.check(!project.setups.runsFullSetup(at: workspace.path), "the full setup ended", got: "still running")
            try s.check(!s.ui.showsText("Full setup failed", in: window), "the strip gone", got: "still there")
        }
    }
}
#endif
