#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// claude in a workspace calls `merge_workspace` by its name while main changed the same lines.
///
/// Drakkar refuses with what to do, merge main into the workspace's branch and resolve, and main stays as
/// it was. Once claude has done that, the same call merges cleanly.
enum MergeToolConflictScenario {
    static let file = "checkout.txt"
    static let resolved = "checkout by claude, rates from main\n"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Merge.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+AgentMerge.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+Merge.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+Merge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Checks.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Run.swift",
            "Sources/DrakkarProtocol/Workspaces/WorkspaceMerge.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceMerge.swift",
            "Sources/DrakkarState/Agents/DrakkarTools.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude calls merge_workspace by name while main changed the same lines: refused with “merge main into "
            + "the workspace's branch, resolve…”, main untouched; once main is merged in and resolved, the same call "
            + "merges cleanly"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main with \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add checkout", writing: [file: "checkout\n"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let name = workspace.name

        let main = try await s.prepare("claude commits \(file) in \(name); main changes the same line") {
            try await s.disk.commit("Rework checkout", writing: [file: "checkout by claude\n"], in: workspace.path)
            try await s.disk.commit("Add rates", writing: [file: "checkout with rates\n"], in: repo)
            return try await s.disk.hash(in: repo)
        }

        let call = "mcp \(DrakkarMCPTools.mergeWorkspace) {\"workspace\":\"\(name)\"}\n"
        try await s.step("claude calls merge_workspace for \(name): refused, the lines conflict", within: .seconds(30))
        {
            s.user.type(call, in: window)
        } expect: {
            // The answer is long lines, wrapped by the terminal.
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Not merged: \(name) can't merge cleanly into main."),
                "the merge refused",
                got: s.tail(screen)
            )
            try s.check(
                screen.contains("merge main into the workspace's branch, resolve the conflicts"),
                "what resolves it",
                got: s.tail(screen)
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            try ScenarioCheckFailure.requireEqual(try await s.disk.porcelainStatus(of: repo), "", "main's status")
            try s.check(!workspace.isMerged, "\(name) not merged", got: "marked merged")
        }
        await s.shot("refused", of: window)

        try await s.prepare("claude merges main into \(name)'s branch, resolves \(file) and commits") {
            try await s.disk.stopOnConflict(["merge", "-q", "main"], leaving: "MERGE_HEAD", in: workspace.path)
            try s.disk.write(resolved, to: file, in: workspace.path)
            try await s.disk.git(["add", file], in: workspace.path)
            try await s.disk.git(["commit", "-q", "--no-edit"], in: workspace.path)
        }

        try await s.step("claude calls merge_workspace for \(name) again: it merges", within: .seconds(30)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Merged \(name) into main: "), "claude's answer", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), resolved, "main's \(file)")
            let parents = try await s.disk.parents(in: repo)
            try s.check(parents.count == 2, "a merge commit on main", got: "\(parents.count) parents")
            try s.check(workspace.isMerged, "\(name) marked merged", got: "not merged")
        }
        await s.shot("merged", of: window)
    }
}
#endif
