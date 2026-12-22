#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The claude of a folder of several repositories makes and keeps its workspaces with Drakkar's tools:
/// `create_workspaces` names the projects of each task, `workspace_info` in the new workspace tells its
/// projects and the read-only rest, `add_workspace_project` brings one more in, `merge_workspace` merges every
/// project with commits into its own branch or none of them, and once merged it goes by itself.
///
/// On the way (`MultiRepoMCPScenario+Settings.swift`) the folder's claude saves api's setup with `project`,
/// tries it with `try_workspace_setup`, and the workspace's claude runs it with `run_workspace_setup`; after
/// the merge it saves a setup and a synced `.env` git sees for api and web, and a copied `.env.testing` git sees
/// for api, which a workspace made before Allow lacks; Allow all on the folder's item of Workspace settings allows
/// both, and the next workspace of api gets `.env.testing`; a script of web changed then makes web wait there
/// again, marked `waits` in the list, until its Allow.
///
/// The stand-in claude makes each call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`) with
/// its pane's address, token and agent id, so the whole path runs: HookServer, the broker, the folder's store.
enum MultiRepoMCPScenario {
    static let name = "refunds"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AgentToolCaller.swift",
            "Sources/DrakkarModel/MCP/",
            "Sources/DrakkarModel/JSON/",
            "Sources/DrakkarModel/LSP/",
            "Sources/DrakkarModel/Text/",
            "Sources/DrakkarState/Agents/AgentToolsApp.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Projects.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Delete.swift",
            "Sources/DrakkarHost/Tools/WorkspaceTools.swift",
            "Sources/DrakkarHost/Tools/WorkspaceTools+Facts.swift",
            "Sources/DrakkarHost/Tools/ToolProject.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Merge.swift",
            "Sources/DrakkarState/Review/Groups/ReviewGroupFinish+AgentDelete.swift",
            "Sources/DrakkarState/Review/Groups/ReviewGroupFinish+Delete.swift",
            "Sources/DrakkarState/Review/Groups/ReviewGroupFinish+Merge.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+MergedChildren.swift",
            "Sources/DrakkarState/Review/HostDeletes+MergedChildren.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Children.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+GroupChildren.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Records.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+GroupMerge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Group.swift",
            "Sources/DrakkarProtocol/Workspaces/GroupMerge.swift",
            "Sources/DrakkarModel/Worktrees/GroupMerge.swift",
            "Sources/DrakkarState/Review/GroupFinishTypes.swift",
            "Sources/DrakkarState/App/TrashKeeper.swift",
            "Sources/DrakkarServices/Worktree/GroupWorktrees.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Groups.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+GroupFolders.swift",
            "Sources/DrakkarHost/Workspaces/RootFiles.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoMCPScenario+Settings.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Answer.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+File.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Lines.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsState+File.swift",
            "Sources/DrakkarServices/Worktree/WorkspaceFileTools.swift",
            "Sources/DrakkarModel/Worktrees/CopyListGit.swift",
            "Sources/DrakkarUI/WorkspaceSettings/FolderWaitingList.swift",
            "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSettingsSelection.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsSheet.swift",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarState/Notices/AppNotices+Workspaces.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Run.swift",
            "Sources/DrakkarState/Agents/WorkspaceSettingsToolBroker+Try.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Groups.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
            "Scripts/fake-claude.sh",
            "Sources/Drakkar/Debug/Scenarios/WorkspaceSettingsScenario.swift",
        ).adding(Scenarios.notices, Scenarios.tabs),
        summary:
            "claude in a folder of api, web and infra: create_workspaces naming a project the folder lacks is "
            + "refused with the projects listed, with projects api and web makes \(name) of their worktrees; its "
            + "claude reads both and infra read-only in workspace_info, add_workspace_project infra adds it; "
            + "the folder's claude saves api's setup with save_workspace_settings and project, which takes away api's "
            + "aren't set up notice, Show and Allow "
            + "allow it, try_workspace_setup runs it in setup-trial-1 and deletes that; run_workspace_setup from "
            + "\(name)'s claude runs it in api's folder of \(name); "
            + "merge_workspace stops on a conflict in web with nothing merged and names web, then merges api and web "
            + "each into its own main under the agent's title; the folder's claude saves a setup and a synced "
            + ".env git sees for api and for web and a copied .env.testing for api, answered waiting; env-before made "
            + "then has no .env.testing; the folder's item of Workspace settings shows "
            + "2 projects wait for you with a box for each, api's with Copy .env.testing under Sync, and waits in the "
            + "list, Synced and copied files go to .git/info/exclude; Allow all allows both setups, "
            + "puts /.env in each .git/info/exclude and /.env.testing in api's, the marks go back to setup and "
            + "env-after gets .env.testing; delete_workspace from the "
            + "folder's claude waits for that agent; once it stops, the merged \(name) goes in every project by itself"
    ) { s in
        let root = try await s.prepare("Make ivroshe without git, holding api, web and infra") {
            var made: [URL] = []
            for project in MultiRepoScenario.projects {
                made.append(try await s.disk.makeGitRepository("ivroshe/\(project)"))
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open ivroshe as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(
                project.repository.isMultiRepo,
                "ivroshe read as several repositories",
                got: "\(project.repository)"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of ivroshe")
        let project = try s.ui.project(at: root)

        var mainClaude: PaneModel?
        try await s.step("Click New claude tab", within: .seconds(30)) {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            mainClaude = pane
        }
        let main = try s.found(mainClaude, "the folder's claude")

        try await s.step(
            "claude asks create_workspaces for a task in mobile, which the folder lacks",
            within: .seconds(30)
        ) {
            let task = #"{"tasks":[{"task":"Refund orders","name":"\#(name)","type":"feature","projects":["mobile"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("names mobile, which is no project here; the projects are"),
                "the refusal naming mobile and the projects",
                got: s.tail(screen)
            )
            try s.check(project.workspaces.isEmpty, "no workspace made", got: "\(project.workspaces.map(\.name))")
        }

        var made: WorkspaceModel?
        try await s.step("claude asks create_workspaces for \(name) in api and web", within: .seconds(40)) {
            let task =
                #"{"tasks":[{"task":"Refund orders","name":"\#(name)","type":"feature","projects":["api","web"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the answer naming \(name)", got: s.tail(screen))
            let workspace = try s.found(
                project.workspaces.first { $0.record.groupID != nil },
                "a workspace of several repositories",
                got: "\(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(name) made", got: "still being made")
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "its record")
            try ScenarioCheckFailure.requireEqual(
                group.members.map { $0.project.lastPathComponent }.sorted(),
                ["api", "web"],
                "its projects"
            )
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                try s.check(
                    listed.contains { MultiRepoScenario.same($0.path, member.worktree) && $0.branch == group.branch },
                    "\(member.project.lastPathComponent)'s worktree on \(group.branch)",
                    got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
                )
            }
            try s.check(project.tabState.tab(for: workspace)?.agentPane != nil, "an agent of \(name)", got: "none")
            let notSetUp = s.app.store.workspaceNotices.map(\.title)
            try s.check(
                notSetUp.contains("Workspaces of api aren’t set up"),
                "the notice that api isn't set up",
                got: "\(notSetUp)"
            )
            made = workspace
        }
        let workspace = try s.found(made, "the workspace \(name)")
        let agent = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the agent of \(name)")

        try await s.step("Click the \(workspace.name) row") {
            try s.user.press(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            try s.check(project.activeTab?.agentPane === agent, "the tab of \(name) in front", got: "another")
            _ = try s.runningClaude(in: project)
            try s.requireTyping(into: agent, in: window)
        }

        try await s.step("The claude of \(name) asks workspace_info", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.workspaceInfo) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            for project in ["api", "web"] {
                try s.check(
                    screen.contains(#""project":"\#(project)""#),
                    "\(project) among its projects",
                    got: s.tail(screen)
                )
            }
            try s.check(screen.contains(#""read_only""#), "the read-only projects", got: s.tail(screen))
            let readOnly = screen.components(separatedBy: #""read_only""#).last ?? ""
            try s.check(readOnly.contains(#""project":"infra""#), "infra read-only", got: s.tail(screen))
        }

        try await s.step("The claude of \(name) asks add_workspace_project for infra", within: .seconds(40)) {
            s.user.type("mcp \(DrakkarMCPTools.addWorkspaceProject) {\"project\":\"infra\"}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Added infra to \(name)"), "the answer", got: s.tail(screen))
            try s.check(screen.contains("You may edit it now."), "it may edit infra", got: s.tail(screen))
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(name)")
            let member = try s.found(
                group.members.first { $0.project.lastPathComponent == "infra" },
                "infra in \(name)"
            )
            let listed = try await s.disk.worktrees(of: member.project)
            try s.check(
                listed.contains { MultiRepoScenario.same($0.path, member.worktree) && $0.branch == group.branch },
                "infra's worktree on \(group.branch)",
                got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
            )
        }

        try await s.step("The claude of \(name) asks workspace_info again", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.workspaceInfo) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            let last = screen.components(separatedBy: #""projects""#).last ?? ""
            try s.check(last.contains(#""project":"infra""#), "infra among its projects", got: s.tail(screen))
            try s.check(last.contains(#""read_only":[]"#), "no read-only project left", got: s.tail(screen))
        }

        try await settingsTools(project: project, workspace: workspace, main: main, window: window, s: s)
        try await merge(root: root, project: project, workspace: workspace, window: window, s: s)
        try await allowAll(root: root, project: project, main: main, window: window, s: s)
        try await changedScript(root: root, project: project, main: main, window: window, s: s)

        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(name)")
        let call = "mcp \(DrakkarMCPTools.deleteWorkspace) {\"workspace\":\"\(name)\"}\n"
        try await clickFolderRow(main: main, project: project, window: window, s: s)
        try await s.step("claude asks delete_workspace for \(name) while its agent starts", within: .seconds(30)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains("Not deleted: "), "the refusal", got: s.tail(screen))
            try s.check(s.disk.exists(group.folder), "\(name) still there", got: "gone")
        }
        let agentProcess = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "its claude's process")
        try await s.prepare("The agent of \(name) has done its task") {
            s.app.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: agent.sessionID ?? name, agentID: agent.agentID)
            )
            s.app.store.handle(
                ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.sessionID ?? name, agentID: agent.agentID)
            )
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: agent.sessionID ?? name, agentID: agent.agentID))
        }
        // Merged, clean and idle now: Drakkar removes it by itself, as Delete would, with Undo.
        try await s.step("Drakkar deletes the merged \(name) once its agent stops", within: .seconds(40)) {
        } expect: {
            try s.check(!s.disk.exists(group.folder), "the folder of \(name) gone", got: "still there")
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                let live = listed.filter { MultiRepoScenario.same($0.path, member.worktree) && !$0.isPrunable }
                try s.check(
                    live.isEmpty,
                    "no worktree of \(name) left in \(member.project.lastPathComponent)",
                    got: live.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
                )
            }
            try s.check(!project.workspaces.contains { $0 === workspace }, "no \(name) row", got: "still listed")
            try s.check(!project.tabs.contains { $0.agentPane === agent }, "its agent's tab closed", got: "still open")
        }
        try await s.requireEnded(agentProcess)
    }

    /// The workspace's claude committed in api and web, and web's main changed README.md too: its
    /// `merge_workspace` stops on web with nothing merged and names web; once it merged web's main into its
    /// branch, the next call merges api and web each into its own main under its title and answers project by
    /// project, infra left out without commits.
    ///
    /// The workspace's claude asks, not the folder's: the folder's would be refused while that agent works.
    private static func merge(
        root: URL,
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(name)")
        let agent = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the agent of \(name)")
        func member(_ name: String) throws -> URL {
            try s.found(
                group.members.first { $0.project.lastPathComponent == name }?.worktree,
                "\(name) in \(Self.name)"
            )
        }
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        let infra = root.appending(path: "infra", directoryHint: .isDirectory)
        let edits = ["api": "# api\nrefunds\n", "web": "# web\nrefund button\n"]
        let heads = try await s.prepare("claude commits README.md in api and web; web's main changes it too") {
            for (project, text) in edits {
                try await s.disk.commit("Refund \(project)", writing: ["README.md": text], in: try member(project))
            }
            try await s.disk.commit("Describe web", writing: ["README.md": "# web\nthe shop\n"], in: web)
            return (
                api: try await s.disk.hash(in: api),
                web: try await s.disk.hash(in: web),
                infra: try await s.disk.hash(in: infra)
            )
        }
        let call = "mcp \(DrakkarMCPTools.mergeWorkspace) {\"title\":\"Refund orders\"}\n"
        try await s.step("The claude of \(name) asks merge_workspace: web conflicts", within: .seconds(40)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Not merged: a project of \(name) can't merge cleanly; every project is as it was:"),
                "the refusal",
                got: s.tail(screen)
            )
            try s.check(
                screen.contains("- web: conflict in README.md"),
                "the conflict named in web",
                got: s.tail(screen)
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: api), heads.api, "api's main")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: web), heads.web, "web's main")
            for repo in [api, web] {
                let status = try await s.disk.porcelainStatus(of: repo)
                try ScenarioCheckFailure.requireEqual(status, "", "the status of \(repo.lastPathComponent)")
            }
        }
        await s.shot("merge-conflict", of: window)

        try await s.prepare("The claude of \(name) merges web's main into its branch, keeping its README.md") {
            let worktree = try member("web")
            try await s.disk.git(["merge", "-q", "--no-edit", "-X", "ours", "main"], in: worktree)
            let status = try await s.disk.porcelainStatus(of: worktree)
            try ScenarioCheckFailure.requireEqual(status, "", "the status of web in \(name)")
        }
        try await s.step("The claude of \(name) asks merge_workspace again", within: .seconds(40)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: agent).replacingOccurrences(of: "\n", with: "")
            let answer = screen.components(separatedBy: "Merged \(name), every project:").dropFirst().last ?? ""
            try s.check(!answer.isEmpty, "the answer", got: s.tail(screen))
            for line in ["- api → main · ", "- web → main · ", "No commits, left out: infra."] {
                try s.check(answer.contains(line), "“\(line)” in the answer", got: s.tail(screen))
            }
            try s.check(
                answer.contains("Drakkar deletes \(name) on its own once its agents stop working"),
                "\(name) to go by itself",
                got: s.tail(screen)
            )
            for (project, text) in edits {
                let repo = root.appending(path: project, directoryHint: .isDirectory)
                try ScenarioCheckFailure.requireEqual(
                    try s.disk.read("README.md", in: repo),
                    text,
                    "\(project)'s README.md"
                )
                let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
                try ScenarioCheckFailure.requireEqual(
                    subject,
                    "Merge \(group.branch): Refund orders",
                    "the merge commit on \(project)'s main"
                )
                let parents = try await s.disk.parents(in: repo)
                try s.check(parents.count == 2, "a merge commit on \(project)'s main", got: "\(parents.count) parents")
            }
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: infra), heads.infra, "infra's main")
            try s.check(s.disk.exists(group.folder), "\(name) kept while its agent works", got: "gone")
        }
        await s.shot("merged", of: window)
    }
}
#endif
