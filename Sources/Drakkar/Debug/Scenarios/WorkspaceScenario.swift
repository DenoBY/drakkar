#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A repository opened with a claude tab, a workspace from the New workspace form, then deleted from
/// its row's menu.
///
/// The first New workspace of the project asks "Set up workspaces for shop?"; Nothing to set up makes
/// the workspace and marks the project, so the last ⌘N makes one without asking.
///
/// Delete closes the workspace's tabs, ends claude and moves the worktree folder to the trash: git keeps the
/// entry, marked `drakkar-trashed` and prunable, and the branch until the trash is purged (Undo lasts two minutes),
/// so the scenario checks the trash rather than waiting for the purge. Undo in the notice brings the folder back and
/// opens claude's tab again, the same pane with its session, its claude stopped.
enum WorkspaceScenario {
    static let name = "fix-login"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AgentLaunchers.swift",
            "Sources/DrakkarState/App/ProjectPicker.swift",
            "Sources/DrakkarState/App/ProjectsTelling.swift",
            "Sources/DrakkarModel/Worktrees/",
            // A new workspace waits for the host's worktree add to its end.
            "Sources/DrakkarModel/Process/ChangeToItsEnd.swift",
            "Sources/DrakkarTerminal/",
            "Sources/DrakkarUI/Welcome/",
            "Sources/DrakkarUI/Components/TabDragging.swift",
            "Sources/DrakkarState/App/WelcomeStore.swift",
            "Sources/DrakkarState/App/AppStore+Welcome.swift",
            "Sources/DrakkarState/Project/Creation/BranchCheck.swift",
            "Sources/DrakkarState/Project/Creation/NewWorkspaceForm.swift",
            "Sources/DrakkarUI/Dialogs/NewWorkspaceFormLines.swift",
            "Sources/DrakkarUI/Dialogs/NewWorkspaceDialog.swift",
            "Sources/DrakkarUI/Dialogs/NewWorkspaceParts.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Form.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Children.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+MergedChildren.swift",
            "Sources/DrakkarState/Review/HostDeletes+MergedChildren.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Worktrees.swift",
            "Sources/DrakkarUI/Components/FinderPaths.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+RowMenu.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+RowMenu.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Delete.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+AgentDelete.swift",
            "Sources/DrakkarUI/Window/ProjectPickerMenu.swift",
            "Sources/DrakkarUI/Components/KeyHintLine.swift",
            "Scripts/fake-claude.sh",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoScenario.swift",
            // This Mac's host beyond the handshake, which every scenario goes through.
            "Sources/DrakkarProtocol/",
            "Sources/DrakkarHost/",
            "Sources/DrakkarHostDarwin/",
            "Sources/DrakkarModel/Hosts/",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Open a repository: this Mac online, its host names the project to a paired device; + lists it in OPEN PROJECTS, a search shows Esc clear, Esc "
            + "clears it and Esc again closes; New Claude tab runs the stand-in claude, branch main; New workspace "
            + "fix-login from the form, ↵ in its name field: Set up workspaces for shop? answered Nothing to set up; worktree, branch, "
            + "row, tab; the lit row, no tooltip; an agent's workspace listed in WORKSPACES; claude deletes another "
            + "with delete_workspace, refused while its agent starts; claude in fix-login leaves tail | ugrep running; "
            + "Delete asks nothing for it, ↵ does not confirm, ⌘↵ stops it, moves fix-login to the trash, closes "
            + "claude's tab and ends claude; Undo in the notice opens the tab again with claude stopped; the next ⌘N "
            + "does not ask; its workspace's row without its tab offers Resume Claude first, which resumes the "
            + "folder's past session"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Look at this Mac") {
        } expect: {
            let state = await s.app.store.machines.thisMac.client.state
            var online = false
            if case .connected(_, .compatible) = state { online = true }
            try s.check(online, "this Mac online", got: "\(state)")
        }

        try await s.step("Ask this Mac's host for the projects, as a paired device does") {
        } expect: {
            try await hostTellsTheProject("shop", s: s)
        }

        await s.shot("opened", of: window)

        try await projectPicker(window: window, s: s)

        var claude: PaneModel?
        try await s.step("Click New Claude tab") {
            try s.user.press(try s.ui.button("New Claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            try ScenarioCheckFailure.requireEqual(project.mainTabs.count, 1, "the tabs of your branch")
            // Its only tab is in front: the YOUR BRANCH row is lit as a workspace row is.
            try s.check(try mainRow(in: window, s: s).isAccessibilitySelected(), "the main row lit", got: "not lit")
            claude = pane
        }

        try await s.step("Type a prompt to claude") {
            s.user.type("hello\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: try s.found(claude, "the claude pane"))
            try s.check(screen.contains("hello"), "the prompt on screen", got: s.tail(screen))
            try s.check(screen.contains(FakeClaude.reply), "claude's answer on screen", got: s.tail(screen))
        }

        try await s.step("Look at the branch in the sidebar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.main.branch, "main", "the branch of the main checkout")
            _ = try s.ui.label("main", in: window)
            let current = try await s.disk.git(["branch", "--show-current"], in: repo)
            try ScenarioCheckFailure.requireEqual(current, "main", "git's current branch")
        }
        await s.shot("claude-tab", of: window)

        try await s.step("Press ⇧⌘N (New Workspace with Options…)") {
            try s.user.press("N", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog("New workspace", in: window)
            try s.check(
                window.firstResponder is NSTextView,
                "the name field focused",
                got: "\(window.firstResponder.map { type(of: $0) } as Any)"
            )
        }

        try await s.step("Type \(name) as the branch name") {
            s.user.type(name, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("New workspace", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, name, "the name field")
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(create.isEnabled, "Create workspace enabled", got: "disabled")
            // New workspace confirms on ↵, from its name field too.
            _ = try s.ui.label("↵ create · Esc cancel", in: window, inside: dialog)
        }
        await s.shot("new-workspace", of: window)

        try await s.step("Press ↵ in the name field") {
            s.user.type("\n", in: window)
        } expect: {
            // shop was never set up: the first New workspace asks first.
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label("New workspaces get only your branch and synced files.", in: window, inside: dialog)
            _ = try s.ui.button("Nothing to set up", in: window, inside: dialog)
            _ = try s.ui.button("Set up…", in: window, inside: dialog)
            try s.check(project.workspaces.isEmpty, "no workspace made before the answer", got: "one made")
        }
        await s.shot("setup-question", of: window)

        var workspace: WorkspaceModel?
        var workspaceClaude: PaneModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            let made = try s.found(
                project.workspaces.first { isFixLogin($0.branch) },
                "a workspace on a \(name) branch",
                got: "workspaces: \(project.workspaces.map { $0.branch ?? $0.folderName })"
            )
            let listed = try await s.disk.worktrees(of: repo)
            try s.check(
                listed.contains { same($0.path, made.path) && $0.branch == made.branch },
                "git worktree list to hold \(made.path.path(percentEncoded: false))",
                got: listed.map(\.path.lastPathComponent).joined(separator: ", ")
            )
            let branches = try await s.disk.branches(of: repo)
            try s.check(branches.contains { isFixLogin($0) }, "a \(name) branch", got: branches.joined(separator: ", "))
            _ = try s.ui.workspaceRow(name, in: window)
            let tab = try s.found(
                project.tabs.first { same($0.workspacePath, made.path) },
                "a tab of the workspace",
                got: "tabs of \(project.tabs.map(\.workspacePath.lastPathComponent))"
            )
            try s.check(tab.primaryKind == .claude, "a claude tab in it", got: "a \(tab.primaryKind) tab")
            try s.check(project.activeTabID == tab.id, "its tab in front", got: "another tab")
            try s.requireInsideRoot(made.path, "the workspace folder")
            workspace = made
            workspaceClaude = try s.found(tab.agentPane, "the claude pane of the workspace")
        }
        await s.shot("created", of: window)
        let made = try s.found(workspace, "the new workspace")
        let branch = try s.found(made.branch, "the workspace's branch")
        let pane = try s.found(workspaceClaude, "the claude pane of the workspace")

        // Not the user's path: a press on a tab runs its own `nextEvent` loop until the mouse is up, so a
        // mouseDown sent here would hang the main thread. The strip's preview drags as the mouse would.
        let workspaceTab = try s.found(project.tabs.first { same($0.workspacePath, made.path) }, "the tab of \(name)")
        let order = project.openTabs.map(\.id)
        // Both tabs may be named claude: the workspace's is the second, after the one of your branch.
        let places = try s.ui.tabStrip(in: window).tabs.map { $0.frame.minX }
        try s.check(places.count == 2, "two tabs, one of your branch and one of \(name)", got: "\(places.count)")
        @MainActor func requirePlaces(_ dragged: CGFloat, _ what: String) throws(ScenarioCheckFailure) {
            let tabs = try s.ui.tabStrip(in: window).tabs.map { $0.frame.minX }
            try s.check(tabs.count == 2, "two tabs", got: "\(tabs.count)")
            try s.check(abs(tabs[0] - places[0]) < 0.5, "the tab of your branch in its place", got: "\(tabs[0])")
            try s.check(abs(tabs[1] - dragged) < 0.5, what, got: "x \(tabs[1]), its place \(places[1])")
        }

        try await s.step("Drag the \(name) tab left past the main tabs") {
            try s.ui.tabStrip(in: window).strip.previewTabDrag(of: workspaceTab, by: -120)
        } expect: {
            // Alone in its group, it pulls stiffly over the tab of your branch, 24 points at most.
            try requirePlaces(places[1] - 24, "the \(name) tab 24 points left of its place")
        }
        await s.shot("tab-resist", of: window)

        try await s.step("Drag the \(name) tab right past the end of the strip") {
            try s.ui.tabStrip(in: window).strip.previewTabDrag(of: workspaceTab, by: 120)
        } expect: {
            try requirePlaces(places[1], "the \(name) tab in its place at the strip's end")
        }

        try await s.step("Pull the \(name) tab left again and let go as Esc does") {
            let strip = try s.ui.tabStrip(in: window).strip
            strip.previewTabDrag(of: workspaceTab, by: -120)
            strip.cancelTabDrag()
        } expect: {
            // It springs back, and the drag ends at once: nothing waits for the slide, which a window off
            // the current Space never plays.
            try requirePlaces(places[1], "the \(name) tab back in its place")
            try ScenarioCheckFailure.requireEqual(project.openTabs.map(\.id), order, "the order of the tabs")
        }

        try await s.step("Look at the \(name) row") {
        } expect: {
            let row = try s.ui.workspaceRow(name, in: window)
            try s.check(row.isAccessibilitySelected(), "the \(name) row lit, its tab in front", got: "not lit")
            try s.check(!(try mainRow(in: window, s: s).isAccessibilitySelected()), "the main row not lit", got: "lit")
            try s.check(row.toolTip == nil, "no tooltip on the row", got: row.toolTip ?? "")
        }

        try await s.step("Click the main row under YOUR BRANCH") {
            try s.user.press(try mainRow(in: window, s: s))
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(same(tab.workspacePath, project.main.path), "the tab of your branch in front", got: "another")
            try s.check(try mainRow(in: window, s: s).isAccessibilitySelected(), "the main row lit", got: "not lit")
            let row = try s.ui.workspaceRow(name, in: window)
            try s.check(!row.isAccessibilitySelected(), "\(name) not lit", got: "lit")
        }
        await s.shot("main-lit", of: window)

        let agentMade = "order-history"
        let agentDeleted = "order-export"
        try await s.prepare("The claude in your branch asks Drakkar for workspaces \(agentMade) and \(agentDeleted)") {
            let agent = try s.found(claude, "the claude pane of your branch").kind
            let requests = [
                ChildWorkspaceRequest(task: "Show the order history", name: agentMade, type: "feature", agent: agent),
                ChildWorkspaceRequest(task: "Export the orders", name: agentDeleted, type: "feature", agent: agent),
            ]
            let results = await project.creations.newChildWorkspaces(
                parent: project.main,
                requests: requests,
                notifies: false
            )
            try s.check(results.count == 2, "two results", got: "\(results.count)")
        }
        try await s.step("Look at the WORKSPACES section", within: .seconds(30)) {
        } expect: {
            // Made and started: its agent's tab opens in the background, the rows stop moving.
            try s.check(project.creations.pending.isEmpty, "nothing being created", got: "still creating")
            let child = try s.found(
                project.workspaces.first { $0.branch?.hasSuffix(agentMade) == true },
                "the workspace \(agentMade)"
            )
            try s.check(!project.isPreparing(child), "\(agentMade) set up", got: "still preparing")
            try s.check(project.tabState.tab(for: child) != nil, "a tab of \(agentMade)", got: "none yet")
            let front = project.activeTab.map { same($0.workspacePath, project.main.path) } ?? false
            try s.check(front, "your branch still in front", got: "another tab")
            let row = try s.ui.workspaceRow(agentMade, in: window)
            let texts = UIProbe.subtree(row).compactMap { ($0 as? NSTextField)?.stringValue }
            // Who made a workspace is not shown: no "by Claude", and the note has no agent's name.
            let namesAgent = texts.contains { $0.contains("by Claude") || $0.hasPrefix("Claude · ") }
            try s.check(!namesAgent, "no agent's name on the row", got: texts.joined(separator: ", "))
            // Listed in WORKSPACES like fix-login, not under YOUR BRANCH.
            let title = try s.found(sectionTitle("WORKSPACES", in: window, s: s), "the WORKSPACES title")
            let sidebar = try s.found(title.enclosingScrollView?.documentView, "the sidebar")
            let titleY = title.convert(title.bounds, to: sidebar).minY
            let rowY = row.convert(row.bounds, to: sidebar).minY
            try s.check(rowY > titleY, "\(agentMade) under the WORKSPACES title", got: "above it")
            let agentName = try s.found(nameLabel(agentMade, in: row), "the name on the row")
            let fixLogin = try s.ui.workspaceRow(name, in: window)
            let fixName = try s.found(nameLabel(name, in: fixLogin), "the name on the \(name) row")
            try ScenarioCheckFailure.requireEqual(
                agentName.convert(agentName.bounds, to: sidebar).minX,
                fixName.convert(fixName.bounds, to: sidebar).minX,
                "the indent of \(agentMade), the same as \(name)'s"
            )
            try s.check(row.toolTip == nil, "no tooltip on the row", got: row.toolTip ?? "")
        }
        await s.shot("agent-workspace", of: window)
        let mainClaude = try s.found(claude, "the claude pane of your branch")
        try await deleteByAgent(agentDeleted, claude: mainClaude, project: project, window: window, s: s)
        try await forgetMissing(agentMade, project: project, window: window, s: s)

        let claudeHome = ClaudeFolders(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
        let session = try s.found(pane.sessionID, "the session of the workspace's claude")
        try await s.prepare("The claude of \(name) answered: its turn is over and its transcript is on disk") {
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
            try writeTranscript(session, cwd: made.path, in: claudeHome)
        }

        try await s.step("Click the \(name) row") {
            try s.user.press(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(tab.agentPane === pane, "the tab of \(name) in front", got: "another")
            try s.check(
                try s.ui.workspaceRow(name, in: window).isAccessibilitySelected(),
                "\(name) lit",
                got: "not lit"
            )
            try s.requireTyping(into: pane, in: window)
        }

        let leftBehind = try await leaveRunning(in: pane, window: window, s: s)
        let claudeProcess = try s.found(try s.ui.terminal(of: pane).foregroundProcessID, "claude's process")

        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("tab closes", in: window, inside: dialog)
            // What claude left running asks nothing: Delete stops it first, and the plan says so.
            _ = try s.ui.button("Delete workspace", in: window, inside: dialog)
            _ = try s.ui.label("ugrep", in: window, inside: dialog)
            let ugrep = try s.found(leftBehind.last, "the pid of ugrep")
            _ = try s.ui.label("left by an agent · stopped first (pid \(ugrep))", in: window, inside: dialog)
            _ = try s.ui.label("⌘↵ delete · Esc cancel", in: window, inside: dialog)
        }
        await s.shot("delete", of: window)

        try await s.step("Press ↵") {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            _ = try s.ui.requireDialog("Delete workspace", in: window)
            try s.check(s.disk.exists(made.path), "the worktree folder kept", got: "it is gone")
        }

        let commonDir = try await s.disk.commonDir(of: repo)
        try await s.step("Press ⌘↵ to delete", within: .seconds(30)) {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(made.path), "the worktree folder gone", got: "it is still there")
            try s.check(
                !project.workspaces.contains { same($0.path, made.path) },
                "no workspace \(name) in the project",
                got: "still listed"
            )
            try s.check(
                (try? s.ui.workspaceRow(name, in: window)) == nil,
                "no \(name) row in the sidebar",
                got: "the row"
            )
            let left = project.tabs.filter { same($0.workspacePath, made.path) }
            try s.check(left.isEmpty, "the workspace's tabs closed", got: "\(left.count) open")
            let running = leftBehind.filter(s.disk.isRunning)
            try s.check(running.isEmpty, "what claude left running stopped", got: "pids \(running) still run")
            try await requireTrashed(made.path, branch: branch, repo: repo, commonDir: commonDir, s: s)
        }
        await s.shot("deleted", of: window)
        try await s.requireEnded(claudeProcess)

        try await s.step("Click Undo in the notice", within: .seconds(30)) {
            let notice = try s.notice("\(made.name) deleted", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(s.disk.exists(made.path), "the worktree folder back", got: "still gone")
            let tab = try s.found(
                project.tabs.first { same($0.workspacePath, made.path) && $0.agentPane?.id == pane.id },
                "claude's tab of \(name) open again"
            )
            let back = try s.found(tab.agentPane, "its claude")
            try ScenarioCheckFailure.requireEqual(back.status, .stopped, "claude's status")
            try ScenarioCheckFailure.requireEqual(back.sessionID, session, "claude's session")
            try s.check(back.command == nil, "claude not started", got: "started")
        }
        await s.shot("undone", of: window)

        var quick: WorkspaceModel?
        try await s.step("Press ⌘N: the answered project does not ask again", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "no question", got: "“\(question)” asked again")
            let made = project.workspaces.filter { !isFixLogin($0.branch) && $0.branch?.hasSuffix(agentMade) != true }
            try s.check(made.count == 1, "a workspace made at once", got: "\(made.count)")
            quick = made.first
        }
        try await resumeFromRowMenu(try s.found(quick, "the workspace ⌘N made"), project: project, window: window, s: s)
    }

    /// The row of `workspace` without its tab offers its past session first: Resume claude opens claude on it.
    private static func resumeFromRowMenu(
        _ workspace: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let past = UUID().uuidString.lowercased()
        try await s.step("Look at the \(workspace.name) tab", within: .seconds(30)) {
        } expect: {
            let tab = try s.found(project.tabState.tab(for: workspace), "the tab of \(workspace.name)")
            try s.check(project.activeTab === tab, "its tab in front", got: "another tab")
            try s.check(!project.isPreparing(workspace), "\(workspace.name) set up", got: "still preparing")
        }
        try await s.prepare("A past session of claude in \(workspace.name); its claude past its start") {
            let claudeHome = ClaudeFolders(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
            try writeTranscript(past, cwd: workspace.path, in: claudeHome)
            if let agent = project.tabState.tab(for: workspace)?.agentPane {
                s.app.store.handle(
                    ClaudeHookEvent(name: .sessionStart, sessionID: agent.sessionID ?? past, agentID: agent.agentID)
                )
            }
        }
        try await s.step("Press ⌘W", within: .seconds(30)) {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(project.tabState.tab(for: workspace) == nil, "no tab of \(workspace.name)", got: "still open")
            // The row the next step clicks, laid out with what it says without a tab.
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            _ = try s.ui.label("No tab open · click to open", in: window, inside: row)
        }
        try await s.step("Click the \(workspace.name) row") {
            try s.user.press(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try ScenarioCheckFailure.requireEqual(
                titles,
                ["Resume Claude", "New Claude tab", "New shell tab"],
                "the items of the row's menu"
            )
        }
        await s.shot("row-menu-resume", of: window)
        try await s.step("Click Resume Claude", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Resume Claude", in: window))
        } expect: {
            let tab = try s.found(project.tabState.tab(for: workspace), "a tab of \(workspace.name)")
            try s.check(project.activeTab === tab, "its tab in front", got: "another tab")
            let pane = try s.found(tab.agentPane, "claude in it")
            try ScenarioCheckFailure.requireEqual(pane.sessionID, past, "claude's session")
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Fake claude is ready"), "the stand-in up", got: text)
            try s.requireTyping(into: pane, in: window)
        }
        let record = s.root.url.appending(path: "resume-arguments")
        try await s.step("Have claude write down how it was started") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
        } expect: {
            let text = try String(contentsOf: record, encoding: .utf8)
            let arguments = text.split(separator: "\n").map(String.init)
            let resume = try s.found(arguments.firstIndex(of: "--resume"), "--resume", got: "\(arguments)")
            try s.check(
                arguments.indices.contains(resume + 1) && arguments[resume + 1] == past,
                "--resume \(past)",
                got: "\(arguments)"
            )
        }
    }

    /// The claude in your branch deletes `name`, a workspace an agent made, as the user asked:
    /// `delete_workspace` is refused while that workspace's agent starts, its `SessionStart` included, then
    /// deletes it with its branch once the agent has done its task.
    private static func deleteByAgent(
        _ name: String,
        claude: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(
            project.workspaces.first { $0.branch?.hasSuffix(name) == true },
            "the workspace \(name)"
        )
        let agent = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the agent of \(name)")
        let call = "mcp \(DrakkarMCPTools.deleteWorkspace) {\"workspace\":\"\(name)\"}\n"
        try await s.step("Look at claude in your branch") {
        } expect: {
            try s.requireTyping(into: claude, in: window)
        }
        try await s.step(
            "The user asks claude to delete \(name) while its agent starts: claude calls delete_workspace",
            within: .seconds(30)
        ) {
            s.user.type(call, in: window)
        } expect: {
            // The answer may be wrapped by the terminal.
            let screen = try s.ui.screen(of: claude).replacingOccurrences(of: "\n", with: "")
            let refused = "Not deleted: \(name)'s agent is still working."
            try s.check(screen.contains(refused), "the refusal in claude's pane", got: s.tail(screen))
            try s.check(s.disk.exists(workspace.path), "\(name) still there", got: "gone")
        }
        try await s.prepare("The agent of \(name) has started; its task is not submitted yet") {
            s.app.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: agent.sessionID ?? name, agentID: agent.agentID)
            )
        }
        try await s.step("claude calls delete_workspace again: its agent still starts", within: .seconds(30)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: claude).replacingOccurrences(of: "\n", with: "")
            let refused = "Not deleted: \(name)'s agent is still working."
            try s.check(
                screen.components(separatedBy: refused).count == 3,
                "a second refusal in claude's pane",
                got: s.tail(screen)
            )
            try s.check(s.disk.exists(workspace.path), "\(name) still there", got: "gone")
        }
        try await s.prepare("The agent of \(name) has done its task") {
            s.app.store.handle(
                ClaudeHookEvent(name: .userPromptSubmit, sessionID: agent.sessionID ?? name, agentID: agent.agentID)
            )
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: agent.sessionID ?? name, agentID: agent.agentID))
        }
        try await s.step("claude calls delete_workspace once more", within: .seconds(30)) {
            s.user.type(call, in: window)
        } expect: {
            let screen = try s.ui.screen(of: claude).replacingOccurrences(of: "\n", with: "")
            let deleted = "Deleted \(name) with its branch; the user can undo it in Drakkar for 2 minutes."
            try s.check(screen.contains(deleted), "the answer in claude's pane", got: s.tail(screen))
            try s.check(!s.disk.exists(workspace.path), "the folder of \(name) gone", got: "still there")
            try s.check(!project.workspaces.contains { $0 === workspace }, "no \(name) row", got: "still listed")
            try s.check(!project.tabs.contains { $0.agentPane === agent }, "its agent's tab closed", got: "still open")
        }
    }

    /// claude in front leaves `tail -f … | ugrep …` running, as its Bash tool does with a command ending in
    /// `&`: the shell that started it ends, and launchd keeps both, with the pane's token.
    ///
    /// - Returns: The pids of `tail` and `ugrep`.
    private static func leaveRunning(in pane: PaneModel, window: NSWindow, s: ScenarioContext) async throws
        -> [Int32]
    {
        // Claude Code's grep is its own program: macOS reads the environment of no Apple program.
        let ugrep = try await s.prepare("Install ugrep as a program of its own") {
            try await s.disk.signedCopy(
                of: URL(filePath: "/bin/sleep"),
                as: "ugrep",
                in: s.root.url.appending(path: "bin", directoryHint: .isDirectory)
            )
        }
        var pids: [Int32] = []
        try await s.step("claude leaves tail -f … | ugrep … running in the background", within: .seconds(30)) {
            s.user.type("bg tail -f /dev/null | \(ugrep.path(percentEncoded: false)) 600\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let line = try s.found(
                screen.split(separator: "\n").last { $0.hasPrefix(FakeClaude.leftRunning) },
                "what claude left running",
                got: s.tail(screen)
            )
            let found = line.dropFirst(FakeClaude.leftRunning.count).split(separator: " ").compactMap { Int32($0) }
            try s.check(found.count == 2, "the pids of tail and ugrep", got: String(line))
            for (pid, program) in zip(found, ["tail", ugrep.path(percentEncoded: false)]) {
                ScenarioChildren.shared.adopt(pid, program: program, root: s.root.url)
            }
            try s.check(found.allSatisfy(s.disk.isRunning), "both running", got: String(line))
            pids = found
        }
        return pids
    }

    /// The question before the first workspace of a project never set up.
    private static let question = "Set up workspaces for shop?"

    /// The folder of `name` deleted outside Drakkar: one block of name, `missing · folder not found` and
    /// Forget · Show where it was, its tab folded into it; Forget removes the row and closes the tab.
    private static func forgetMissing(
        _ name: String,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(
            project.workspaces.first { $0.branch?.hasSuffix(name) == true },
            "the workspace \(name)"
        )
        try await s.prepare("Delete the folder of \(name) in Finder") {
            try s.requireInsideRoot(workspace.path, "the workspace folder")
            try FileManager.default.removeItem(at: workspace.path)
            await project.refreshGit()
        }
        try await s.step("Look at the \(name) row", within: .seconds(30)) {
        } expect: {
            try s.check(workspace.availability == .missing, "\(name) missing", got: "present")
            let row = try s.ui.workspaceRow(name, in: window)
            let texts = UIProbe.subtree(row).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains("missing · folder not found"),
                "“missing · folder not found” on the row",
                got: texts.joined(separator: ", ")
            )
            // The row keeps its hidden Stop setup ×: only what shows counts.
            let links = UIProbe.subtree(row).compactMap { $0 as? ChromeButton }
                .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title)
            try ScenarioCheckFailure.requireEqual(links, ["Forget", "Show where it was"], "the links in the block")
            // The nearest folder still there on this Mac: the one the workspace was in.
            let shown = try s.ui.button("Show where it was", in: window, inside: row).toolTip ?? ""
            let above = PathKey.tilde(workspace.path.deletingLastPathComponent(), home: .homeDirectory)
            try s.check(shown.hasSuffix(above), "the hint names \(above)", got: shown)
            let nameX = try s.found(nameLabel(name, in: row), "the name on the row").frame.minX
            let forget = try s.ui.button("Forget", in: window, inside: row)
            try ScenarioCheckFailure.requireEqual(
                forget.convert(forget.bounds, to: row).minX,
                nameX,
                "the links' left edge, the name's"
            )
            // 4 above, the 18-point name line, the 16-point note, 2 apart from the 18-point links line, 4 under.
            let block = [4, 18, 16, 2, 18, 4].map(Scale.length).reduce(0, +)
            try ScenarioCheckFailure.requireEqual(row.frame.height, block, "the height of the block")
            try s.check(project.tabState.tab(for: workspace) != nil, "its tab still open", got: "closed")
            let tabRows = s.ui.views(in: window).filter { $0 is TabRowView }
            try s.check(tabRows.isEmpty, "no tab rows in the sidebar", got: "\(tabRows.count)")
        }
        await s.shot("missing", of: window)

        try await s.step("Click Forget in the \(name) block") {
            let row = try s.ui.workspaceRow(name, in: window)
            try s.user.press(try s.ui.button("Forget", in: window, inside: row))
        } expect: {
            let asked = s.ui.dialog("Forget", in: window) != nil
            let gone = (try? s.ui.workspaceRow(name, in: window)) == nil
            try s.check(asked || gone, "the Forget dialog or the row gone", got: "the row, no dialog")
        }
        if let dialog = s.ui.dialog("Forget", in: window) {
            try await s.step("Click Stop Claude") {
                try s.user.press(try s.ui.button("Stop Claude", in: window, inside: dialog))
            } expect: {
                try s.check(s.ui.dialog("Forget", in: window) == nil, "the dialog closed", got: "still open")
            }
        }
        try await s.step("Look at the WORKSPACES section after Forget") {
        } expect: {
            try s.check((try? s.ui.workspaceRow(name, in: window)) == nil, "no \(name) row", got: "the row")
            try s.check(!project.workspaces.contains { $0 === workspace }, "\(name) forgotten", got: "still listed")
            try s.check(project.tabState.tab(for: workspace) == nil, "its tab closed", got: "still open")
        }
    }

    /// The YOUR BRANCH row.
    private static func mainRow(in window: NSWindow, s: ScenarioContext) throws -> WorkspaceRowView {
        let row = s.ui.views(in: window).compactMap { $0 as? WorkspaceRowView }.first {
            $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
        }
        return try s.found(row, "the YOUR BRANCH row")
    }

    /// The section label of the Workspaces sidebar that reads `title`, such as `WORKSPACES`.
    private static func sectionTitle(_ title: String, in window: NSWindow, s: ScenarioContext) -> NSView? {
        s.ui.views(in: window).first { view in
            view is SectionLabel && UIProbe.subtree(view).contains { ($0 as? NSTextField)?.stringValue == title }
        }
    }

    /// The text field on `row` that reads `name`.
    private static func nameLabel(_ name: String, in row: NSView) -> NSTextField? {
        UIProbe.subtree(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == name }
    }

    private static func isFixLogin(_ branch: String?) -> Bool {
        branch == name || branch?.hasSuffix("/\(name)") == true
    }

    private static func same(_ first: URL, _ second: URL) -> Bool { MultiRepoScenario.same(first, second) }

    /// Writes the transcript of `session` as Claude Code does, a prompt and its answer, where sessions
    /// that ran in `cwd` go.
    static func writeTranscript(_ session: String, cwd: URL, in claude: ClaudeFolders) throws {
        let path = PathKey.plain(cwd)
        let folder = claude.projects.appending(path: ProjectFolderName.encode(path), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = Date.now.addingTimeInterval(-120)
        let user: [String: Any] = [
            "type": "user", "uuid": "u-1", "parentUuid": NSNull(), "sessionId": session,
            "timestamp": stamp(started), "cwd": path, "entrypoint": "cli",
            "message": ["role": "user", "content": "update the README"],
        ]
        let assistant: [String: Any] = [
            "type": "assistant", "uuid": "a-1", "parentUuid": "u-1", "sessionId": session,
            "timestamp": stamp(started.addingTimeInterval(60)), "cwd": path,
            "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Done."]]],
        ]
        var file = Data()
        for record in [user, assistant] {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: folder.appending(path: "\(session).jsonl"))
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Checks that the worktree went to the trash as Delete does it: git's entry marked trashed and prunable,
    /// the folder in a trash folder, the branch kept for the purge.
    private static func requireTrashed(
        _ path: URL,
        branch: String,
        repo: URL,
        commonDir: URL,
        s: ScenarioContext
    ) async throws {
        let listed = try await s.disk.worktrees(of: repo)
        let entry = listed.first { same($0.path, path) }
        try s.check(entry?.isPrunable != false, "git's entry gone or prunable", got: "a live entry")
        let entries = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: entries.path(percentEncoded: false))) ?? []
        let marks = ids.map { entries.appending(path: "\($0)/\(TrashedWorktree.markFileName)") }.filter(s.disk.exists)
        // The workspace claude deleted earlier is in the trash too.
        let folders = marks.compactMap { try? s.disk.trashedFolder(marked: $0) }
        let folder = try s.found(
            folders.first { $0.lastPathComponent == path.lastPathComponent },
            "an entry of \(path.lastPathComponent) marked \(TrashedWorktree.markFileName)",
            got: folders.map(\.lastPathComponent).joined(separator: ", ")
        )
        try s.check(
            s.disk.exists(folder),
            "the folder in the trash at \(folder.path(percentEncoded: false))",
            got: "no folder there"
        )
        try s.requireInsideRoot(folder, "the trash folder")
        let branches = try await s.disk.branches(of: repo)
        try s.check(branches.contains(branch), "\(branch) kept until the purge", got: branches.joined(separator: ", "))
    }

    private static func hostTellsTheProject(_ name: String, s: ScenarioContext) async throws {
        let told = try await HostProjects(client: s.app.store.machines.thisMac.client).list().projects
        try ScenarioCheckFailure.requireEqual(told.map(\.name), [name], "the projects of this Mac")
        let obstacle = told.first?.obstacle?.rawValue ?? "none"
        try ScenarioCheckFailure.requireEqual(obstacle, "none", "what keeps work from starting there")
    }

    /// "+" in the title bar opens the project picker with shop in OPEN PROJECTS; a search shows `Esc clear`,
    /// Esc clears it and a second Esc closes the picker.
    private static func projectPicker(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click + (Open a project)") {
            let open = s.ui.views(in: window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip?.hasPrefix("Open a project") == true }
            try s.user.press(try s.found(open, "the + of the title bar"))
        } expect: {
            _ = try s.ui.label("OPEN PROJECTS", in: window)
            try s.check(
                s.ui.labels("Esc clear", in: window).isEmpty,
                "no Esc clear before a search",
                got: "shown"
            )
            try s.check(window.firstResponder is NSTextView, "the search focused", got: s.ui.focus(in: window))
        }

        try await s.step("Type “sh”") {
            s.user.type("sh", in: window)
        } expect: {
            _ = try s.ui.label("Esc clear", in: window)
            _ = try s.ui.label("OPEN PROJECTS", in: window)
        }
        await s.shot("project-picker", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.labels("Esc clear", in: window).isEmpty, "the search cleared", got: "Esc clear shown")
            _ = try s.ui.label("OPEN PROJECTS", in: window)
        }

        try await s.step("Press Esc on the empty search") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.labels("OPEN PROJECTS", in: window).isEmpty, "the picker closed", got: "still open")
        }
    }
}
#endif
