#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A folder without git that holds three repositories opens as one project of several: its YOUR FOLDER row
/// counts them; New workspace checks two, whose worktrees and links to the root's files make the workspace's
/// folder; its claude edits a checked project and is refused the one left out until Add project › brings it
/// in; Review heads CHANGED FILES with each changed project and UNVERSIONED with each project with new files,
/// Commit… commits in each, Merge 2 projects… merges all or none, and the Git log reads every project with its
/// Project filter.
enum MultiRepoScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "web", "infra"]
    static let rootFiles = ["Makefile", "docker-compose.yml"]
    static let name = "payments"
    static let message = "Take payments"
    /// What the workspace's claude writes in each project's README.md.
    static let edits = [("api", "# api\npayments\n"), ("web", "# web\ncheckout\n")]

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Files/NestedRepositories.swift",
            "Sources/DrakkarServices/Worktree/GroupWorktrees.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Groups.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Groups.swift",
            "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Rollback.swift",
            "Sources/DrakkarHost/Workspaces/RootFiles.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceGroup.swift",
            "Sources/DrakkarModel/Worktrees/AgentEditScope.swift",
            "Sources/DrakkarHost/Agents/EditScopeFacts.swift",
            "Sources/DrakkarHost/Agents/EditScopeCheck.swift",
            "Sources/DrakkarHost/Claude/EditGuard.swift",
            "Sources/DrakkarState/Project/Groups/AppWorkspaceGroups.swift",
            "Sources/DrakkarState/Project/Groups/ProjectStore+Members.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Records.swift",
            "Sources/DrakkarState/Project/Worktrees/ProjectWorktrees+PlainRootRows.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Groups.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Rows.swift",
            "Sources/DrakkarState/Project/Groups/ProjectStore+CopyProjects.swift",
            "Sources/DrakkarState/Project/Creation/GroupWorkspaceForm.swift",
            "Sources/DrakkarUI/Dialogs/NewGroupWorkspaceDialog.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
            "Sources/DrakkarState/Review/ReviewStore+Projects.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarUI/Review/ChangedFilesTree.swift",
            "Sources/DrakkarUI/Review/ChangedFilesTreeRows.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarUI/Review/ReviewParts.swift",
            "Sources/DrakkarState/Review/ReviewStore+Compare.swift",
            "Sources/DrakkarUI/Review/ConflictDialog.swift",
            "Sources/DrakkarUI/Review/GroupFinishDialogs.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarState/Review/Groups/ReviewGroupFinish+Merge.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+GroupMerge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Group.swift",
            "Sources/DrakkarProtocol/Workspaces/GroupMerge.swift",
            "Sources/DrakkarModel/Worktrees/GroupMerge.swift",
            "Sources/DrakkarState/Review/GroupFinishTypes.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Merge.swift",
            "Sources/DrakkarUI/Review/CheckTree.swift",
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/CommitStore.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarState/Git/GitLogStore+Projects.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogFilterMenus.swift",
            "Sources/DrakkarState/Git/GitLogFilterMenu.swift",
            "Sources/DrakkarState/Git/GitLogBranchTree.swift",
            "Sources/DrakkarUI/Git/GitLogFilterBar.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Scripts/fake-claude.sh",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoWorkspaceScenario.swift",
        ).adding(Scenarios.notices, Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "A folder without git holding api, web and infra: YOUR FOLDER reads 3 projects; ⌘N checks api and web, "
            + "Create workspace makes a folder of their worktrees and links to the root's files with claude in it; "
            + "claude may write in api, is refused infra and a root file, Add project › infra lets it write there; "
            + "Review heads CHANGED FILES with api and web, not infra; All projects ▾ › web shows web's files alone; "
            + "new files in web and infra put both under one UNVERSIONED, infra not in CHANGED FILES; "
            + "Commit… commits in api and web with one message; Merge 2 projects… stops on a conflict in web with "
            + "nothing merged and the footer naming web, then "
            + "merges api and web each into its main; the Git log reads every project, its Project filter keeps infra's"
    ) { s in
        let root = try await s.prepare("Make \(rootName) without git, holding \(projects.joined(separator: ", "))") {
            try await makeRoot(s: s)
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
            try ScenarioCheckFailure.requireEqual(
                project.repository.projects.map(\.name).sorted(),
                projects.sorted(),
                "the projects of \(rootName)"
            )
            let texts = try s.ui.mainRowTexts(in: s.ui.projectWindow(of: root))
            try s.check(
                texts.first == rootName && texts.contains("3 projects"),
                "the YOUR FOLDER row “\(rootName) · 3 projects”",
                got: texts.joined(separator: " | ")
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)
        await s.shot("sidebar", of: window)

        let workspace = try await newWorkspace(project: project, window: window, s: s)
        let pane = try s.runningClaude(in: project)
        try await editScope(root: root, project: project, workspace: workspace, window: window, s: s)
        try await addProject(project: project, workspace: workspace, pane: pane, window: window, s: s)
        try await review(project: project, workspace: workspace, window: window, s: s)
        try await commit(project: project, workspace: workspace, window: window, s: s)

        try await mergeConflict(root: root, workspace: workspace, window: window, s: s)
        try await merge(root: root, project: project, workspace: workspace, window: window, s: s)
        try await gitLog(project: project, window: window, s: s)
    }

    /// `repos/ivroshe`: no git of its own, the repositories api, web and infra with a commit each, and files of
    /// the root's own; the path as git prints it.
    private static func makeRoot(s: ScenarioContext) async throws -> URL {
        var made: [URL] = []
        for name in projects {
            made.append(try await s.disk.makeGitRepository("\(rootName)/\(name)"))
        }
        let root = try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        for file in rootFiles {
            try Data("# \(file)\n".utf8).write(to: root.appending(path: file))
        }
        return root
    }

    /// ⌘N opens the form; api and web are checked and the branch named; Create workspace makes the folder.
    private static func newWorkspace(
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> WorkspaceModel {
        let title = "New workspace"
        try await s.step("Press ⌘N (New workspace): the form opens with no project checked") {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            for name in projects {
                let row = try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == false, "\(name) not checked", got: "checked")
            }
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(!create.isEnabled, "Create workspace off with nothing checked", got: "on")
        }

        for name in ["api", "web"] {
            try await s.step("Check \(name)") {
                let dialog = try s.ui.requireDialog(title, in: window)
                try s.user.press(try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s))
            } expect: {
                let dialog = try s.ui.requireDialog(title, in: window)
                let row = try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == true, "\(name) checked", got: "not checked")
                _ = try s.ui.button("Create workspace", in: window, inside: dialog)
            }
        }

        try await MultiRepoWorkspaceScenario.typeBranchName(name, title: title, in: window, s: s) { dialog in
            // Folder is the workspace's path alone; api and web, checked without a setup, say so in their rows.
            _ = try s.ui.label("Folder", in: window, inside: dialog)
            let texts = UIProbe.subtree(dialog).filter { !$0.isHiddenOrHasHiddenAncestor }
                .compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                !texts.contains { $0.hasPrefix("Not in the folder") || $0.hasPrefix("worktree · ") },
                "no list of the folder's contents under Folder",
                got: texts.joined(separator: " | ")
            )
            for name in ["api", "web"] {
                let row = try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s)
                let marks = UIProbe.subtree(row).filter {
                    !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel()?.hasPrefix("No setup") == true
                }
                try s.check(marks.count == 1, "“· no setup” in \(name)'s row", got: "\(marks.count) shown")
            }
        }
        await s.shot("new-workspace", of: window)

        var made: WorkspaceModel?
        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the form closed", got: "still open")
            let workspace = try s.found(
                project.workspaces.first { $0.record.groupID != nil },
                "a workspace of several repositories",
                got: "workspaces: \(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(workspace.name) made", got: "still being made")
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "its record")
            try s.check(group.branch.hasSuffix(name), "the branch …\(name)", got: group.branch)
            try ScenarioCheckFailure.requireEqual(
                group.members.map { $0.project.lastPathComponent }.sorted(),
                ["api", "web"],
                "its projects"
            )
            try s.requireInsideRoot(group.folder, "the workspace's folder")
            // In the folder: a worktree of each checked project on the branch, links to the root's files, no infra.
            for member in group.members {
                let listed = try await s.disk.worktrees(of: member.project)
                try s.check(
                    listed.contains { same($0.path, member.worktree) && $0.branch == group.branch },
                    "git worktree list of \(member.project.lastPathComponent) to hold its worktree on \(group.branch)",
                    got: listed.map { "\($0.path.path(percentEncoded: false)) \($0.branch ?? "")" }.joined(
                        separator: ", "
                    )
                )
                try s.check(
                    same(member.worktree.deletingLastPathComponent(), group.folder),
                    "\(member.project.lastPathComponent)'s worktree in the folder",
                    got: member.worktree.path(percentEncoded: false)
                )
            }
            for file in rootFiles {
                let link = group.folder.appending(path: file).path(percentEncoded: false)
                let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link)
                try s.check(
                    target.map { URL(filePath: $0).lastPathComponent == file } == true,
                    "\(file) in the folder a link to the root's",
                    got: target ?? "no link"
                )
            }
            try s.check(
                !s.disk.exists(group.folder.appending(path: "infra")),
                "no infra in the folder",
                got: "infra there"
            )
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            let texts = UIProbe.subtree(row).compactMap { ($0 as? NSTextField) }
                .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
            try s.check(
                texts.contains("api") && texts.contains("web"),
                "the labels api and web on the row",
                got: texts.joined(separator: " | ")
            )
            let branchInBar = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
                .filter { $0.hasPrefix("⎇") }
            try s.check(branchInBar.isEmpty, "no branch in the status bar", got: branchInBar.joined(separator: " | "))
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(project.workspace(of: tab) === workspace, "the workspace's tab in front", got: "another")
            try s.check(same(tab.workspacePath, group.folder), "its tab in the folder", got: tab.workspacePath.path())
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            made = workspace
        }
        await s.shot("created", of: window)
        return try s.found(made, "the new workspace")
    }

    /// The workspace's claude may write in api; infra, left out, and a root file through its link are refused.
    private static func editScope(
        root: URL,
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let pane = try s.runningClaude(in: project)
        let inApi = group.folder.appending(path: "api/pay.txt").path(percentEncoded: false)
        try await s.step("The workspace's claude writes api/pay.txt in its folder", within: .seconds(30)) {
            s.user.type("edit Write \(inApi)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.editAllowed), "the write allowed", got: s.tail(screen))
        }
        let inInfra = root.appending(path: "infra/alerts.txt").path(percentEncoded: false)
        try await s.step("The workspace's claude writes infra/alerts.txt in \(rootName)", within: .seconds(30)) {
            s.user.type("edit Write \(inInfra)\n", in: window)
        } expect: {
            // The reason is one long line, wrapped by the terminal.
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(FakeClaude.editRefused), "the write refused", got: s.tail(screen))
            try s.check(
                screen.contains("is in project infra, which workspace \(workspace.name) does not have"),
                "the reason names infra",
                got: s.tail(screen)
            )
            try s.check(
                screen.contains("add_workspace_project"),
                "the reason names add_workspace_project",
                got: s.tail(screen)
            )
        }
        let link = group.folder.appending(path: "Makefile").path(percentEncoded: false)
        try await s.step("The workspace's claude writes Makefile, the link to the root's", within: .seconds(30)) {
            s.user.type("edit Write \(link)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            let refusals = screen.components(separatedBy: FakeClaude.editRefused).count - 1
            try s.check(refusals == 2, "a second refusal", got: s.tail(screen))
            try s.check(
                screen.contains("is a file of the folder \(root.lastPathComponent) itself"),
                "the reason says Makefile is the root's own file",
                got: s.tail(screen)
            )
            try s.check(
                screen.contains("changed in the main folder"),
                "the reason names the main folder",
                got: s.tail(screen)
            )
        }
    }

    /// Add project › infra in the row's menu: infra's worktree joins the folder, the notice says so, and claude
    /// may write there now.
    private static func addProject(
        project: ProjectStore,
        workspace: WorkspaceModel,
        pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Add project", in: window)
        }
        try await s.step("Click Add project") {
            try s.user.press(try s.ui.menuItem("Add project", in: window))
        } expect: {
            let infra = try s.ui.menuItem("infra", in: window)
            let texts = UIProbe.subtree(infra).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(texts.contains("from main"), "infra “from main”", got: texts.joined(separator: " | "))
            try s.check((try? s.ui.menuItem("api", in: window)) == nil, "no api, which it holds", got: "api offered")
        }
        await s.shot("add-project", of: window)

        var notice = false
        try await s.step("Click infra", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("infra", in: window))
        } expect: {
            notice = notice || !s.ui.labels("Added infra to \(workspace.name)", in: window).isEmpty
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
            let member = try s.found(
                group.members.first { $0.project.lastPathComponent == "infra" },
                "infra in \(workspace.name)",
                got: group.members.map { $0.project.lastPathComponent }.joined(separator: ", ")
            )
            let listed = try await s.disk.worktrees(of: member.project)
            try s.check(
                listed.contains { same($0.path, member.worktree) && $0.branch == group.branch },
                "infra's worktree on \(group.branch)",
                got: listed.map { $0.path.path(percentEncoded: false) }.joined(separator: ", ")
            )
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            let texts = UIProbe.subtree(row).compactMap { $0 as? NSTextField }
                .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
            try s.check(texts.contains("+1"), "two labels and +1 on the row", got: texts.joined(separator: " | "))
            try s.check(notice, "the notice “Added infra to \(workspace.name)”", got: "none seen")
        }
        await s.shot("project-added", of: window)

        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let inInfra = group.folder.appending(path: "infra/alerts.txt").path(percentEncoded: false)
        try await s.step("The workspace's claude writes infra/alerts.txt in its folder", within: .seconds(30)) {
            s.user.type("edit Write \(inInfra)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let allowed = screen.components(separatedBy: FakeClaude.editAllowed).count - 1
            try s.check(allowed == 2, "a second write allowed", got: s.tail(screen))
        }
    }

    /// claude changed api and web: Review of the workspace heads its files with those two projects, each
    /// against its base; infra, unchanged, is not there.
    private static func review(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        try await s.prepare("claude edits api/README.md and web/README.md") {
            for (project, text) in edits { try s.disk.write(text, to: "\(project)/README.md", in: group.folder) }
        }
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Review", in: window)
        }
        try await s.step("Click Review", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Review", in: window))
        } expect: {
            let rows = projectRows(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                rows,
                ["api vs main", "web vs main"],
                "the projects in CHANGED FILES"
            )
            _ = try s.ui.changedFileRow("api/README.md", in: window)
            _ = try s.ui.changedFileRow("web/README.md", in: window)
            // Before any commit Merge counts the projects with changes: infra has none.
            _ = try s.ui.button("Merge 2 projects…", in: window)
        }
        await s.shot("review", of: window)
        try await pickProject(project: project, workspace: workspace, window: window, s: s)
        try await unversioned(project: project, workspace: workspace, window: window, s: s)
    }

    /// `All projects ▾` in the row of CHANGED FILES lists the workspace's projects; web picked, CHANGED FILES holds its files
    /// alone, without its row, while Merge stays the workspace's; All projects brings both rows back.
    private static func pickProject(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let web = try s.found(group.members.first { $0.project.lastPathComponent == "web" }, "web")
        let branch = try await s.disk.currentBranch(of: web.worktree)
        try await s.step("Click All projects ▾ by CHANGED FILES") {
            try s.user.press(try s.ui.projectPicker(in: window))
        } expect: {
            for title in ["All projects", "api", "web", "infra"] { _ = try s.ui.menuItem(title, in: window) }
            // Both projects compare with main: the vs side names it, without a list of its own.
            try ScenarioCheckFailure.requireEqual(try s.ui.compareText(in: window), "\(branch) vs main", "the vs side")
        }
        await s.shot("project-picker", of: window)
        try await s.step("Click web") {
            try s.user.press(try s.ui.menuItem("web", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.projectPicker(in: window).title, "web", "the picker")
            try ScenarioCheckFailure.requireEqual(projectRows(in: window, s: s), [], "the project rows")
            let rows = s.ui.changedFileRows(in: window).map(\.name)
            try s.check(
                rows.contains { $0.hasPrefix("web/README.md · ") } && !rows.contains { $0.hasPrefix("api/") },
                "web/README.md alone in CHANGED FILES",
                got: rows.joined(separator: " | ")
            )
            try ScenarioCheckFailure.requireEqual(try s.ui.compareText(in: window), "\(branch) vs main", "the vs side")
            _ = try s.ui.button("Merge 2 projects…", in: window)
        }
        await s.shot("review-web", of: window)
        try await s.step("Click web ▾ by CHANGED FILES") {
            try s.user.press(try s.ui.projectPicker(in: window))
        } expect: {
            _ = try s.ui.menuItem("All projects", in: window)
        }
        try await s.step("Click All projects") {
            try s.user.press(try s.ui.menuItem("All projects", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                projectRows(in: window, s: s),
                ["api vs main", "web vs main"],
                "the projects in CHANGED FILES"
            )
        }
    }

    /// New files in web and infra: CHANGED FILES still heads api and web alone, and one UNVERSIONED below them
    /// heads infra and web in the folder's order, web's row folding apart from its row above; the files go again
    /// before Commit….
    private static func unversioned(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        let added = ["web/TODO.md", "infra/notes.md"]
        try await s.prepare("claude writes \(added.joined(separator: " and ")), new to git") {
            for path in added { try s.disk.write("# \(path)\n", to: path, in: group.folder) }
        }
        try await s.step("Look at CHANGED FILES and UNVERSIONED", within: .seconds(30)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                projectRows(in: window, s: s),
                ["api vs main", "web vs main"],
                "the projects in CHANGED FILES"
            )
            let rows = s.ui.changedFileRows(in: window).map(\.name)
            try ScenarioCheckFailure.requireEqual(rows.last, "Unversioned files", "the last row")
            _ = try s.ui.button("Merge 3 projects…", in: window)
        }
        try await s.step("Click UNVERSIONED") {
            let row = try s.found(
                s.ui.changedFileRows(in: window).first { $0.name == "Unversioned files" },
                "the UNVERSIONED row"
            )
            try s.user.click(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            let rows = s.ui.changedFileRows(in: window).map(\.name)
            let group = try s.found(rows.firstIndex(of: "Unversioned files"), "the UNVERSIONED row")
            try ScenarioCheckFailure.requireEqual(
                Array(rows[(group + 1)...]),
                [
                    "Unversioned files in infra", "infra/notes.md · not in git", "Unversioned files in web",
                    "web/TODO.md · not in git",
                ],
                "the rows of UNVERSIONED"
            )
            try ScenarioCheckFailure.requireEqual(
                projectRows(in: window, s: s),
                ["api vs main", "web vs main"],
                "the projects in CHANGED FILES"
            )
        }
        await s.shot("review-unversioned", of: window)
        try await s.step("Click infra/notes.md", within: .seconds(30)) {
            let row = try s.ui.changedFileRow("infra/notes.md", in: window)
            try s.user.click(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            let review = try s.found(s.app.store.reviews?.store(for: project), "the folder's review")
            try ScenarioCheckFailure.requireEqual(review.selection?.file.path, "infra/notes.md", "the file shown")
            try ScenarioCheckFailure.requireEqual(try s.ui.diffHeader(in: window).name, "notes.md", "the name over it")
        }
        try await s.step("Click the chevron of web in UNVERSIONED") {
            let row = try s.found(
                s.ui.changedFileRows(in: window).first { $0.name == "Unversioned files in web" },
                "web's row in UNVERSIONED"
            )
            let frame = try s.found(row.object.accessibilityFrameInParentSpace?(), "the frame of web's row")
            var spot = try UIProbe.spot(of: row)
            // The chevron: 8 past the row's start, 10 wide.
            spot.x += 12 - frame.width / 2
            try s.user.click(at: spot, in: window)
        } expect: {
            let rows = s.ui.changedFileRows(in: window).map(\.name)
            let said = rows.joined(separator: " | ")
            try s.check(!rows.contains("web/TODO.md · not in git"), "web's new file folded away", got: said)
            try s.check(rows.contains("web/README.md · modified"), "web's README.md in CHANGED FILES", got: said)
            try s.check(rows.contains("infra/notes.md · not in git"), "infra's new file still shown", got: said)
        }
        try await s.prepare("claude deletes \(added.joined(separator: " and ")) again") {
            for path in added { try FileManager.default.removeItem(at: group.folder.appending(path: path)) }
        }
        try await s.step("Look at CHANGED FILES without UNVERSIONED", within: .seconds(30)) {
        } expect: {
            let rows = s.ui.changedFileRows(in: window).map(\.name)
            try s.check(!rows.contains("Unversioned files"), "no UNVERSIONED", got: rows.joined(separator: " | "))
            _ = try s.ui.button("Merge 2 projects…", in: window)
        }
    }

    /// ⌘K in Review: the files under their projects, one message, a commit in api and one in web.
    private static func commit(
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let group = try s.found(project.groups.workspaceGroup(of: workspace), "the record of \(workspace.name)")
        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            for name in ["api", "web"] {
                _ = try s.ui.label(name, in: window, inside: dialog)
            }
            _ = try s.ui.button("Commit 2 files", in: window, inside: dialog)
        }
        try await s.step("Type the message “\(message)”") {
            s.user.type(message, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try s.ui.button("Commit 2 files", in: window, inside: dialog)
            try s.check(commit.isEnabled, "Commit enabled", got: "disabled")
        }
        await s.shot("commit", of: window)

        var notice = false
        try await s.step("Click Commit 2 files", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Commit 2 files", in: window, inside: dialog))
        } expect: {
            notice = notice || !s.ui.labels("Committed in 2 projects", in: window).isEmpty
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            for name in ["api", "web"] {
                let member = try s.found(group.members.first { $0.project.lastPathComponent == name }, name)
                let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: member.worktree)
                try ScenarioCheckFailure.requireEqual(subject, message, "\(name)'s last commit")
                let files = try await s.disk.git(["show", "--name-only", "--format=", "HEAD"], in: member.worktree)
                try ScenarioCheckFailure.requireEqual(files, "README.md", "the files of \(name)'s commit")
            }
            let infra = try s.found(group.members.first { $0.project.lastPathComponent == "infra" }, "infra")
            let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: infra.worktree)
            try ScenarioCheckFailure.requireEqual(subject, start("infra"), "infra's last commit")
            try s.check(notice, "the notice “Committed in 2 projects”", got: "none seen")
            // Review reads the commits: nothing uncommitted is left, Merge takes the two projects.
            let merge = try s.ui.button("Merge 2 projects…", in: window)
            try s.check(merge.isEnabled, "Merge 2 projects… enabled", got: "disabled")
        }
    }

    /// web's main changed README.md too: Merge 2 projects… stops on the conflict in web before touching any
    /// project, the dialog names web, and the last line of the panel says Conflict, the
    /// whole of it in the tooltip, with Ask claude to resolve and Resolve myself; the target's dot says merge stopped.
    private static func mergeConflict(
        root: URL,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        let heads = try await s.prepare("web's main gets a README.md of its own") {
            try await s.disk.commit("Describe web", writing: ["README.md": "# web\nthe shop\n"], in: web)
            return (api: try await s.disk.hash(in: api), web: try await s.disk.hash(in: web))
        }
        let title = "Merge \(workspace.name)"
        try await s.step("Click Merge 2 projects…") {
            try s.user.press(try s.ui.button("Merge 2 projects…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            _ = try s.ui.label(
                "All or nothing: a conflict in one project stops the merge and puts every project back as it was. "
                    + "infra has no commits and is left out.",
                in: window,
                inside: dialog
            )
            for name in ["api", "web"] { _ = try s.ui.label(name, in: window, inside: dialog) }
            _ = try s.ui.button("Merge 2 projects", in: window, inside: dialog)
        }
        await s.shot("merge", of: window)

        try await s.step("Click Merge 2 projects: web conflicts", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Merge 2 projects", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            let texts = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.contains("changed the same lines in web") && $0.contains("Nothing was merged") },
                "the conflict named in web, nothing merged",
                got: texts.joined(separator: " | ")
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: api), heads.api, "api's main")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: web), heads.web, "web's main")
            for repo in [api, web] {
                let status = try await s.disk.porcelainStatus(of: repo)
                try ScenarioCheckFailure.requireEqual(status, "", "the status of \(repo.lastPathComponent)")
            }
        }
        await s.shot("merge-conflict", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Can’t merge cleanly", in: window) == nil, "the dialog closed", got: "open")
            let line = try s.ui.finishLine(in: window)
            try ScenarioCheckFailure.requireEqual(line.text, "Conflict", "the words of the panel's last line")
            let sentence = "Merge stopped: conflict in web/README.md · api not merged"
            try ScenarioCheckFailure.requireEqual(line.hint, sentence, "its tooltip")
            try s.ui.statusDot("merge stopped", in: window, inside: try s.ui.reviewTargetChip(in: window))
            let ask = try s.ui.finishButton(in: window).main
            try ScenarioCheckFailure.requireEqual(ask.title, "Ask ✻ claude to resolve", "the button of the line")
        }
        await s.shot("merge-stopped", of: window)

        try await s.step("Click ⌄ beside Ask ✻ claude to resolve") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            try ScenarioCheckFailure.requireEqual(s.ui.menuTitles(in: window), ["Resolve myself"], "its menu")
        }
        await s.shot("merge-stopped-menu", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuTitles(in: window).isEmpty, "the menu closed", got: "still open")
        }
    }

    /// web's main drops its change: Merge 2 projects… from the row's menu merges api and web, each into its
    /// own main; infra, without commits, stays out; the panel's last line then says where each went.
    private static func merge(
        root: URL,
        project: ProjectStore,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        let infra = root.appending(path: "infra", directoryHint: .isDirectory)
        let infraHead = try await s.prepare("web's main drops its README.md change") {
            try await s.disk.git(["reset", "-q", "--hard", "HEAD~1"], in: web)
            return try await s.disk.hash(in: infra)
        }
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Merge 2 projects…", in: window)
        }
        let title = "Merge \(workspace.name)"
        try await s.step("Click Merge 2 projects…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Merge 2 projects…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            _ = try s.ui.button("Merge 2 projects", in: window, inside: dialog)
            _ = try s.ui.button("Merge commit", in: window, inside: dialog)
            _ = try s.ui.button("Squash", in: window, inside: dialog)
            let rebase = try s.ui.button("Rebase", in: window, inside: dialog)
            try s.check(!rebase.isEnabled, "Rebase disabled: it can't be put back", got: "enabled")
        }
        var notice = false
        try await s.step("Click Merge 2 projects", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Merge 2 projects", in: window, inside: dialog))
        } expect: {
            notice = notice || !s.ui.labels("Merged \(workspace.name)", in: window).isEmpty
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "open")
            for (name, text) in edits {
                let repo = root.appending(path: name, directoryHint: .isDirectory)
                try ScenarioCheckFailure.requireEqual(
                    try s.disk.read("README.md", in: repo),
                    text,
                    "\(name)'s README.md"
                )
                let parents = try await s.disk.parents(in: repo)
                try s.check(parents.count == 2, "a merge commit on \(name)'s main", got: "\(parents.count) parents")
            }
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: infra), infraHead, "infra's main")
            try s.check(workspace.isMerged, "\(workspace.name) marked merged", got: "not merged")
            try s.check(notice, "the notice “Merged \(workspace.name)”", got: "none seen")
            // The longer note leaves less room: a label goes, the count of the rest stays.
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            let texts = UIProbe.subtree(row).compactMap { $0 as? NSTextField }
                .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
            try s.check(
                texts.contains { $0.hasPrefix("+") && Int($0.dropFirst()) != nil },
                "+N on the row",
                got: texts.joined(separator: " | ")
            )
        }
        await s.shot("merged", of: window)

        try await s.step("Look at the Changes panel") {
        } expect: {
            let line = try s.ui.finishLine(in: window)
            try s.check(
                line.text != nil && line.hint == "merged · api → main, web → main",
                "“merged · api → main, web → main” under the files",
                got: "\(line)"
            )
            _ = try s.ui.label("Everything in \(workspace.name) is in main now.", in: window)
            _ = try s.ui.button("Delete workspace…", in: window)
        }
        await s.shot("merged-review", of: window)
        try await s.step("Click Delete workspace… under the files", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Delete workspace…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Delete workspace", in: window)
        }
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "open")
        }
    }

    /// ⌘9 reads every project's commits; Project › infra keeps infra's.
    private static func gitLog(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘9 (Git Log)", within: .seconds(30)) {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            _ = try s.ui.filterChip("Project", in: window)
            let names = try commits(in: window, s: s)
            for name in projects {
                try s.check(
                    names.contains(start(name)),
                    "“\(start(name))” in the log",
                    got: names.joined(separator: " | ")
                )
            }
            try s.check(names.contains(message), "“\(message)” in the log", got: names.joined(separator: " | "))
        }
        try await s.step("Click the Project filter") {
            try s.user.press(try s.ui.filterChip("Project", in: window))
        } expect: {
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Project", in: window), "the Project popover")
            try ScenarioCheckFailure.requireEqual(
                rows.map(\.name),
                ["All projects"] + project.repository.projects.map(\.name),
                "the Project popover's rows"
            )
        }
        try await s.step("Press infra") {
            try s.user.press(try s.ui.drawnRow("infra", inListLabeled: "Project", in: window))
        } expect: {
            let row = try s.ui.drawnRow("infra", inListLabeled: "Project", in: window)
            try s.check(row.value?.hasPrefix("checked") == true, "infra checked", got: row.value ?? "no value")
            _ = try s.ui.label("infra", in: window, inside: try s.ui.filterChip("Project", in: window))
            try ScenarioCheckFailure.requireEqual(try commits(in: window, s: s), [start("infra")], "the commits shown")
        }
        await s.shot("git-log-project", of: window)
    }

    /// The first commit of the project `name`, as ``DiskProbe/makeRepository(_:)`` names it.
    static func start(_ name: String) -> String {
        "Start \(rootName)/\(name)"
    }

    // MARK: - Looking

    /// What VoiceOver reads on the project rows of CHANGED FILES, top to bottom: `api vs main`.
    static func projectRows(in window: NSWindow, s: ScenarioContext) -> [String] {
        let labels = s.ui.changedFileRows(in: window).map(\.name)
        return labels.filter { label in projects.contains { label == $0 || label.hasPrefix("\($0) vs ") } }
    }

    private static func commits(in window: NSWindow, s: ScenarioContext) throws -> [String] {
        try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits").map(\.name)
    }

    /// The same folder, links and `/private` resolved.
    static func same(_ first: URL, _ second: URL) -> Bool {
        PathKey.normalized(first) == PathKey.normalized(second)
    }
}
#endif
