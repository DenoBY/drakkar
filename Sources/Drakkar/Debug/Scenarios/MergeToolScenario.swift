#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The user asks the workspace's claude to merge and delete: it calls `merge_workspace` on Drakkar's MCP
/// server, as claude does, and the branch goes into main as with Merge in Review, with the merged notice, whose
/// View in Git log shows the merge commit; once its turn ends the workspace goes and its tab stays with the last answer.
///
/// The stand-in claude makes the call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`), with
/// the pane's hook address, token and agent id, so the whole path runs: HookServer, the broker, Review.
enum MergeToolScenario {
    static let file = "checkout.txt"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Merge.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+List.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/ProjectStore+ToolNames.swift",
            "Sources/DrakkarState/Review/ReviewStore+AgentMerge.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/ReviewStore+Merge.swift",
            "Sources/DrakkarHost/HostEngine+Merge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Checks.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Run.swift",
            "Sources/DrakkarProtocol/Workspaces/WorkspaceMerge.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceMerge.swift",
            "Sources/DrakkarState/Review/MergeTarget.swift",
            "Sources/DrakkarState/Review/ProjectStore+Merged.swift",
            "Sources/DrakkarState/Agents/ProjectStore+MergedChildren.swift",
            "Sources/DrakkarState/Agents/ProjectStore+ParentHold.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Project/ProjectStore+RetiredTabs.swift",
            "Sources/DrakkarState/Agents/DrakkarTools.swift",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario.swift",
        ).adding(Scenarios.notices, Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude in a workspace asks workspace_status by name, is refused a taken name by create_workspaces, "
            + "calls merge_workspace with delete: a merge commit on main, the merged notice "
            + "says when it goes; its View in Git log opens the log at the merge commit, the list of commits with the "
            + "keyboard; at the turn's end the row goes, the tab stays with its last answer, Close tab"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        let (workspace, pane) = try await claudeInNewWorkspace(window: window, project: project, s: s)

        try await s.prepare("claude in the workspace commits \(file)") {
            try await s.disk.commit("Add checkout", writing: [file: "checkout\n"], in: workspace.path)
        }

        let name = workspace.name
        try await s.step("claude asks workspace_status for \(name) by its name", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.workspaceStatus) {\"workspace\":\"\(name)\"}\n", in: window)
        } expect: {
            // The answer is one long JSON line, wrapped by the terminal.
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the status named \(name)", got: s.tail(screen))
            let branch = workspace.branch ?? name
            try s.check(screen.contains(#""branch":"\#(branch)""#), "its branch in the status", got: s.tail(screen))
        }
        try await s.step(
            "claude asks create_workspaces for a workspace named \(name): refused, the name is taken",
            within: .seconds(30)
        ) {
            let task = #"{"tasks":[{"task":"Add a cart","name":"\#(name)","type":"feature"}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""status":"failed""#), "the task refused", got: s.tail(screen))
            try s.check(project.workspaces.count == 1, "no workspace made", got: "\(project.workspaces.count)")
        }
        try await s.step(
            "The user says “merge it and delete the workspace”: claude calls merge_workspace",
            within: .seconds(30)
        ) {
            s.user.type("mcp \(DrakkarMCPTools.mergeWorkspace) {\"delete\":true}\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), "checkout\n", "main's \(file)")
            let parents = try await s.disk.git(["rev-list", "--parents", "-n", "1", "HEAD"], in: repo)
            try s.check(parents.split(separator: " ").count == 3, "a merge commit on main", got: parents)
            try s.check(workspace.isMerged, "the workspace marked merged", got: "not merged")
            _ = try s.notice(
                "Merged \(name) into main",
                saying: "shop · 1 commit, 1 file · deleted when claude’s turn ends",
                in: window
            )
            let answer = try s.ui.screen(of: pane)
            try s.check(
                answer.contains("Merged \(name) into main: 1 commit, 1 file. Deleted when this turn ends."),
                "claude's answer in its pane",
                got: s.tail(answer)
            )
            try s.check(s.disk.exists(workspace.path), "the workspace still there during the turn", got: "gone")
        }
        await s.shot("during-turn", of: window)
        try await viewInGitLog(notice: "Merged \(name) into main", repo: repo, project: project, window: window, s: s)

        try await s.prepare("claude finishes its turn (Stop)") {
            let session = try s.found(pane.sessionID, "the session Drakkar started claude with")
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: session, agentID: pane.agentID))
        }

        var tab: TabModel?
        try await s.step("The turn ends: Drakkar deletes the workspace and keeps the tab", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the workspace folder gone", got: "still there")
            try s.check(
                !project.workspaces.contains { $0 === workspace },
                "the workspace row gone",
                got: "still listed"
            )
            let kept = try s.found(project.tabs.first { $0.agentPane === pane }, "the agent's tab kept")
            try s.check(kept.retirement != nil, "the tab retired", got: "live")
            try s.check(pane.exit != nil, "its claude ended", got: "still running")
            _ = try s.ui.label("\(name) merged into main and deleted", in: window)
            _ = try s.ui.label("Its last answer is above.", in: window)
            _ = try s.ui.button("Close tab", in: window)
            try s.check(
                s.ui.labels("claude exited", in: window).isEmpty,
                "no “claude exited” strip",
                got: "shown"
            )
            tab = kept
        }
        await s.shot("after-deletion", of: window)
        let kept = try s.found(tab, "the retired tab")

        try await s.step("Click Close tab") {
            try s.user.press(try s.ui.button("Close tab", in: window))
        } expect: {
            try s.check(!project.tabs.contains { $0 === kept }, "the tab closed", got: "still open")
        }
    }

    /// View in Git log of the merged notice, with a newer commit on another branch on top of the merge: the log opens
    /// at the merge commit, the arrows in the list of commits.
    private static func viewInGitLog(
        notice: String,
        repo: URL,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let merge = try await s.prepare("git outside Drakkar commits on the branch next, on top of the merge") {
            let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
            let next = try await s.disk.git(
                ["commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "Plan the next release"],
                in: repo
            )
            _ = try await s.disk.git(["update-ref", "refs/heads/next", next], in: repo)
            return subject
        }
        try await s.step("Click View in Git log in the notice “\(notice)”") {
            let shown = try s.notice(notice, in: window)
            try s.user.press(try s.ui.button("View in Git log", in: window, inside: shown))
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
            try ScenarioCheckFailure.requireEqual(rows.first?.name, "Plan the next release", "the newest commit")
            let selected = rows.filter(\.isSelected).map(\.name)
            try ScenarioCheckFailure.requireEqual(selected, [merge], "the commits selected")
            try ScenarioCheckFailure.requireEqual(s.ui.focus(in: window), "GitLogTable", "the view with the keyboard")
        }
    }

    /// ⌘N in a project never set up, then Nothing to set up: a new workspace whose tab runs the stand-in
    /// claude, in front and typing.
    static func claudeInNewWorkspace(
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws -> (workspace: WorkspaceModel, pane: PaneModel) {
        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            // The project was never set up: the first New workspace asks first.
            _ = try s.ui.requireDialog(WorkspaceSettingsScenario.question, in: window)
        }

        var made: (workspace: WorkspaceModel, pane: PaneModel)?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(WorkspaceSettingsScenario.question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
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
        return try s.found(made, "the new workspace and its claude")
    }
}
#endif
