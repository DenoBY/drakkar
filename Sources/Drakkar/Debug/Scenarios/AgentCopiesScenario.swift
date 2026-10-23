import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A subagent's copy shows under YOUR BRANCH as `⑂ 1 agent worktree`; its finish is ringed until Review
/// shows the copy; Delete… asks and moves it to the trash.
///
/// A copy kept by agent-file edits alone reads `2 agent files`, and its Delete asks for "Delete this
/// work too". A copy whose `Agent` call was declined works until the main agent's Stop shows its
/// subagent never started, then goes empty. A copy whose branch git merges into main from a terminal
/// reads `clean` once the app sees main move.
///
/// A copy made from a workspace gets the project's copy list from that workspace, without setup, with
/// the workspace's `.drakkar/` that git does not see: the real `worktree-create` hook runs as Claude Code
/// runs it for a subagent with `isolation: worktree`, the input on stdin and the environment of the
/// workspace's claude pane, and asks the app's hook server at `/copy`.
///
/// The copy is made as Drakkar's `worktree-create` hook makes it (`worktrees.md`): `git worktree add
/// -b drakkar/<name> <main>/.claude/worktrees/<name>` with a subagent marker in its gitdir.
///
/// The copy holds a commit its parent lacks: a clean subagent copy is removed by itself when the
/// project loads.
enum AgentCopiesScenario {
    static let name = "agent-a1b2c3d"
    static let branch = "drakkar/\(name)"
    /// The subagent the copy is named after, and the session that asked for it.
    static let agentID = "a1b2c3d"
    static let session = "5d0c2f7e-3b1a-4c9e-8f6d-2a7b9e1c4d30"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Workspaces/AgentWorktreeRows.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Worktrees.swift",
            "Sources/DrakkarState/Agents/ProjectStore+SubagentCopies.swift",
            "Sources/DrakkarState/Agents/ProjectStore+CopyOwners.swift",
            "Sources/DrakkarState/Agents/ProjectStore+CleanCopies.swift",
            "Sources/DrakkarState/Agents/ProjectStore+AgentFiles.swift",
            "Sources/DrakkarState/Project/AgentCopyState.swift",
            "Sources/DrakkarState/Project/ProjectStore+Unseen.swift",
            "Sources/DrakkarState/App/AppStore+Unseen.swift",
            "Sources/DrakkarState/Review/ProjectStore+ReviewTargets.swift",
            "Sources/DrakkarUI/Review/ReviewView.swift",
            "Sources/DrakkarUI/Review/ReviewTargetMenu.swift",
            "Sources/DrakkarState/Agents/AppStore+AgentCopyFiles.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "A subagent's copy shows as ⑂ 1 agent worktree under YOUR BRANCH, working while its subagent runs; "
            + "its finish is ringed until Review shows the copy; Delete… asks and moves it to the trash; "
            + "a copy kept by agent files reads 2 agent files and its Delete needs the tick; a declined call's empty "
            + "copy stops working and goes at the main agent's Stop; a copy whose branch git merges into main from a "
            + "terminal reads clean, not unmerged; a copy made by the real "
            + "worktree-create hook from a workspace's claude gets vendor/ and .claude/settings.local.json of "
            + ".worktreeinclude and the .drakkar/ scripts git does not see from that workspace, without setup"
    ) { s in
        let (repo, copy) = try await s.prepare(
            "Make shop with a .drakkar/ script and a subagent's copy with a commit of its own"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            // Before the project opens: opening it keeps `.drakkar/` out of git.
            try s.disk.write("echo main\n", to: ".drakkar/serve.sh", in: repo)
            let copy = try await makeSubagentCopy(of: repo, s: s)
            return (repo, copy)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Look at the sidebar under YOUR BRANCH") {
        } expect: {
            let copies = project.agentWorktrees(of: project.main)
            try s.check(
                copies.contains { same($0.path, copy) },
                "the copy among the agent copies of your branch",
                got: "\(copies.map(\.path.lastPathComponent))"
            )
            _ = try s.ui.sidebarButton("1 agent worktree", in: window)
        }
        await s.shot("group", of: window)

        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")
        try await s.prepare("That claude runs the subagent of \(name): SessionStart, a prompt, SubagentStart") {
            for event in [HookEvent.Name.sessionStart, .userPromptSubmit] {
                s.app.store.handle(HookEvent(name: event, sessionID: session, agentID: pane.agentID))
            }
            s.app.store.handle(
                HookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: agentID)
            )
        }
        try await s.step("Look at ⑂ 1 agent worktree while the subagent runs") {
        } expect: {
            let row = try s.ui.sidebarButton("1 agent worktree", in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityLabel(), "1 agent worktree, working", "the row")
        }
        await s.shot("working", of: window)

        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = s.app.store.window(of: project)?.id
        }
        try await s.prepare("The subagent stops (SubagentStop)") {
            s.app.store.handle(
                HookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: agentID)
            )
        }
        try await s.step("Look at ⑂ 1 agent worktree once the subagent stopped") {
        } expect: {
            let label = try s.ui.sidebarButton("1 agent worktree", in: window).accessibilityLabel() ?? ""
            // Its commit is not in main: the copy stays, as unmerged work.
            try s.check(label.hasSuffix("unmerged"), "“… unmerged” on the row", got: label)
            try s.check(s.disk.exists(copy), "the copy kept", got: "removed")
            // Not seen yet: the closed group's dot and the project tab's are ringed.
            try AgentStatusScenario.requireRings(2, in: window, s: s)
        }

        try await s.step("Click ⑂ 1 agent worktree") {
            try s.user.press(try s.ui.sidebarButton("1 agent worktree", in: window))
        } expect: {
            _ = try s.ui.sidebarButton(name, in: window)
            // The ring moves to the copy's own row.
            try AgentStatusScenario.requireRings(2, in: window, s: s)
        }
        await s.shot("copies", of: window)

        try await s.step("Click \(name)") {
            try s.user.press(try s.ui.sidebarButton(name, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            try s.check(project.unseenEvent == nil, "the copy seen in Review", got: "still unseen")
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }

        try await s.step("Click the Review target chip") {
            try s.user.press(try s.ui.reviewTargetChip(in: window))
        } expect: {
            // The copy's row under main reads as in the sidebar: its name, then its counts and state.
            let labels = s.ui.reviewTargets(in: window).compactMap { $0.accessibilityLabel() }
            try s.check(labels.first?.hasPrefix("main, ") == true, "main first", got: "\(labels)")
            let row = s.ui.reviewTargets(in: window).first { $0.accessibilityLabel()?.hasPrefix("\(name), ") == true }
            let copyRow = try s.found(row, "the row of \(name) under main")
            let label = copyRow.accessibilityLabel() ?? ""
            try s.check(label.hasSuffix("unmerged") && label.contains("+"), "“\(name), +N  unmerged”", got: label)
            try ScenarioCheckFailure.requireEqual(copyRow.frame.height, Metrics.subRowHeight, "the copy row's height")
        }
        await s.shot("review-targets", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.reviewTargets(in: window).isEmpty, "the list of targets closed", got: "still open")
        }

        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            _ = try s.ui.sidebarButton(name, in: window)
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }

        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try s.ui.sidebarButton(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete…", in: window)
        }

        try await s.step("Click Delete…") {
            try s.user.press(try s.ui.menuItem("Delete…", in: window))
        } expect: {
            // An unmerged branch: the commit is on the copy's branch, which stays, so nothing is
            // LOST WITH IT; the branch goes only with its own tick, off by default.
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            _ = try s.ui.label("not merged · kept", in: window, inside: dialog)
            let branchTick = try s.ui.checkbox("Delete the branch too and lose 1 commit", in: window, inside: dialog)
            try s.check(!branchTick.isOn, "the branch tick off", got: "on")
            try s.check(
                (try? s.ui.checkbox("Delete this work too", in: window, inside: dialog)) == nil,
                "no “Delete this work too”: the commit stays on its branch",
                got: "the tick"
            )
            let run = try s.ui.button("Delete agent worktree", in: window, inside: dialog)
            try s.check(run.isEnabled, "Delete agent worktree enabled", got: "disabled")
        }
        await s.shot("delete", of: window)

        let commonDir = try await s.disk.commonDir(of: repo)
        try await s.step("Confirm the deletion", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            try s.user.press(try s.ui.button("Delete agent worktree", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete agent worktree", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(copy), "the copy's folder gone", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
            try await requireTrashed(copy, repo: repo, commonDir: commonDir, s: s)
        }
        await s.shot("deleted", of: window)

        try await keptByAgentFiles(repo: repo, window: window, project: project, pane: pane, s: s)
        try await declinedCall(repo: repo, window: window, project: project, pane: pane, s: s)
        try await mergedFromTerminal(repo: repo, window: window, project: project, pane: pane, s: s)
        try await filesFromWorkspace(repo: repo, window: window, project: project, s: s)
    }

    // MARK: - Kept by agent files

    static let agentFilesName = "agent-a19"
    static let skill = ".claude/skills/build/SKILL.md"

    /// A copy whose only work is edits of agent files git ignores: its row names them in place of
    /// `unmerged`, and Delete lists them under LOST WITH IT and asks for "Delete this work too".
    private static func keptByAgentFiles(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let name = agentFilesName
        let copy = try await s.prepare(
            "shop keeps CLAUDE.md and .claude out of git; subagent a19 edits both in its copy"
        ) {
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": "CLAUDE.md\n.claude/\n"], in: repo)
            try FileManager.default.createDirectory(
                at: repo.appending(path: skill).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try s.disk.write("# Shop\n", to: "CLAUDE.md", in: repo)
            try s.disk.write("Build it.\n", to: skill, in: repo)
            s.app.store.handle(
                HookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a19")
            )
            let copy = try await makeHookCopy(name, of: repo, agentID: pane.agentID, s: s)
            try s.disk.write("# Shop\n\nRun the tests.\n", to: "CLAUDE.md", in: copy)
            try s.disk.write("Build it twice.\n", to: skill, in: copy)
            s.app.store.handle(
                HookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a19")
            )
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(name) under ⑂ 1 agent worktree") {
            // The row stays open from the first copy; a closed one is opened as the user would.
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            _ = try s.ui.sidebarButton(name, in: window)
            _ = try s.ui.label("2 agent files", in: window)
            try s.check(s.disk.exists(copy), "the copy kept: its agent files hold work", got: "removed")
        }
        await s.shot("agent-files-row", of: window)

        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try s.ui.sidebarButton(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete…", in: window)
        }

        try await s.step("Click Delete…") {
            try s.user.press(try s.ui.menuItem("Delete…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label("2 agent files not carried to main: CLAUDE.md, \(skill)", in: window, inside: dialog)
            _ = try s.ui.button("Review", in: window, inside: dialog)
            let tick = try s.ui.checkbox("Delete this work too", in: window, inside: dialog)
            try s.check(!tick.isOn, "“Delete this work too” off", got: "on")
            let run = try s.ui.button("Delete agent worktree", in: window, inside: dialog)
            try s.check(!run.isEnabled, "Delete agent worktree off until the tick", got: "enabled")
        }
        await s.shot("agent-files-delete", of: window)

        try await s.step("Tick Delete this work too") {
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            let run = try s.ui.button("Delete agent worktree", in: window, inside: dialog)
            try s.check(run.isEnabled, "Delete agent worktree enabled", got: "disabled")
        }

        try await s.step("Confirm the deletion", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete agent worktree", in: window)
            try s.user.press(try s.ui.button("Delete agent worktree", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete agent worktree", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(copy), "the copy's folder gone", got: "it is still there")
            // Not carried: main keeps its own agent files.
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("CLAUDE.md", in: repo),
                "# Shop\n",
                "main's CLAUDE.md"
            )
        }
    }

    // MARK: - Declined call

    static let declinedName = "agent-a20"

    /// A copy whose `Agent` call the user declined: the hook made it, its subagent never starts.
    private static func declinedCall(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let copy = try await s.prepare("worktree-create makes \(declinedName); the user declines its Agent call") {
            let copy = try await makeHookCopy(declinedName, of: repo, agentID: pane.agentID, s: s)
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(declinedName) under ⑂ 1 agent worktree while the call waits") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            _ = try s.ui.label("working", in: window, inside: try s.ui.sidebarButton(declinedName, in: window))
        }

        try await s.prepare("The main agent's turn ends: Stop with no background subagent in flight") {
            s.app.store.handle(
                HookEvent(name: .stop, sessionID: session, agentID: pane.agentID, backgroundAgents: [])
            )
        }

        try await s.step("Look at the sidebar once the turn ended", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the empty copy gone", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
        }
    }

    // MARK: - Merged from a terminal

    static let mergedName = "agent-a21"

    /// A copy whose branch git merges into main from a terminal: its row reads `unmerged`, then `clean`
    /// once the app sees main move, without a refresh asked for.
    private static func mergedFromTerminal(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        // A branch of its own: the automatic removal takes only a copy on the marker's, and this one
        // must stay once it holds nothing main lacks. Its row then reads the branch.
        let branch = "mine-\(mergedName)"
        let copy = try await s.prepare("Subagent a21 commits in its copy, on \(branch)") {
            s.app.store.handle(
                HookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a21")
            )
            let copy = try await makeHookCopy(mergedName, of: repo, agentID: pane.agentID, s: s)
            _ = try await s.disk.git(["switch", "--quiet", "-c", branch], in: copy)
            try await s.disk.commit("Add the invoice", writing: ["invoice.txt": "invoice\n"], in: copy)
            s.app.store.handle(
                HookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a21")
            )
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(branch) under ⑂ 1 agent worktree") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            _ = try s.ui.label("unmerged", in: window, inside: try s.ui.sidebarButton(branch, in: window))
        }

        try await s.prepare("git in a terminal merges \(branch) into main") {
            _ = try await s.disk.git(["merge", "--no-ff", "--quiet", "--no-edit", branch], in: repo)
        }

        try await s.step("Look at \(branch) once main has its commit", within: .seconds(30)) {
        } expect: {
            let row = try s.ui.sidebarButton(branch, in: window)
            let unmerged = s.ui.labels("unmerged", in: window).filter { $0.isDescendant(of: row) }
            try s.check(unmerged.isEmpty, "no “unmerged” on the row", got: "“unmerged”")
            _ = try s.ui.label("clean", in: window, inside: row)
            try s.check(s.disk.exists(copy), "the copy kept: it is on a branch of its own", got: "removed")
        }
        await s.shot("merged-from-terminal", of: window)
    }

    // MARK: - Files from the workspace

    static let workspaceCopyName = "agent-c0ffee12"
    /// Names the files new workspaces and agent copies get; git ignores them.
    static let include = "vendor/\n.claude/settings.local.json\n"
    static let settings = "{\"permissions\": {\"allow\": [\"Bash(swift build)\"]}}\n"

    /// A copy made from a workspace's claude gets the copy list and `.drakkar/` of that workspace.
    private static func filesFromWorkspace(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        try await s.prepare("shop's .worktreeinclude names the ignored vendor/ and settings") {
            try await s.disk.commit(
                "Copy dependencies into workspaces",
                // Agent files stay ignored: a workspace gets them, and git must not see them in the copy.
                writing: [
                    ".gitignore": "CLAUDE.md\n.claude/\n" + include, WorkspaceConfig.worktreeIncludePath: include,
                ],
                in: repo
            )
            try s.disk.write("<?php // lib\n", to: "vendor/lib/a.php", in: repo)
            try s.disk.write(settings, to: ".claude/settings.local.json", in: repo)
        }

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
            "name": workspaceCopyName,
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

    /// Makes the copy with Drakkar's `worktree-create` hook, as Claude Code runs it for a subagent of the
    /// session in `folder`: in a folder of the scenario's root, with its own agent files and their snapshot.
    ///
    /// - Parameters:
    ///   - name: The name Claude Code gives the copy.
    ///   - folder: The checkout the session runs in, which the copy is made from.
    ///   - agentID: The claude pane that asks for it; `nil` for a session without a pane in the app.
    ///   - session: The session that asks for it.
    ///   - s: The scenario.
    /// - Returns: The path the hook printed.
    /// - Throws: `ScenarioCheckFailure` when the hook fails or prints a path outside the scenario's root.
    static func makeHookCopy(
        _ name: String,
        of folder: URL,
        agentID: String?,
        session: String = session,
        s: ScenarioContext
    ) async throws -> URL {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let agents = s.root.url.appending(path: "agent-copies", directoryHint: .isDirectory)
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": folder.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        var environment = [WorkspaceEnvironment.agentWorktrees: WorkspaceEnvironment.path(of: agents)]
        if let agentID { environment[ClaudeEnvironment.agentID] = agentID }
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: WorktreeHooks.paths(in: support).create.path(percentEncoded: false),
                environment: environment,
                input: input,
                timeout: .seconds(30)
            )
        )
        guard result.succeeded else {
            throw ScenarioCheckFailure(expected: "worktree-create to make \(name)", actual: result.stderrText)
        }
        let copy = URL(
            filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
        try s.requireInsideRoot(copy, "the copy")
        return copy
    }

    /// Makes the copy as the `worktree-create` hook does, then commits a file in it.
    private static func makeSubagentCopy(of repo: URL, s: ScenarioContext) async throws -> URL {
        let copy = repo.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
        try await s.disk.git(
            ["worktree", "add", "-q", "-b", branch, copy.path(percentEncoded: false), "HEAD"],
            in: repo
        )
        let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
        let base = try await s.disk.hash(in: repo)
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repo.path(percentEncoded: false),
            name: name,
            branch: branch,
            base: base,
            createdBy: .subagent,
            agentName: name,
            sessionID: session
        )
        try marker.encoded().write(to: URL(filePath: gitDir).appending(path: DrakkarWorktreeMarker.fileName))
        try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: copy)
        return copy
    }

    private static func same(_ first: URL, _ second: URL) -> Bool {
        first.standardizedFileURL.resolvingSymlinksInPath().path
            == second.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Checks that the copy went to the trash as Delete does it: git's entry marked trashed and prunable,
    /// the folder in the common dir's trash, the branch kept for the purge.
    private static func requireTrashed(_ copy: URL, repo: URL, commonDir: URL, s: ScenarioContext) async throws {
        let listed = try await s.disk.worktrees(of: repo)
        let entry = listed.first { same($0.path, copy) }
        try s.check(entry?.isPrunable != false, "git's entry gone or prunable", got: "a live entry")
        let entries = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: entries.path(percentEncoded: false))) ?? []
        let marks = ids.map { entries.appending(path: "\($0)/\(TrashedWorktree.markFileName)") }.filter(s.disk.exists)
        try s.check(marks.count == 1, "one entry marked \(TrashedWorktree.markFileName)", got: "\(marks.count)")
        let folder = try s.disk.trashedFolder(marked: marks[0])
        let trash = commonDir.appending(path: TrashedWorktree.commonDirTrashFolder, directoryHint: .isDirectory)
        try s.check(
            s.disk.exists(folder) && same(folder.deletingLastPathComponent().deletingLastPathComponent(), trash)
                && folder.lastPathComponent == name,
            "the folder in \(trash.path(percentEncoded: false))",
            got: folder.path(percentEncoded: false)
        )
        try s.requireInsideRoot(folder, "the trash folder")
        let branches = try await s.disk.branches(of: repo)
        try s.check(branches.contains(branch), "\(branch) kept until the purge", got: branches.joined(separator: ", "))
    }
}

extension UIProbe {
    /// A row of the Workspaces sidebar whose name VoiceOver starts with `label`, such as `1 agent worktree`
    /// (`1 agent worktree, +1 unmerged`).
    ///
    /// Only a row laid out on screen: the sidebar adds a new row at once and places it on the next layout
    /// pass, and a right-click on the row before that lands on whatever is drawn there.
    func sidebarButton(_ label: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let rows = views(in: window).compactMap { $0 as? WorkspacesSidebar }.flatMap(Self.subtree)
            .filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .button && Self.isOnScreen($0) }
        guard
            let row = rows.first(where: {
                $0.accessibilityLabel().map { $0 == label || $0.hasPrefix(label + ", ") } == true
            })
        else {
            throw ScenarioCheckFailure(
                expected: "a sidebar row “\(label)”",
                actual: "rows: \(rows.compactMap { $0.accessibilityLabel() }.joined(separator: " | "))"
            )
        }
        return row
    }
}
