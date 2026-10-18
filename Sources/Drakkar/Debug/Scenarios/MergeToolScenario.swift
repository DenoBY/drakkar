import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The user asks the workspace's claude to merge: it calls `merge_workspace` on Drakkar's MCP server, as
/// claude does, and the branch goes into main as with Merge in Review, with the merged notice in the window.
///
/// The stand-in claude makes the call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`), with
/// the pane's hook address, token and agent id, so the whole path runs: HookServer, the broker, Review.
enum MergeToolScenario {
    static let file = "checkout.txt"

    static let scenario = Scenario(
        summary:
            "claude in a workspace calls merge_workspace: its commit goes into main with a merge commit, the "
            + "merged notice shows, and claude reads the answer"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var made: (workspace: WorkspaceModel, pane: PaneModel)?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first, "a workspace", got: "none")
            let pane = try s.runningClaude(in: project)
            try s.check(
                project.workspace(of: try s.found(project.activeTab, "an active tab")) === workspace,
                "the workspace's tab in front",
                got: "another tab"
            )
            try s.requireTyping(into: pane, in: window)
            made = (workspace, pane)
        }
        let (workspace, pane) = try s.found(made, "the new workspace and its claude")

        try await s.prepare("claude in the workspace commits \(file)") {
            try await s.disk.commit("Add checkout", writing: [file: "checkout\n"], in: workspace.path)
        }

        var answer = ""
        try await s.step("The user says “merge it”: claude calls merge_workspace", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.mergeWorkspace)\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), "checkout\n", "main's \(file)")
            let parents = try await s.disk.git(["rev-list", "--parents", "-n", "1", "HEAD"], in: repo)
            try s.check(
                parents.split(separator: " ").count == 3,
                "a merge commit on main",
                got: parents
            )
            try s.check(workspace.isMerged, "the workspace marked merged", got: "not merged")
            _ = try s.ui.label("Merged \(workspace.name) into main", in: window)
            answer = try s.ui.screen(of: pane)
            try s.check(
                answer.contains("Merged \(workspace.name) into main: 1 commit, 1 file."),
                "claude's answer in its pane",
                got: s.tail(answer)
            )
        }
        await s.shot("merged", of: window)
        try s.check(s.disk.exists(workspace.path), "the workspace kept: delete was not asked for", got: "gone")
    }
}
