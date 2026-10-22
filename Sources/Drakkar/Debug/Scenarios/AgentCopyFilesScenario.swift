import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import Foundation

/// A subagent's copy gets the project's copy list from the workspace it is made from, without setup,
/// with the workspace's `.drakkar/` that git does not see.
///
/// The copy is made by the real `worktree-create` hook the app wrote, run as Claude Code runs it for a
/// subagent with `isolation: worktree`: the input on stdin, the environment of the workspace's claude
/// pane (`DRAKKAR_HOOK_URL`, `DRAKKAR_TOKEN`, `DRAKKAR_AGENT_ID`, `DRAKKAR_AGENT_WORKTREES`). The hook
/// asks the app's hook server at `/copy`, which copies `.worktreeinclude`'s list from the workspace.
enum AgentCopyFilesScenario {
    static let name = "agent-c0ffee12"
    /// Names the files new workspaces and agent copies get; git ignores them.
    static let include = "vendor/\n.claude/settings.local.json\n"
    static let settings = "{\"permissions\": {\"allow\": [\"Bash(swift build)\"]}}\n"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AppStore+AgentCopyFiles.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "A subagent's copy made by the real worktree-create hook from a workspace's claude gets vendor/ and "
            + ".claude/settings.local.json of .worktreeinclude and the .drakkar/ scripts git does not see from that "
            + "workspace, without setup"
    ) { s in
        let repo = try await s.prepare("Make shop whose .worktreeinclude names the ignored vendor/ and settings") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Copy dependencies into workspaces",
                writing: [".gitignore": include, WorkspaceConfig.worktreeIncludePath: include],
                in: repo
            )
            try s.disk.write("<?php // lib\n", to: "vendor/lib/a.php", in: repo)
            try s.disk.write(settings, to: ".claude/settings.local.json", in: repo)
            try s.disk.write("echo main\n", to: ".drakkar/serve.sh", in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var made: WorkspaceModel?
        var claude: PaneModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            // .worktreeinclude counts as set up: no question.
            try s.check(
                s.ui.dialog("Set up workspaces for shop?", in: window) == nil,
                "no question: .worktreeinclude sets the project up",
                got: "the question"
            )
            let workspace = try s.found(project.workspaces.first, "a workspace", got: "none")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("vendor/lib/a.php", in: workspace.path),
                "<?php // lib\n",
                "its vendor/lib/a.php"
            )
            claude = try s.runningClaude(in: project)
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        let pane = try s.found(claude, "the workspace's claude pane")

        try await s.prepare("The workspace's own vendor/ gets a file main does not have") {
            try s.disk.write("only here\n", to: "vendor/workspace-only.txt", in: workspace.path)
            try s.disk.write("echo workspace\n", to: ".drakkar/serve.sh", in: workspace.path)
        }

        var copy: URL?
        try await s.step("That claude starts a subagent with isolation: worktree: Claude Code runs worktree-create") {
            copy = try await runCreateHook(for: pane, in: workspace.path, s: s)
        } expect: {
            let copy = try s.found(copy, "the copy's path")
            try s.requireInsideRoot(copy, "the copy")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("vendor/lib/a.php", in: copy),
                "<?php // lib\n",
                "the copy's vendor/lib/a.php"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("vendor/workspace-only.txt", in: copy),
                "only here\n",
                "the copy's vendor/workspace-only.txt, from the workspace it was made from"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(".claude/settings.local.json", in: copy),
                settings,
                "the copy's .claude/settings.local.json"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(".drakkar/serve.sh", in: copy),
                "echo workspace\n",
                "the copy's .drakkar/serve.sh, from the workspace it was made from"
            )
            let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
            let marker = WorktreeMarkerStore.read(gitdir: URL(filePath: gitDir, directoryHint: .isDirectory))
            try s.check(marker?.createdBy == .subagent, "a subagent's marker", got: "\(String(describing: marker))")
            try s.check(marker?.ports == nil, "no ports of its own", got: "\(String(describing: marker?.ports))")
            let status = try await s.disk.git(["status", "--porcelain"], in: copy)
            try s.check(status.isEmpty, "nothing untracked in git's eyes", got: status)
        }
    }

    /// Runs the app's `worktree-create` with the environment of `pane` and the input Claude Code gives it.
    ///
    /// - Returns: The path the hook printed.
    private static func runCreateHook(for pane: PaneModel, in folder: URL, s: ScenarioContext) async throws -> URL {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let script = WorktreeHooks.paths(in: support).create
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": pane.sessionID ?? UUID().uuidString.lowercased(),
            "cwd": folder.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate",
            "name": name,
        ])
        var request = ProcessRequest(
            executable: script.path(percentEncoded: false),
            currentDirectory: folder,
            environment: environment,
            input: input,
            timeout: .seconds(120)
        )
        // Only the pane's own: a Drakkar the scenarios run from may have put its variables in the app's.
        request.removedEnvironment = Set(
            ProcessInfo.processInfo.environment.keys.filter {
                ($0.hasPrefix("DRAKKAR_") || $0 == "PORT") && environment[$0] == nil
            }
        )
        let result = try await SystemProcessRunner().run(request)
        let output = String(bytes: result.stdout, encoding: .utf8) ?? ""
        try s.check(
            result.status == 0,
            "worktree-create to succeed",
            got: "status \(result.status): \(String(bytes: result.stderr, encoding: .utf8) ?? "")"
        )
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}
