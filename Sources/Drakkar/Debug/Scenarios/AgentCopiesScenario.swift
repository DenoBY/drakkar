#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A subagent's copy shows under YOUR BRANCH as `⑂ 1 agent worktree`; its finish rings nothing, its main
/// agent tells it; Delete… asks and moves it to the trash.
///
/// A copy links main's agent files git ignores: its subagent's edits of them are main's at once, and the
/// copy goes when its subagent stops. A copy whose `Agent` call was declined works until the main agent's
/// Stop shows its subagent never started, then goes empty. A process a stopped subagent left in its copy keeps
/// it working until the user kills it; then the clean copy goes by itself. A `claude -w` copy, with no subagent, works
/// while its claude lives and goes, clean, when the user closes that claude's tab, which sends no
/// `SessionEnd`. A copy whose branch git merges into main from a terminal has nothing to merge once the app sees
/// main move; one still on the branch the hook made goes by itself then, after its subagent stopped
/// unmerged, without Clean up, and so does one whose subagent renamed that branch (`git branch -m`), its
/// row naming the new branch; a clean one on a branch of its own stays until Clean up, which asks first. A
/// copy the hook added in the agents folder is in no list before its marker is written, never a row of
/// WORKSPACES, and shows under its tab once the marker names it.
///
/// A copy made from a workspace gets the project's copy list from that workspace, without setup, with
/// the workspace's `.drakkar/workspace/` that git does not see, and its `.claude/settings.local.json`, with no
/// `.claude` link git would see under a folder-only `.claude/` pattern: the real
/// `worktree-create` hook runs as Claude Code runs it for a subagent with `isolation: worktree`, the input
/// on stdin and the environment of the workspace's claude pane, and asks the app's hook server at `/copy`.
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
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Subagents.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Subagents.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Owners.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Clean.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Files.swift",
            "Sources/DrakkarModel/Worktrees/AgentCopyState.swift",
            "Sources/DrakkarModel/Agents/AgentWorkFolders.swift",
            "Sources/DrakkarModel/Agents/CommandFolders.swift",
            "Sources/DrakkarState/Project/Worktrees/",
            "Sources/DrakkarState/Review/ProjectStore+ReviewTargets.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarUI/Review/ReviewTargetMenu.swift",
            "Sources/DrakkarHost/Workspaces/AgentCopyFiller.swift",
            "Sources/DrakkarHost/Workspaces/AgentFileLinks+Run.swift",
            "Sources/DrakkarModel/Worktrees/WorktreeClassifier.swift",
            "Sources/DrakkarUI/Workspaces/CleanCopiesDialog.swift",
            "Sources/DrakkarUI/Components/KeyHintLine.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "A subagent's copy shows as ⑂ 1 agent worktree under YOUR BRANCH, working while its subagent runs; "
            + "its finish rings nothing; Delete… asks, ⌘↵ moves it to the trash; "
            + "a copy's edits of agent files land in main through its links and the copy goes at its stop; "
            + "a declined call's empty copy stops working and goes at the main agent's Stop; a process a stopped "
            + "subagent left in its copy keeps it working until killed, then the clean copy goes by itself; "
            + "a claude -w copy works "
            + "while its claude lives and goes when ⌘W closes that claude's tab; a copy whose branch git "
            + "merges into main from a terminal has nothing to merge, and one on the hook's branch goes by "
            + "itself once main fast-forwards to it after its subagent stopped, as does one whose subagent "
            + "renamed that branch, its row naming the new one; Clean up asks Delete 1 clean agent worktree? under "
            + "⌘↵ delete · Esc cancel and ⌘↵ takes the merged copy; a copy made by the real "
            + "worktree-create hook from a workspace's claude gets vendor/ and .claude/settings.local.json of "
            + ".worktreeinclude and the .drakkar/workspace/ scripts git does not see from that workspace, without setup, and "
            + "no .claude link under a folder-only .claude/ pattern; a copy in the agents folder is in no list "
            + "before its marker, never in WORKSPACES, and shows under its tab once the marker lands"
    ) { s in
        let (repo, copy) = try await s.prepare(
            "Make shop with a .drakkar/workspace/ script and a subagent's copy with a commit of its own"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            // Before the project opens: opening it keeps `.drakkar/workspace/` out of git.
            try s.disk.write("echo main\n", to: ".drakkar/workspace/serve.sh", in: repo)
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
        try await s.prepare(
            "That claude resumes the session that made \(name) and runs its subagent: SessionStart, a prompt, "
                + "SubagentStart"
        ) {
            s.app.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID, source: "resume")
            )
            s.app.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: agentID)
            )
        }
        try await s.step("Look at ⑂ 1 agent worktree while the subagent runs") {
        } expect: {
            let row = try s.ui.sidebarButton("1 agent worktree", in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityLabel(), "1 agent worktree", "the row")
        }
        await s.shot("working", of: window)

        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
        }
        try await s.prepare("The subagent stops (SubagentStop)") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: agentID)
            )
        }
        try await s.step("Look at ⑂ 1 agent worktree once the subagent stopped") {
        } expect: {
            let row = try s.ui.sidebarButton("1 agent worktree", in: window)
            // Its commit is not in main: the copy stays, as unmerged work.
            try ScenarioCheckFailure.requireEqual(row.accessibilityLabel(), "1 agent worktree", "the row")
            try s.check(s.disk.exists(copy), "the copy kept", got: "removed")
            // A copy's finish is no event of its own: its main agent's status tells it.
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }

        try await s.step("Click ⑂ 1 agent worktree") {
            try s.user.press(try s.ui.sidebarButton("1 agent worktree", in: window))
        } expect: {
            try requireHint("Holds work not merged into main", on: name, in: window, s: s)
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }
        await s.shot("copies", of: window)

        try await s.step("Click \(name)") {
            try s.user.press(try s.ui.sidebarButton(name, in: window))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            _ = try s.ui.reviewTargetChip(in: window)
            try s.check((try? s.ui.finishButton(in: window)) == nil, "no last line without notes", got: "a last line")
            try AgentStatusScenario.requireRings(0, in: window, s: s)
        }
        await s.shot("line-agent-copy", of: window)

        try await s.step("Click the Review target chip") {
            try s.user.press(try s.ui.reviewTargetChip(in: window))
        } expect: {
            // The copy's row under main reads as in the sidebar: its name, then its counts and state.
            let labels = s.ui.reviewTargets(in: window).compactMap { $0.accessibilityLabel() }
            // Clean with its one tab, main has nothing to say after its name.
            try s.check(labels.first == "main", "main first", got: "\(labels)")
            let row = s.ui.reviewTargets(in: window).first { $0.accessibilityLabel()?.hasPrefix("\(name), ") == true }
            let copyRow = try s.found(row, "the row of \(name) under main")
            let label = copyRow.accessibilityLabel() ?? ""
            try s.check(label.hasSuffix("idle") && label.contains("+"), "“\(name), +N  idle”", got: label)
            try ScenarioCheckFailure.requireEqual(copyRow.frame.height, Metrics.subRowHeight, "the copy row's height")
        }
        await s.shot("review-targets", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.reviewTargets(in: window).isEmpty, "the list of targets closed", got: "still open")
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
            _ = try s.ui.label("⌘↵ delete · Esc cancel", in: window, inside: dialog)
        }
        await s.shot("delete", of: window)

        let commonDir = try await s.disk.commonDir(of: repo)
        try await s.step("Press ⌘↵ to delete", within: .seconds(30)) {
            try s.user.press("\r", .command, in: window)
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

        try await agentFilesThroughLinks(repo: repo, window: window, project: project, pane: pane, s: s)
        try await declinedCall(repo: repo, window: window, project: project, pane: pane, s: s)
        try await strayProcess(repo: repo, window: window, project: project, pane: pane, s: s)
        try await closedWithItsTab(repo: repo, window: window, project: project, other: pane, s: s)
        let merged = try await mergedFromTerminal(repo: repo, window: window, project: project, pane: pane, s: s)
        try await goneOnceMerged(repo: repo, window: window, project: project, pane: pane, s: s)
        try await goneOnceRenamedMerged(repo: repo, window: window, project: project, pane: pane, s: s)
        try await cleanUp(merged, window: window, s: s)
        try await addedByCommand(repo: repo, window: window, project: project, pane: pane, s: s)
        try await filesFromWorkspace(repo: repo, window: window, project: project, s: s)
        try await beforeItsMarker(repo: repo, project: project, pane: pane, s: s)
    }

    private static func requireHint(_ hint: String, on name: String, in window: NSWindow, s: ScenarioContext) throws {
        try s.ui.statusDot(hint, in: window, inside: try s.ui.sidebarButton(name, in: window))
    }

    // MARK: - Before its marker

    static let earlyName = "agent-a5e5e5e"

    /// `worktree-create` adds the copy before it writes the marker: in between the copy in the agents folder is
    /// in no list, not a workspace and no agent worktree yet; the marker then puts it under the tab whose claude
    /// asked for it.
    private static func beforeItsMarker(
        repo: URL,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let name = earlyName
        let copy = try await s.prepare("worktree-create adds \(name) in main's agents folder, not yet its marker") {
            let environment = try s.found(pane.command?.environment, "the claude pane's environment")
            let folder = try s.found(
                environment[WorkspaceEnvironment.agentWorktrees],
                "\(WorkspaceEnvironment.agentWorktrees) of main's claude pane"
            )
            let copy = URL(filePath: folder, directoryHint: .isDirectory)
                .appending(path: name, directoryHint: .isDirectory)
            try s.requireInsideRoot(copy, "the copy")
            _ = try await s.disk.git(
                ["worktree", "add", "-q", "-b", "drakkar/\(name)", copy.path(percentEncoded: false), "HEAD"],
                in: repo
            )
            // Work of its own: no removal takes it while the scenario looks.
            try await s.disk.commit("Add the early cart", writing: ["early.txt": "early\n"], in: copy)
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at the sidebar while \(name) has no marker") {
        } expect: {
            try requireNotWorkspace(copy, project: project, s: s)
            let copies = project.agentWorktrees(of: project.main)
            try s.check(
                !copies.contains { same($0.path, copy) },
                "\(name) not among main's agent worktrees until its marker names its tab",
                got: "\(copies.map(\.path.lastPathComponent))"
            )
        }

        try await s.prepare("worktree-create writes the marker of \(name) for the claude pane") {
            let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
            let marker = DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: repo.path(percentEncoded: false),
                name: name,
                branch: "drakkar/\(name)",
                base: try await s.disk.hash(of: "HEAD~1", in: copy),
                parent: repo.path(percentEncoded: false),
                createdBy: .subagent,
                agentName: name,
                sessionID: session,
                paneID: pane.agentID
            )
            try marker.encoded().write(to: URL(filePath: gitDir).appending(path: DrakkarWorktreeMarker.fileName))
            await project.refreshGit()
        }

        try await s.step("Look at the sidebar once \(name) has its marker") {
        } expect: {
            try requireNotWorkspace(copy, project: project, s: s)
            let copies = project.agentWorktrees(of: project.main)
            let model = try s.found(copies.first { same($0.path, copy) }, "\(name) among main's agent worktrees")
            let owner = project.agentCopies.ownerTab(of: model)
            try s.check(
                owner?.orderedPanes.contains { $0.agentID == pane.agentID } == true,
                "the tab of the claude that asked for it",
                got: owner.map { "\($0.orderedPanes.map(\.agentID))" } ?? "no tab"
            )
        }
    }

    /// Checks that `copy` is in neither the workspaces nor the external worktrees of WORKSPACES.
    private static func requireNotWorkspace(_ copy: URL, project: ProjectStore, s: ScenarioContext) throws {
        let shown = (project.workspaces + project.externalWorktrees).map(\.path)
        try s.check(
            !shown.contains { same($0, copy) },
            "\(copy.lastPathComponent) not in WORKSPACES",
            got: "\(shown.map(\.lastPathComponent))"
        )
    }

    // MARK: - Agent files through links

    static let agentFilesName = "agent-a19"
    static let skill = ".claude/skills/build/SKILL.md"

    /// A copy links main's agent files git ignores: its subagent's edits of them are main's at once, hold
    /// no work of the copy's, and the copy goes when its subagent stops.
    private static func agentFilesThroughLinks(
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
            // Without the folder-only slash: the pattern hides the copy's .claude link from git too.
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": "CLAUDE.md\n.claude\n"], in: repo)
            try FileManager.default.createDirectory(
                at: repo.appending(path: skill).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try s.disk.write("# Shop\n", to: "CLAUDE.md", in: repo)
            try s.disk.write("Build it.\n", to: skill, in: repo)
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a19")
            )
            let copy = try await makeHookCopy(name, of: repo, agentID: pane.agentID, s: s)
            try s.disk.write("# Shop\n\nRun the tests.\n", to: "CLAUDE.md", in: copy)
            try s.disk.write("Build it twice.\n", to: skill, in: copy)
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(name) under ⑂ 1 agent worktree while its subagent runs") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(name, in: window))
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read("CLAUDE.md", in: repo),
                "# Shop\n\nRun the tests.\n",
                "main's CLAUDE.md, edited through the copy's link"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: repo), "Build it twice.\n", "main's skill")
            let status = try await s.disk.git(["status", "--porcelain"], in: copy)
            try s.check(status.isEmpty, "the links out of git's sight", got: status)
        }

        try await s.prepare("The subagent stops (SubagentStop)") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a19")
            )
        }

        try await s.step("Look at the sidebar once a19 stopped", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the copy gone: its agent files hold no work of its own", got: "kept")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
            // Its links went with it, not what they point to.
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: repo), "Build it twice.\n", "main's skill")
        }
        await s.shot("agent-files-linked", of: window)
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
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(declinedName, in: window))
        }

        try await s.prepare("The main agent's turn ends: Stop with no background subagent in flight") {
            s.app.store.handle(
                ClaudeHookEvent(name: .stop, sessionID: session, agentID: pane.agentID, backgroundAgents: [])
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

    // MARK: - Stray process

    static let strayName = "agent-a22"

    /// A process the subagent left in its copy keeps it `working` after the subagent stopped; once the
    /// user kills it, the row stops working by itself, without opening again, and the clean copy goes.
    private static func strayProcess(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let (copy, stray) = try await s.prepare(
            "Subagent a22 leaves a sleep running in its copy \(strayName), then stops (SubagentStop)"
        ) {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a22")
            )
            let copy = try await makeHookCopy(strayName, of: repo, agentID: pane.agentID, s: s)
            let stray = try await startStray(in: copy, s: s)
            await project.refreshGit()
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a22")
            )
            return (copy, stray)
        }

        try await s.step("Look at \(strayName) under ⑂ 1 agent worktree") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(strayName, in: window))
            try s.check(!project.agentCopies.checksRemovals, "the check of its stop done", got: "still checking")
            try s.check(s.disk.exists(copy), "the copy kept while the sleep runs in it", got: "removed")
        }

        try await s.prepare("The user kills the sleep in a terminal") {
            try s.check(kill(stray, SIGKILL) == 0, "the sleep killed", got: String(cString: strerror(errno)))
        }

        try await s.step("Look at the sidebar once the sleep is gone", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the clean copy gone once nothing works in it", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
        }
    }

    /// Starts `sleep` in `folder` as a process an agent left there, one of the run's ``ScenarioChildren``.
    ///
    /// It is launchd's child, not the app's: what descends from the app keeps no copy busy.
    ///
    /// - Returns: Its pid.
    private static func startStray(in folder: URL, s: ScenarioContext) async throws -> pid_t {
        let pidFile = s.root.url.appending(path: "stray.pid", directoryHint: .notDirectory)
        // The subshell starts the sleep and exits at once, so the sleep's parent is launchd.
        let script = #"cd "$1" && (/bin/sleep 600 </dev/null >/dev/null 2>&1 & echo $! > "$2")"#
        let shell = try ScenarioChildren.shared.start(
            ["/bin/sh", "-c", script, "sh", folder.path(percentEncoded: false), pidFile.path(percentEncoded: false)],
            environment: ["PATH": "/usr/bin:/bin"],
            root: s.root.url
        ) { actions in
            for target in Int32(0)...2 {
                posix_spawn_file_actions_addopen(&actions, target, "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0)
            }
        }
        var stray: pid_t?
        for _ in 0..<500 {
            _ = ScenarioChildren.shared.reap(shell)
            let text = (try? String(contentsOf: pidFile, encoding: .utf8)) ?? ""
            if let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                // Listed at once, so it ends with the run even if it never leaves the shell.
                if stray == nil { ScenarioChildren.shared.adopt(pid, program: "/bin/sleep", root: s.root.url) }
                stray = pid
                if parent(of: pid) == 1 { return pid }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ScenarioCheckFailure(
            expected: "a sleep whose parent is launchd",
            actual: stray.map { "pid \($0) with parent \(parent(of: $0).map(String.init) ?? "none")" } ?? "no pid"
        )
    }

    /// The parent of process `pid`; `nil` when it is gone.
    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }

    // MARK: - claude -w copy

    static let ownCopyName = "login-redirect"

    /// A `claude -w` copy goes, clean, when the user closes its claude's tab.
    ///
    /// It has no subagent: its own session works in it, while that claude lives. Closing the tab sends no
    /// `SessionEnd`.
    private static func closedWithItsTab(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        other: PaneModel,
        s: ScenarioContext
    ) async throws {
        var opened: (tab: TabModel, pane: PaneModel)?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.check(pane !== other, "a new claude in front", got: "the earlier one")
            opened = (try s.found(project.activeTab, "the new tab"), pane)
        }
        let (tab, pane) = try s.found(opened, "the new claude tab")

        let copy = try await s.prepare("That claude starts and runs claude -w \(ownCopyName): worktree-create") {
            let own = try s.found(pane.sessionID, "the session Drakkar started that claude with")
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: own, agentID: pane.agentID))
            let copy = try await makeHookCopy(ownCopyName, of: repo, agentID: pane.agentID, session: own, s: s)
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(ownCopyName) under ⑂ 1 agent worktree while its claude lives") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(ownCopyName, in: window))
            try s.check(s.disk.exists(copy), "the copy kept", got: "removed")
        }
        await s.shot("claude-w-working", of: window)

        try await s.step("Press ⌘W (close the claude's tab)", within: .seconds(30)) {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(project.dialog == nil, "no question: claude waits", got: "\(project.dialog as Any)")
            try s.check(!project.openTabs.contains { $0 === tab }, "the tab closed", got: "still open")
            try s.check(!s.disk.exists(copy), "the clean copy gone with its claude", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
        }
    }

    // MARK: - Merged from a terminal

    static let mergedName = "agent-a21"

    private static func mergedFromTerminal(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws -> URL {
        // A branch of its own: the automatic removal takes only a copy on the marker's, and this one
        // must stay once it holds nothing main lacks. Its row then reads the branch.
        let branch = "mine-\(mergedName)"
        let copy = try await s.prepare("Subagent a21 commits in its copy, on \(branch)") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a21")
            )
            let copy = try await makeHookCopy(mergedName, of: repo, agentID: pane.agentID, s: s)
            _ = try await s.disk.git(["switch", "--quiet", "-c", branch], in: copy)
            try await s.disk.commit("Add the invoice", writing: ["invoice.txt": "invoice\n"], in: copy)
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a21")
            )
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(branch) under ⑂ 1 agent worktree") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try requireHint("Holds work not merged into main", on: branch, in: window, s: s)
        }

        try await s.prepare("git in a terminal merges \(branch) into main") {
            _ = try await s.disk.git(["merge", "--no-ff", "--quiet", "--no-edit", branch], in: repo)
        }

        try await s.step("Look at \(branch) once main has its commit", within: .seconds(30)) {
        } expect: {
            try requireHint("Nothing to merge", on: branch, in: window, s: s)
            try s.check(s.disk.exists(copy), "the copy kept: it is on a branch of its own", got: "removed")
        }
        await s.shot("merged-from-terminal", of: window)
        return copy
    }

    static let goneName = "agent-a22"

    /// A copy on the branch the hook made, whose subagent stopped with a commit main lacks: once git in a
    /// terminal takes that commit into main, the copy goes by itself, without Clean up.
    private static func goneOnceMerged(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let copy = try await s.prepare("Subagent a22 commits in its copy and stops") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a22")
            )
            let copy = try await makeHookCopy(goneName, of: repo, agentID: pane.agentID, s: s)
            try await s.disk.commit("Add the receipt", writing: ["receipt.txt": "receipt\n"], in: copy)
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a22")
            )
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(goneName) under ⑂ 2 agent worktrees") {
            let group = try s.ui.sidebarButton("2 agent worktrees", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try requireHint("Holds work not merged into main", on: goneName, in: window, s: s)
        }

        try await s.prepare("git in a terminal fast-forwards main to \(goneName)'s branch") {
            _ = try await s.disk.git(["merge", "--ff-only", "--quiet", "drakkar/\(goneName)"], in: repo)
        }

        try await s.step("Look at the sidebar once main has its commit", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the copy gone by itself", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton(goneName, in: window)) == nil,
                "no \(goneName) row",
                got: "the row"
            )
            _ = try s.ui.sidebarButton("1 agent worktree", in: window)
        }
        await s.shot("gone-once-merged", of: window)
    }

    static let renamedName = "agent-a23"
    static let renamedBranch = "perf/totals"

    /// A copy whose subagent renamed the hook's branch with `git branch -m`: the row names the new branch,
    /// and once git in a terminal takes its commit into main the copy goes by itself with that branch.
    private static func goneOnceRenamedMerged(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        let copy = try await s.prepare("Subagent a23 renames its branch to \(renamedBranch), commits and stops") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: "a23")
            )
            let copy = try await makeHookCopy(renamedName, of: repo, agentID: pane.agentID, s: s)
            _ = try await s.disk.git(["branch", "-m", renamedBranch], in: copy)
            try await s.disk.commit("Add the totals", writing: ["totals.txt": "totals\n"], in: copy)
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: "a23")
            )
            await project.refreshGit()
            return copy
        }

        try await s.step("Look at \(renamedBranch) under ⑂ 2 agent worktrees") {
            let group = try s.ui.sidebarButton("2 agent worktrees", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try requireHint("Holds work not merged into main", on: renamedBranch, in: window, s: s)
        }

        try await s.prepare("git in a terminal fast-forwards main to \(renamedBranch)") {
            _ = try await s.disk.git(["merge", "--ff-only", "--quiet", renamedBranch], in: repo)
        }

        try await s.step("Look at the sidebar once main has the renamed branch's commit", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the copy gone by itself", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton(renamedBranch, in: window)) == nil,
                "no \(renamedBranch) row",
                got: "the row"
            )
            let branches = try await s.disk.git(["branch", "--list", renamedBranch], in: repo)
            try s.check(branches.isEmpty, "\(renamedBranch) deleted with the copy", got: branches)
            _ = try s.ui.sidebarButton("1 agent worktree", in: window)
        }
        await s.shot("gone-once-renamed-merged", of: window)
    }

    // MARK: - Clean up

    /// Clean up on `⑂ 1 agent worktree` asks before it takes the copy git merged into main from a terminal,
    /// which stayed `clean` on a branch of its own; the deletion confirms on ⌘↵ only.
    private static func cleanUp(_ copy: URL, window: NSWindow, s: ScenarioContext) async throws {
        let question = "Delete 1 clean agent worktree?"
        try await s.step("Look at ⑂ 1 agent worktree with its clean copy") {
        } expect: {
            try s.check(s.disk.exists(copy), "\(mergedName) still there", got: "removed")
            _ = try s.ui.button("Clean up", in: window, inside: try s.ui.sidebarButton("1 agent worktree", in: window))
        }

        try await s.step("Click Clean up") {
            let group = try s.ui.sidebarButton("1 agent worktree", in: window)
            try s.user.press(try s.ui.button("Clean up", in: window, inside: group))
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            let run = try s.ui.button("Delete 1", in: window, inside: dialog)
            try s.check(run.isEnabled, "Delete 1 enabled", got: "disabled")
            _ = try s.ui.label("⌘↵ delete · Esc cancel", in: window, inside: dialog)
        }
        await s.shot("clean-up", of: window)

        try await s.step("Press ⌘↵ to delete", within: .seconds(30)) {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(copy), "\(mergedName)'s folder gone", got: "it is still there")
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
        }
    }

    // MARK: - Added by the agent's own command

    static let commandName = "feature/refund-form"
    private static let leftName = "fix/receipt-totals"
    private static let emptyName = "docs/refund-notes"

    private static func addedByCommand(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        pane: PaneModel,
        s: ScenarioContext
    ) async throws {
        func folder(_ branch: String) -> URL {
            s.root.url.appending(path: "shop-" + (branch.split(separator: "/").last ?? ""), directoryHint: .isDirectory)
        }
        let copy = folder(commandName)
        let all = [commandName, leftName, emptyName]
        func tell(
            _ name: ClaudeHookEvent.Name,
            _ tool: String? = nil,
            _ input: ClaudeHookEvent.ToolInput? = nil,
            by subagent: String? = "a25"
        ) {
            s.app.store.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: session,
                    agentID: pane.agentID,
                    subagentID: subagent,
                    toolName: tool,
                    toolInput: input
                )
            )
        }
        try await s.prepare("The agent adds three worktrees with git worktree add, two with work, and works on") {
            let adds = all.map { "git worktree add -b \($0) \(folder($0).path(percentEncoded: false))" }
            let add = ClaudeHookEvent.ToolInput(command: adds.joined(separator: " && "))
            tell(.preToolUse, "Bash", add, by: nil)
            for branch in all {
                let path = folder(branch).path(percentEncoded: false)
                _ = try await s.disk.git(["worktree", "add", "--quiet", "-b", branch, path], in: repo)
            }
            tell(.postToolUse, "Bash", add, by: nil)
            let receipt = (1...12).map { "receipt \($0)" }.joined(separator: "\n") + "\n"
            try await s.disk.commit("Add the receipts", writing: ["receipts.txt": receipt], in: folder(leftName))
            try await s.disk.commit("Start the form", writing: ["refund.txt": "name\nsum\n"], in: copy)
        }
        try await s.prepare("Its subagent a24 edits a file in \(commandName) and stops, the agent's turn goes on") {
            tell(.subagentStart, by: "a24")
            let file = copy.appending(path: "refund.txt").path(percentEncoded: false)
            tell(.postToolUse, "Edit", .init(filePath: file), by: "a24")
            tell(.subagentStop, by: "a24")
            await project.refreshGit()
        }
        try await s.step("Look at the 3 agent worktrees once the subagent stopped and the agent works on") {
            let group = try s.ui.sidebarButton("3 agent worktrees", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try requireHint("Holds work not merged into main", on: commandName, in: window, s: s)
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(emptyName, in: window))
        }
        try await s.prepare("The agent's turn ends") { tell(.stop, by: nil) }
        try await s.prepare("Its subagent a25 edits a file in \(commandName) and goes on") {
            tell(.subagentStart)
            let file = copy.appending(path: "refund.txt")
            try Data("name\namount\nreason\n".utf8).write(to: file)
            tell(.postToolUse, "Write", .init(filePath: file.path(percentEncoded: false)))
            await project.refreshGit()
        }
        try await s.step("Look at \(commandName) under ⑂ 3 agent worktrees while the subagent works there") {
            let group = try s.ui.sidebarButton("3 agent worktrees", in: window)
            if !group.isAccessibilityExpanded() { try s.user.press(group) }
        } expect: {
            try s.ui.statusDot("working", in: window, inside: try s.ui.sidebarButton(commandName, in: window))
            for other in [leftName, emptyName] {
                let row = try s.ui.sidebarButton(other, in: window)
                let isWorking = (try? s.ui.statusDot("working", in: window, inside: row)) != nil
                try s.check(!isWorking, "\(other) not working", got: "working")
            }
        }
        await s.shot("by-command-working", of: window)

        try await s.prepare("Subagent a25 stops") { tell(.subagentStop) }
        try await s.step("Look at \(commandName) once its subagent stopped") {
        } expect: {
            try requireHint("Holds work not merged into main", on: commandName, in: window, s: s)
            try s.check(s.disk.exists(copy), "the copy kept", got: "removed")
        }
        await s.shot("by-command-stopped", of: window)

        try await s.prepare("git in a terminal removes the three worktrees") {
            for branch in all {
                let path = folder(branch).path(percentEncoded: false)
                _ = try await s.disk.git(["worktree", "remove", "--force", path], in: repo)
            }
            await project.refreshGit()
        }
    }

    // MARK: - Files from the workspace

    static let workspaceCopyName = "agent-c0ffee12"
    /// Names the files new workspaces and agent copies get; git ignores them.
    static let include = "vendor/\n.claude/settings.local.json\n"
    static let settings = "{\"permissions\": {\"allow\": [\"Bash(swift build)\"]}}\n"

    /// A copy made from a workspace's claude gets the copy list and `.drakkar/workspace/` of that workspace.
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
                // `.claude/` matches folders only, so the copy gets no .claude link, which git would see.
                writing: [
                    ".gitignore": "CLAUDE.md\n.claude/\n" + include, ClaudeAgent.copyListFile: include,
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
            try s.disk.write("echo workspace\n", to: ".drakkar/workspace/serve.sh", in: workspace.path)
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
            let link = try? FileManager.default.destinationOfSymbolicLink(
                atPath: copy.appending(path: ".claude", directoryHint: .notDirectory).path(percentEncoded: false)
            )
            try s.check(link == nil, "a .claude folder of the copy's own, not a link", got: link ?? "")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(".claude/settings.local.json", in: copy),
                settings,
                "the copy's .claude/settings.local.json"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(".drakkar/workspace/serve.sh", in: copy),
                "echo workspace\n",
                "the copy's .drakkar/workspace/serve.sh, from the workspace it was made from"
            )
            let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
            let gitFolder = URL(filePath: gitDir, directoryHint: .isDirectory)
            let marker = WorktreeMarkers.read(gitdir: gitFolder, log: .silent)
            try s.check(marker?.createdBy == .subagent, "a subagent's marker", got: "\(String(describing: marker))")
            try s.check(marker?.ports == nil, "no ports of its own", got: "\(String(describing: marker?.ports))")
            let status = try await s.disk.git(["status", "--porcelain"], in: copy)
            try s.check(status.isEmpty, "nothing untracked in git's eyes", got: status)
        }
    }

    /// Runs the app's `worktree-create` with the environment of `pane` and the input Claude Code gives it:
    /// `session` and the `name` of the copy, in `folder`.
    static func runWorktreeCreate(
        for pane: PaneModel,
        in folder: URL,
        session: String,
        name: String,
        s: ScenarioContext
    ) async throws -> ProcessResult {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": session, "cwd": folder.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        var request = ProcessRequest(
            executable: WorktreeHooks.paths(in: support.url).create.path(percentEncoded: false),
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
        return try await SystemProcessRunner().run(request)
    }

    /// Runs the app's `worktree-create` as a subagent of `pane` would.
    ///
    /// - Returns: The path the hook printed.
    private static func runCreateHook(for pane: PaneModel, in folder: URL, s: ScenarioContext) async throws -> URL {
        let result = try await runWorktreeCreate(
            for: pane,
            in: folder,
            session: pane.sessionID ?? UUID().uuidString.lowercased(),
            name: workspaceCopyName,
            s: s
        )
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
    /// session in `folder`: in a folder of the scenario's root, with links to the agent files of `folder`.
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
        if let agentID { environment[DrakkarEnvironment.agentID] = agentID }
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: WorktreeHooks.paths(in: support.url).create.path(percentEncoded: false),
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

    private static func same(_ first: URL, _ second: URL) -> Bool { MultiRepoScenario.same(first, second) }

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
    /// (`1 agent worktree, 1 clean`).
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
#endif
