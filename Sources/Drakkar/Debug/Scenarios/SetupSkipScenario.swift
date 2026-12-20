#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Skip in "Run this setup?" holds for the next workspace with the same setup.
///
/// The repository's `.drakkar/workspace/workspace.json` has a setup: ⌘N asks "Run this setup?", Skip makes the
/// workspace without it and the tab says Setup skipped. The next ⌘N asks nothing, does not run the
/// setup either, and its tab says Setup skipped too.
enum SetupSkipScenario {
    static let setup = "touch .setup-ran"
    static let question = "Run this setup?"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/WorkspaceSettings/RunSetupDialog.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SetupStrip.swift",
            "Sources/DrakkarUI/Window/ProjectWindowController.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Children.swift",
            "Sources/DrakkarState/Project/Setup/SetupApproval.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "shop's .drakkar/workspace/workspace.json has a setup: ⌘N asks Run this setup?, Skip makes ws-1 with Setup "
            + "skipped; the next ⌘N asks nothing, runs nothing and ws-2 shows Setup skipped"
    ) { s in
        let repo = try await s.prepare("Make shop with a setup in .drakkar/workspace/workspace.json") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the workspace setup",
                writing: [WorkspaceConfig.relativePath: #"{"setup": "\#(setup)"}"#],
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.button("Skip", in: window, inside: dialog)
        }
        await s.shot("question", of: window)

        var made: WorkspaceModel?
        try await s.step("Click Skip") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Skip", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            try requireSkipped(workspace, project: project, window: window, s: s)
            made = workspace
        }
        let first = try s.found(made, "the first workspace")

        try await s.step("Press ⌘N again", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first { $0 !== first }, "the second workspace")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            try s.check(s.ui.dialog(question, in: window) == nil, "no question", got: "Run this setup? asked again")
            try requireSkipped(workspace, project: project, window: window, s: s)
        }
        await s.shot("skipped-again", of: window)
    }

    /// Fails unless the tab of `workspace` is the one shown, with Setup skipped, and the setup did not run.
    private static func requireSkipped(
        _ workspace: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) throws {
        try s.check(
            project.activeTab === project.tabState.tab(for: workspace),
            "\(workspace.name)'s tab shown",
            got: "another tab"
        )
        _ = try s.ui.label("Setup skipped", in: window)
        _ = try s.ui.label("\(setup) did not run.", in: window)
        try s.check(
            !s.disk.exists(workspace.path.appending(path: ".setup-ran")),
            "the setup not run in \(workspace.name)",
            got: "it ran"
        )
    }
}
#endif
