#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace of a folder of several repositories from making to Undo: web's Based on menu picks develop;
/// web's failing hook stops Create with a card that offers the next name; the workspace's claude
/// hears its projects when its session starts; a subagent's worktree copy holds a copy of each project and
/// goes as a whole when the subagent stops; Delete lists every project and one Undo brings all of it back.
///
/// Then the setups (`MultiRepoWorkspaceScenario+Setup.swift`): Workspace settings pick the folder or a
/// project, "Run this setup?" asks once for api and web, and a failed setup holds claude until Retry of its notice.
enum MultiRepoWorkspaceScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "web"]
    static let name = "refunds"
    static let copyName = "agent-a7"
    static let subagent = "a7"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Dialogs/BaseBranchMenu.swift",
            "Sources/DrakkarState/Notices/AppNotices+Setup.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter+Commands.swift",
            "Sources/DrakkarUI/Dialogs/NewGroupWorkspaceDialog.swift",
            "Sources/DrakkarUI/Workspaces/WorkspaceErrorCard.swift",
            "Sources/DrakkarUI/Workspaces/GroupDeleteDialog.swift",
            "Sources/DrakkarHost/Agents/EngineWork.swift",
            "Sources/DrakkarHost/Agents/HostEngine+WorkEntries.swift",
            "Sources/DrakkarState/Review/Groups/ReviewGroupFinish+Delete.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Groups.swift",
            "Sources/DrakkarState/Project/Groups/AppWorkspaceGroups.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Subagents.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Subagents.swift",
            "Sources/DrakkarState/App/TrashKeeper.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Records.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Groups.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups.swift",
            "Sources/DrakkarState/Project/Creation/GroupWorkspaceForm.swift",
            "Sources/DrakkarHost/Claude/AgentFiles/WorktreeHooks.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Groups.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Groups.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Rollback.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+GroupFolders.swift",
            "Sources/DrakkarHost/Workspaces/RootFiles.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceGroup.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceEnvironment.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsSelection.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsView.swift",
            "Sources/DrakkarUI/WorkspaceSettings/RunGroupSetupDialog.swift",
            "Sources/DrakkarUI/WorkspaceSettings/SetupStrip.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Groups.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+GroupApproval.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Run.swift",
            "Sources/DrakkarServices/Worktree/GroupWorktrees.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Scripts.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Ports.swift",
            "Sources/DrakkarHost/Workspaces/PortLedger.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoWorkspaceScenario+Setup.swift",
            "Scripts/fake-claude.sh",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentCopiesScenario.swift",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "A folder of api and web: ⌘N checks both, web's Based on menu lists main from the main folder and "
            + "picks develop; web's failing post-checkout hook stops Create with the card “\(name) not created” "
            + "and no worktree left, its Try again makes the workspace under that name once the hook is gone; its "
            + "claude's SessionStart "
            + "hears both projects; a subagent's copy holds api and web and goes once the subagent stops; Delete "
            + "lists API and WEB, Undo brings it all back; Workspace settings open on \(rootName) with .idea/ and "
            + "notes, its list picks api's; with api and web's committed setups ⌘N's auth asks Run this setup? "
            + "with both, Run runs them (DRAKKAR_PROJECTS, ten ports each) and starts claude in a folder with its "
            + "own .idea/ and notes/; billing's failed web setup shows Setup failed naming web with no claude, "
            + "and a notice Setup failed in billing with Show setup and Retry; Retry passes and starts it"
    ) { s in
        let root = try await s.prepare("Make \(rootName) without git, holding api and web; web has develop") {
            var made: [URL] = []
            for project in projects {
                made.append(try await s.disk.makeGitRepository("\(rootName)/\(project)"))
            }
            let web = try s.found(made.last, "web")
            try await s.disk.git(["checkout", "-q", "-b", "develop"], in: web)
            try await s.disk.commit("Start develop", writing: ["develop.txt": "develop\n"], in: web)
            try await s.disk.git(["checkout", "-q", "main"], in: web)
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open \(rootName) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(
                project.repository.isMultiRepo,
                "\(rootName) read as several repositories",
                got: "\(project.repository)"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)

        try await fillForm(window: window, s: s)
        let workspace = try await createRefused(root: root, project: project, window: window, s: s)
        let pane = try await sessionContext(project: project, workspace: workspace, window: window, s: s)
        try await subagentCopy(project: project, workspace: workspace, pane: pane, window: window, s: s)
        try await deleteAndUndo(project: project, workspace: workspace, window: window, s: s)

        let flag = try await settings(root: root, project: project, window: window, s: s)
        try await runThisSetup(project: project, window: window, s: s)
        try await failedSetup(flag: flag, project: project, window: window, s: s)
    }

    // MARK: - New workspace

    /// ⌘N, api and web checked, web based on develop from its Based on menu, the name typed.
    private static func fillForm(window: NSWindow, s: ScenarioContext) async throws {
        let title = "New workspace"
        try await s.step("Press ⌘N (New workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
        }
        for project in projects {
            try await s.step("Check \(project)") {
                let dialog = try s.ui.requireDialog(title, in: window)
                try s.user.press(try projectRow(project, in: dialog, s: s))
            } expect: {
                let dialog = try s.ui.requireDialog(title, in: window)
                let row = try projectRow(project, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == true, "\(project) checked", got: "not checked")
                _ = try baseSelect(of: project, in: dialog, s: s)
            }
        }
        try await s.step("Click web's Based on") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try baseSelect(of: "web", in: dialog, s: s))
        } expect: {
            _ = try s.ui.menuItem("main", in: window)
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.hasPrefix("main folder · ") },
                "main noted “main folder · <hash>”",
                got: texts.joined(separator: " | ")
            )
            _ = try s.ui.menuItem("develop", in: window)
        }
        await s.shot("base-menu", of: window)
        try await s.step("Click develop") {
            try s.user.press(try s.ui.menuItem("develop", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let select = try baseSelect(of: "web", in: dialog, s: s)
            let texts = UIProbe.subtree(select).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(texts.contains("develop"), "web based on develop", got: texts.joined(separator: " | "))
        }

        try await typeBranchName(name, title: title, in: window, s: s) { dialog in
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.hasPrefix("Each checked project gets a worktree on ") && $0.contains("/\(name) ") },
                "“Each checked project gets a worktree on …/\(name) from its base.”",
                got: texts.joined(separator: " | ")
            )
        }
    }

    /// web's post-checkout hook fails, as a broken one does: git refuses the worktree in web after api's was
    /// made, Drakkar takes api's back and the card offers to try again, as the name is not what failed; without
    /// the hook that makes the workspace under the typed name.
    ///
    /// The form cannot see this coming: a branch made meanwhile it catches itself (`Taken in web`).
    private static func createRefused(
        root: URL,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> WorkspaceModel {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        let hook = try await s.prepare("web gets a post-checkout hook that fails") {
            let hooks = URL(
                filePath: try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-path", "hooks"], in: web)
            )
            try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
            let hook = hooks.appending(path: "post-checkout")
            try Data("#!/bin/sh\necho 'post-checkout: refused' >&2\nexit 1\n".utf8).write(to: hook)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: hook.path(percentEncoded: false)
            )
            return hook
        }
        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog("New workspace", in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            if let form = s.ui.dialog("New workspace", in: window) {
                let texts = UIProbe.subtree(form).compactMap { ($0 as? NSTextField)?.stringValue }
                throw ScenarioCheckFailure(expected: "the form closed", actual: texts.joined(separator: " | "))
            }
            let card = try s.found(
                s.ui.views(in: window).compactMap { $0 as? WorkspaceErrorCard }.first,
                "the card of a workspace not created",
                got: s.ui.summary(of: window)
            )
            let texts = UIProbe.subtree(card).compactMap { ($0 as? NSTextField)?.stringValue }
            // What was typed, not the folder's ws-N.
            try s.check(
                texts.first == "\(name) not created",
                "“\(name) not created”",
                got: texts.joined(separator: " | ")
            )
            try s.check(
                texts.contains { $0.hasPrefix("web: ") && $0.hasSuffix("Nothing was created.") },
                "“web: … Nothing was created.”",
                got: texts.joined(separator: " | ")
            )
            try s.check(
                texts.contains { $0.hasPrefix("web: ") && $0.contains("post-checkout: refused") },
                "git's message from web",
                got: texts.joined(separator: " | ")
            )
            // A failing hook is not the name's fault: the same name is offered again, not the next one.
            _ = try s.ui.button("Try again", in: window, inside: card)
            let use = UIProbe.subtree(card).compactMap { $0 as? ChromeButton }.first { $0.title.hasPrefix("Use ") }
            try s.check(use == nil, "no Use … on the card", got: use?.title ?? "")
            _ = try s.ui.button("Show folder", in: window, inside: card)
            try s.check(!project.workspaces.contains { $0.record.groupID != nil }, "no workspace made", got: "one made")
            for repo in projects.map({ root.appending(path: $0, directoryHint: .isDirectory) }) {
                let live = try await s.disk.worktrees(of: repo).filter { !$0.isPrunable }
                try s.check(
                    live.count == 1,
                    "no worktree left in \(repo.lastPathComponent)",
                    got: "\(live.map(\.path))"
                )
            }
        }
        await s.shot("not-created", of: window)
        try await s.prepare("The user deletes web's post-checkout hook") {
            try FileManager.default.removeItem(at: hook)
        }

        var made: WorkspaceModel?
        try await s.step("Click Try again", within: .seconds(40)) {
            let card = try s.found(s.ui.views(in: window).compactMap { $0 as? WorkspaceErrorCard }.first, "the card")
            try s.user.press(try s.ui.button("Try again", in: window, inside: card))
        } expect: {
            let workspace = try s.found(
                project.workspaces.first { $0.record.groupID != nil },
                "a workspace of several repositories",
                got: "workspaces: \(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(workspace.name) made", got: "still being made")
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "its record")
            try s.check(group.branch.hasSuffix("/\(name)"), "the branch …/\(name)", got: group.branch)
            let webMember = try s.found(group.members.first { $0.project.lastPathComponent == "web" }, "web in it")
            try ScenarioCheckFailure.requireEqual(webMember.base, "develop", "web's base")
            try s.check(
                s.ui.views(in: window).compactMap { $0 as? WorkspaceErrorCard }.isEmpty,
                "the card gone",
                got: "still there"
            )
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            made = workspace
        }
        return try s.found(made, "the new workspace")
    }

    // MARK: - The agent

    /// The workspace's claude starts its session: Drakkar's SessionStart hook tells it its projects.
    private static func sessionContext(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> PaneModel {
        let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the claude of \(workspace.name)")
        try await s.step("The claude of \(workspace.name) starts its session: SessionStart", within: .seconds(30)) {
            s.user.type("start\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            let context = screen.components(separatedBy: FakeClaude.context).dropFirst().last ?? ""
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
            try s.check(
                context.hasPrefix("This is workspace \(workspace.name) of \(rootName), a folder of several git"),
                "the context naming \(workspace.name) as the sidebar does, and \(rootName)",
                got: s.tail(screen)
            )
            try s.check(
                context.contains("on branch \(group.branch):"),
                "the branch \(group.branch)",
                got: s.tail(screen)
            )
            for part in ["api at ", "(from main)", "web at ", "(from develop)", "subagent's worktree copy"] {
                try s.check(context.contains(part), "“\(part)” in the context", got: s.tail(screen))
            }
        }
        return pane
    }

    /// A subagent asks for a worktree copy in the workspace's folder: the hook makes a copy of every project
    /// in one folder; it shows under the workspace and goes as a whole once the subagent stops, clean.
    private static func subagentCopy(
        project: ProjectStore,
        workspace: WorkspaceModel,
        pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let session = pane.sessionID ?? workspace.name
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let copy = try await s.prepare(
            "claude starts subagent \(subagent) with isolation: worktree: Claude Code runs worktree-create"
        ) {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStart, sessionID: session, agentID: pane.agentID, subagentID: subagent)
            )
            let copy = try await runCreateHook(for: pane, in: group.folder, session: session, s: s)
            for store in project.members + [project] { await store.refreshGit() }
            return copy
        }
        try await s.step("Look at the sidebar while \(subagent) runs", within: .seconds(30)) {
        } expect: {
            try s.requireInsideRoot(copy, "the copy")
            for name in projects {
                let part = copy.appending(path: name, directoryHint: .isDirectory)
                let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: part)
                let gitFolder = URL(filePath: gitDir, directoryHint: .isDirectory)
                let marker = WorktreeMarkers.read(gitdir: gitFolder, log: .silent)
                try s.check(
                    marker?.groupID == group.id && marker?.createdBy == .subagent,
                    "\(name)'s copy marked as the subagent's of \(workspace.name)",
                    got: "\(String(describing: marker))"
                )
            }
            _ = try s.ui.sidebarButton("1 agent worktree", in: window)
        }
        await s.shot("subagent-copy", of: window)

        try await s.prepare("The subagent stops (SubagentStop)") {
            s.app.store.handle(
                ClaudeHookEvent(name: .subagentStop, sessionID: session, agentID: pane.agentID, subagentID: subagent)
            )
        }
        try await s.step("Look at the sidebar once \(subagent) stopped", within: .seconds(40)) {
        } expect: {
            try s.check(!s.disk.exists(copy), "the copy's folder gone", got: "still there")
            for name in projects {
                let repo = group.root.appending(path: name, directoryHint: .isDirectory)
                let listed = try await s.disk.worktrees(of: repo)
                let left = listed.filter { $0.path.path(percentEncoded: false).contains(copyName) && !$0.isPrunable }
                try s.check(left.isEmpty, "no copy left in \(name)", got: "\(left.map(\.path))")
            }
            try s.check(
                (try? s.ui.sidebarButton("1 agent worktree", in: window)) == nil,
                "no ⑂ row in the sidebar",
                got: "the row"
            )
        }
    }

    /// Runs the app's `worktree-create` as a subagent of `pane` would.
    ///
    /// - Returns: The path the hook printed.
    private static func runCreateHook(
        for pane: PaneModel,
        in folder: URL,
        session: String,
        s: ScenarioContext
    ) async throws -> URL {
        let result = try await AgentCopiesScenario.runWorktreeCreate(
            for: pane,
            in: folder,
            session: session,
            name: copyName,
            s: s
        )
        guard result.succeeded else {
            throw ScenarioCheckFailure(expected: "worktree-create to make \(copyName)", actual: result.stderrText)
        }
        return URL(
            filePath: result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
    }

    // MARK: - Delete

    /// Delete from the row's menu lists each project; it takes every worktree and the folder, Undo brings
    /// them back with the row.
    private static func deleteAndUndo(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let title = "Delete workspace"
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            for caps in ["API", "WEB"] { _ = try s.ui.label(caps, in: window, inside: dialog) }
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains {
                    $0.hasPrefix("\(workspace.name) holds 2 projects.")
                        && $0.hasSuffix("One Undo brings all of it back.")
                },
                "“\(workspace.name) holds 2 projects. … One Undo brings all of it back.”",
                got: texts.joined(separator: " | ")
            )
            for member in group.members {
                _ = try s.ui.label(
                    PathKey.tilde(member.worktree, home: .homeDirectory),
                    in: window,
                    inside: dialog
                )
            }
        }
        await s.shot("delete", of: window)

        var undoSeen = false
        try await s.step("Confirm the deletion", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            let plain = try? s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.user.press(try plain ?? s.ui.button("Delete anyway", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(group.folder), "the folder gone", got: "still there")
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                let live = listed.filter { MultiRepoScenario.same($0.path, member.worktree) && !$0.isPrunable }
                try s.check(live.isEmpty, "no live worktree of \(member.project.lastPathComponent)", got: "\(live)")
            }
            try s.check((try? s.ui.workspaceRow(workspace.name, in: window)) == nil, "no row", got: "the row")
            _ = try s.ui.label("\(workspace.name) deleted", in: window)
            _ = try s.ui.button("Undo", in: window)
            undoSeen = true
        }
        await s.shot("deleted", of: window)
        try s.check(undoSeen, "Undo on the notice", got: "none")

        try await s.step("Click Undo", within: .seconds(40)) {
            try s.user.press(try s.ui.button("Undo", in: window))
        } expect: {
            try s.check(s.disk.exists(group.folder), "the folder back", got: "still gone")
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                try s.check(
                    listed.contains { MultiRepoScenario.same($0.path, member.worktree) && !$0.isPrunable },
                    "\(member.project.lastPathComponent)'s worktree back",
                    got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
                )
                try s.check(s.disk.exists(member.worktree), "its folder back", got: "gone")
            }
            let back = try s.found(
                project.workspaces.first { $0.name == workspace.name },
                "\(workspace.name) listed again"
            )
            try s.check(project.groups.workspaceGroup(of: back)?.id == group.id, "its record back", got: "none")
            _ = try s.ui.workspaceRow(workspace.name, in: window)
        }
        await s.shot("restored", of: window)
    }

    // MARK: - Looking

    /// Types `name` into the form `title`: Create workspace goes on; `typed` says what else the form shows.
    static func typeBranchName(
        _ name: String,
        title: String,
        in window: NSWindow,
        s: ScenarioContext,
        typed: (DialogView) throws -> Void
    ) async throws {
        try await s.step("Type \(name) as the branch name") {
            let dialog = try s.ui.requireDialog(title, in: window)
            let field = try s.found(
                UIProbe.subtree(dialog).compactMap { $0 as? FieldBox }.first,
                "the branch name field"
            )
            try s.user.focus(field.field)
            s.user.type(name, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(create.isEnabled, "Create workspace on", got: "off")
            try typed(dialog)
        }
    }

    /// The project row `name` of the New workspace form: a checkbox VoiceOver reads by the project's name.
    static func projectRow(_ name: String, in dialog: DialogView, s: ScenarioContext) throws -> NSView {
        try s.found(
            UIProbe.subtree(dialog).first { $0.accessibilityRole() == .checkBox && $0.accessibilityLabel() == name },
            "the project row \(name) in the form"
        )
    }

    /// The Based on select of `project` in the form.
    private static func baseSelect(of project: String, in dialog: DialogView, s: ScenarioContext) throws -> NSView {
        try s.found(
            UIProbe.subtree(dialog).first { $0.accessibilityLabel() == "Base of \(project)" && UIProbe.isOnScreen($0) },
            "web's Based on in the form"
        )
    }
}
#endif
