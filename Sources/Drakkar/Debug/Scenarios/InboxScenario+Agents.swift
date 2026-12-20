#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An agent on a point of a report: where it starts, what the point says of it, where its link leads and what closing
/// its tab leaves.
extension InboxScenario {
    /// How many older sessions the Sessions list holds, so that a session asked for is out of sight until it is shown.
    private static let otherSessions = 40

    static func agentStates(_ run: InboxRun) async throws {
        let item = try await run.addAgentsReport()
        let s = run.s
        try await s.step("The report came: its row is in the list") {
        } expect: {
            _ = try run.row(InboxSample.Title.agents)
        }
        try await run.selectRow(InboxSample.Title.agents)
        func point(_ title: String) -> PointOnCard { PointOnCard(run: run, report: item.id, title: title) }
        try await chips(run, plain: point(InboxSample.AgentPoint.closedInMain))
        try await finishesInMain(run, point(InboxSample.AgentPoint.finishedInMain))
        try await closedInMain(run, point(InboxSample.AgentPoint.closedInMain))
        try await closedInWorkspace(run, point(InboxSample.AgentPoint.closedInWorkspace))
        try await finishesInWorkspace(run, point(InboxSample.AgentPoint.finishedInWorkspace))
        try await merged(run, point(InboxSample.AgentPoint.merged))
        await s.shot("inbox-status-all", of: run.window)
    }

    // MARK: - Chips

    private static func chips(_ run: InboxRun, plain: PointOnCard) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("The chips stand under a task's text, left of its actions; one colour for one tag") {
        } expect: {
            // Tasks come after the problems, out of sight: what they hold is looked up in the row.
            let row = try plain.view()
            let labels = UIProbe.subtree(row).compactMap { $0 as? NSTextField }
            let start = try plain.button("Start agent")
            let chip = try s.found(labels.first { $0.stringValue == "admin-panel" }, "admin-panel on the row")
            let name = try s.found(labels.first { $0.stringValue == plain.title }, "the row's title")
            let chipFrame = chip.convert(chip.bounds, to: nil)
            let startFrame = start.convert(start.bounds, to: nil)
            let nameFrame = name.convert(name.bounds, to: nil)
            try s.check(
                chipFrame.maxX <= startFrame.minX,
                "the chip left of the actions",
                got: "\(chipFrame), \(startFrame)"
            )
            try s.check(chipFrame.maxY <= nameFrame.minY, "the chip under the title", got: "\(chipFrame), \(nameFrame)")
            try ScenarioCheckFailure.requireEqual(
                (chip as? TextLabel)?.color,
                Theme.Color.textMuted,
                "the colour of a repository"
            )
            let document = try s.found(try run.cardScroll().documentView, "the document of the card")
            let cardLabels = UIProbe.subtree(document).compactMap { $0 as? TextLabel }
            let colours = cardLabels.filter { $0.stringValue == "#export" }.map(\.color)
            try ScenarioCheckFailure.requireEqual(
                colours,
                [TagPalette.color(of: "export"), TagPalette.color(of: "export")],
                "the colours of the two “#export” chips"
            )
        }
        await s.shot("inbox-chips", of: window)
    }

    // MARK: - The main checkout

    /// Starts an agent on `point` in the main checkout: a tab behind the Inbox, which stays where it is.
    private static func startInMain(_ run: InboxRun, _ point: PointOnCard) async throws -> PaneModel {
        let (s, window, project) = (run.s, run.window, run.project)
        try await point.openMenu()
        let (active, mode, tabs) = (project.activeTab, project.viewState.mode, project.tabs.count)
        let workspaces = project.workspaces.count
        var started: PaneModel?
        try await s.step("Choose Main checkout: a new tab starts, and the Inbox stays", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Main checkout", in: window))
        } expect: {
            try point.requireLine("Working in main", link: "Go to session")
            let taken = try point.taken()
            try ScenarioCheckFailure.requireEqual(taken.mainCheckout?.branch, "main", "the branch the agent starts on")
            try s.check(project.viewState.isInboxOpen, "the Inbox still open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, mode, "the mode under the Inbox")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, point.report, "the selection")
            try s.check(project.activeTab === active, "the tab in front as it was", got: "another")
            try s.check(
                s.app.store.appWindows.window(of: project)?.selectedProject === project,
                "the project in front as it was",
                got: "another"
            )
            try ScenarioCheckFailure.requireEqual(project.tabs.count, tabs + 1, "the tabs")
            try ScenarioCheckFailure.requireEqual(project.workspaces.count, workspaces, "the workspaces")
            let session = try s.found(taken.sessionID, "the point's session")
            try ScenarioCheckFailure.requireEqual(session, session.lowercased(), "the session as Claude Code spells it")
            let pane = try point.pane(in: project)
            let tab = try s.found(project.tab(of: pane), "the agent's tab")
            try ScenarioCheckFailure.requireEqual(project.tabState.title(of: tab), point.title, "the name of the tab")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "the agent running behind", got: s.tail(screen))
            started = pane
        }
        return try s.found(started, "the agent's pane")
    }

    private static func finishesInMain(_ run: InboxRun, _ point: PointOnCard) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let pane = try await startInMain(run, point)
        await s.shot("inbox-status-working-branch", of: window)
        let session = try s.found(try point.taken().sessionID, "the point's session")
        try await s.prepare("The agent reports in and takes its prompt") {
            run.send(.sessionStart, from: pane, session: session)
            run.send(.userPromptSubmit, from: pane, session: session)
        }
        try await s.step("It works: Working in main still") {
        } expect: {
            try point.requireLine("Working in main", link: "Go to session")
            try ScenarioCheckFailure.requireEqual(try point.taken().sessionID, session, "the point's session")
        }
        try await s.prepare("It asks for a permission") {
            run.send(.permissionRequest, from: pane, tool: "Bash")
        }
        try await s.step("Needs you, with the same link") {
        } expect: {
            try point.requireLine("Needs you", link: "Go to session")
            try ScenarioCheckFailure.requireEqual(try point.taken().status, .needsYou, "the point's status")
        }
        await s.shot("inbox-status-needs-you", of: window)
        try await s.prepare("It is answered and works on") {
            run.send(.preToolUse, from: pane, tool: "Bash")
        }
        try await s.step("Working in main again") {
        } expect: {
            try point.requireLine("Working in main", link: "Go to session")
        }
        try await s.prepare("It ends its turn") {
            run.send(.stop, from: pane)
        }
        try await s.step("Agent finished, with the same link") {
        } expect: {
            try point.requireLine("Agent finished", link: "Go to session")
            try ScenarioCheckFailure.requireEqual(try point.taken().status, .finished, "the point's status")
        }
        await s.shot("inbox-status-finished", of: window)
        try await goToPane(run, point, link: "Go to session", pane: pane)
        try await s.prepare("Its transcript is on disk, as Claude Code writes it") {
            let transcript = SessionsScenario.Session(id: session, prompt: point.title, reply: "Done.", minutesAgo: 5)
            try SessionsScenario.write([transcript], of: run.repo, home: s.root.home)
        }
        try await closeFinishedTab(run, of: pane)
        try await backOnThePoint(run, point, "Agent finished", link: "Go to session")
        try await s.step("Click Go to session: its pane is gone, so Sessions, with the session selected") {
            try s.user.press(try point.button("Go to session"))
        } expect: {
            try requireSessionShown(point.title, run)
        }
        try await s.step("Press ⌘8: the same report") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireLine("Agent finished", link: "Go to session")
        }
    }

    private static func closedInMain(_ run: InboxRun, _ point: PointOnCard) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let pane = try await startInMain(run, point)
        await s.shot("inbox-plan-row-working", of: window)
        try await goToPane(run, point, link: "Go to session", pane: pane)
        let tab = try s.found(project.tab(of: pane), "the agent's tab")
        try await pressCloseTab(run, of: pane)
        try await s.step("Click Keep running in the background: the tab goes, the agent does not") {
            let dialog = try s.ui.requireDialog("Close", in: window)
            try s.user.press(try s.ui.button("Keep running in the background", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Close", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!project.openTabs.contains { $0 === tab }, "the tab out of the strip", got: "still there")
        }
        try await backOnThePoint(run, point, "Working in main", link: "Go to session")
        try await goToPane(run, point, link: "Go to session", pane: pane)
        try await pressCloseTab(run, of: pane)
        try await stopAgent(run, of: pane)
        try await s.step("Press ⌘8: its agent did not finish, so the point's buttons are back") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireFree()
        }
    }

    // MARK: - A workspace

    /// Starts an agent on `point` in a new workspace, and waits for the point to find its pane.
    private static func startInWorkspace(
        _ run: InboxRun,
        _ point: PointOnCard
    ) async throws -> (workspace: WorkspaceModel, pane: PaneModel) {
        let (s, window, project) = (run.s, run.window, run.project)
        try await point.openMenu()
        var started: (workspace: WorkspaceModel, pane: PaneModel)?
        try await s.step("Choose New workspace: a workspace with an agent", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
        } expect: {
            let taken = try point.taken()
            let name = try s.found(taken.workspace, "the point's workspace")
            try point.requireLine("Working in \(name)", link: "Go to workspace")
            try s.check(project.viewState.isInboxOpen, "the Inbox still open", got: "closed")
            let path = try s.found(taken.workspacePath, "the workspace's folder")
            let folder = URL(filePath: path, directoryHint: .isDirectory)
            let workspace = try s.found(project.workspace(at: folder), "the workspace")
            let pane = try point.pane(in: project)
            // Launched, it has the session Drakkar gave it, which its hooks carry.
            try s.check(pane.command != nil, "the agent launched", got: "not yet")
            started = (workspace, pane)
        }
        return try s.found(started, "the workspace and its agent")
    }

    private static func closedInWorkspace(_ run: InboxRun, _ point: PointOnCard) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let (workspace, pane) = try await startInWorkspace(run, point)
        await s.shot("inbox-status-working-workspace", of: window)
        try await goToPane(run, point, link: "Go to workspace", pane: pane)
        try await pressCloseTab(run, of: pane)
        try await stopAgent(run, of: pane)
        try await s.step("Press ⌘8: its agent did not finish, so the buttons are back and the workspace stays") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireFree()
            try s.check(project.workspaces.contains { $0 === workspace }, "the workspace listed", got: "gone")
            try s.check(s.disk.exists(workspace.path), "its folder there", got: "gone")
        }
        await s.shot("inbox-tab-closed-working", of: window)
    }

    private static func finishesInWorkspace(_ run: InboxRun, _ point: PointOnCard) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let (workspace, pane) = try await startInWorkspace(run, point)
        let session = try s.found(pane.sessionID, "the agent's session")
        try await s.prepare("The agent reports in, takes its prompt and ends its turn") {
            run.send(.sessionStart, from: pane, session: session)
            run.send(.userPromptSubmit, from: pane, session: session)
            run.send(.stop, from: pane, session: session)
        }
        try await s.step("Agent finished, and its pane is still there to go to") {
        } expect: {
            try point.requireLine("Agent finished", link: "Go to workspace")
            try ScenarioCheckFailure.requireEqual(try point.taken().sessionID, session, "the point's session")
        }
        try await goToPane(run, point, link: "Go to workspace", pane: pane)
        try await s.prepare("Its transcript is on disk, among many newer ones") {
            let others = (1...otherSessions).map { index in
                SessionsScenario.Session(
                    id: UUID().uuidString.lowercased(),
                    prompt: "An older task \(index)",
                    reply: "Done.",
                    minutesAgo: 10 + index
                )
            }
            try SessionsScenario.write(others, of: run.repo, home: s.root.home)
            let transcript = SessionsScenario.Session(
                id: session,
                prompt: point.title,
                reply: "Done.",
                minutesAgo: 10 + otherSessions + 1
            )
            try SessionsScenario.write([transcript], of: workspace.path, home: s.root.home)
        }
        try await closeFinishedTab(run, of: pane)
        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode")
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Sessions", in: window), "the Sessions list")
            try s.check(rows.count > otherSessions, "the sessions listed", got: "\(rows.count)")
        }
        try await s.step("Click Favourites: none yet, so an empty list") {
            let toggle = s.ui.views(in: window).first { String(describing: type(of: $0)) == "FilterToggle" }
            let shown = try s.found(toggle, "the Favourites toggle")
            try s.user.click(
                at: shown.convert(NSPoint(x: shown.bounds.midX, y: shown.bounds.midY), to: nil),
                in: window
            )
        } expect: {
            _ = try s.ui.label("No favourite sessions yet", in: window)
        }
        try await s.step("Press ⌘8: the Inbox over Sessions, and with the pane gone the link is Go to session") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode under the Inbox")
            try point.requireLine("Agent finished", link: "Go to session")
        }
        await s.shot("inbox-status-finished-tab-closed", of: window)
        try await s.step("Click Go to session: the session in Sessions, Favourites off, its row in sight") {
            try s.user.press(try point.button("Go to session"))
        } expect: {
            try requireSessionShown(point.title, run)
            try s.check(
                s.ui.labels("No favourite sessions yet", in: window).isEmpty,
                "Favourites off",
                got: "still on"
            )
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Sessions", in: window), "the Sessions list")
            try s.check(rows.count > otherSessions, "all the sessions listed", got: "\(rows.count)")
        }
        await s.shot("inbox-go-to-session", of: window)
        try await s.step("Press ⌘8: the same report") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireLine("Agent finished", link: "Go to session")
        }
    }

    private static func merged(_ run: InboxRun, _ point: PointOnCard) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let (workspace, pane) = try await startInWorkspace(run, point)
        try await goToPane(run, point, link: "Go to workspace", pane: pane)
        try await s.prepare("The agent commits its work") {
            try await s.disk.commit("Lower the entry", writing: ["health.txt": "debug\n"], in: workspace.path)
        }
        try await s.step("The agent calls merge_workspace", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.mergeWorkspace) {}\n", in: window)
        } expect: {
            let screen = (try? s.ui.screen(of: pane)) ?? ""
            try s.check(workspace.isMerged, "the workspace marked merged", got: "not merged, the agent read: \(screen)")
        }
        try await s.step("Press ⌘8: Done, and no link") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireLine("Done", link: nil)
            try s.check(try point.taken().isMerged, "the point merged", got: "not merged")
        }
        await s.shot("inbox-status-done", of: window)
        try await s.prepare("The agent ends its turn") {
            run.send(.stop, from: pane)
        }
        try await s.step("Drakkar removes the merged workspace: the point stays Done", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the workspace's folder gone", got: "still there")
            try point.requireLine("Done", link: nil)
        }
    }

    // MARK: - No project

    /// `Start agent` with no project asks which project's first, and where in a submenu; Esc leaves nothing taken.
    static func projectMenuOfStart(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Click Start agent of a point with no project: the menu asks for the project") {
            try s.user.press(try s.ui.button("Start agent", in: window))
        } expect: {
            _ = try s.ui.label("START AGENT IN", in: window)
            let billing = run.texts(of: try s.ui.menuItem("billing", in: window))
            try s.check(billing.contains("suggested"), "billing marked suggested", got: "\(billing)")
            let shop = run.texts(of: try s.ui.menuItem("shop", in: window))
            try s.check(shop.contains("folder"), "shop marked folder", got: "\(shop)")
        }
        await s.shot("inbox-start-project-menu", of: window)
        var submenu: NSWindow?
        try await s.step("Click billing: a submenu asks where") {
            try s.user.press(try s.ui.menuItem("billing", in: window))
        } expect: {
            _ = try s.ui.menuItem("New workspace", in: window)
            let main = try s.ui.menuItem("Main checkout", in: window)
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try ScenarioCheckFailure.requireEqual(menus, 2, "the menus open")
            submenu = try s.found(main.window, "the submenu's window")
        }
        // The submenu has a window of its own, which a picture of the main window leaves out.
        await s.shot("inbox-start-submenu", of: submenu)
        try await s.step("Press Esc: the submenu closes") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try ScenarioCheckFailure.requireEqual(menus, 1, "the menus open")
        }
        try await s.step("Press Esc: the menu closes, nothing taken") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "the menu closed", got: "still open")
            let plan = try s.found(run.inbox.selectedItem?.planPoints, "the report")
            try s.check(plan.allSatisfy { $0.taken == nil }, "no point taken", got: "\(plan)")
        }
    }

    /// A folder of several repositories has no one branch to name, and it is not the project under the Inbox.
    static func agentInFolderOfRepositories(_ run: InboxRun, shop: ProjectStore) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Click Start agent of the next point: the menu asks for the project") {
            try s.user.press(try s.ui.button("Start agent", in: window))
        } expect: {
            _ = try s.ui.menuItem("shop", in: window)
        }
        try await s.step("Click shop: a submenu asks where") {
            try s.user.press(try s.ui.menuItem("shop", in: window))
        } expect: {
            _ = try s.ui.menuItem("Main checkout", in: window)
        }
        try await s.step(
            "Choose Main checkout: a tab in shop, and the Inbox stays over billing",
            within: .seconds(30)
        ) {
            try s.user.press(try s.ui.menuItem("Main checkout", in: window))
        } expect: {
            _ = try s.ui.label("Working in main checkout", in: window)
            _ = try s.ui.button("Go to session", in: window)
            try s.check(project.viewState.isInboxOpen, "the Inbox still open", got: "closed")
            try s.check(
                s.app.store.appWindows.window(of: project)?.selectedProject === project,
                "billing in front",
                got: "another project"
            )
            let plan = try s.found(run.inbox.selectedItem?.planPoints, "the report")
            let taken = try s.found(plan.compactMap(\.taken).first { $0.hasAgent }, "the point of the agent")
            try ScenarioCheckFailure.requireEqual(taken.project, "shop", "the project it went to")
            try ScenarioCheckFailure.requireEqual(taken.mainCheckout?.branch, nil, "the branch to name")
            let pane = try s.found(shop.tabs.first?.agentPane, "the agent's pane in shop")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "the agent running behind", got: s.tail(screen))
        }
        await s.shot("inbox-status-working-main-checkout", of: window)
    }

    // MARK: - Steps

    /// Presses `link` on the point: the Inbox gives way to the pane of its agent, with the keyboard.
    private static func goToPane(
        _ run: InboxRun,
        _ point: PointOnCard,
        link: String,
        pane: PaneModel
    ) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Click \(link): the Inbox gives way to the agent's pane") {
            try s.user.press(try point.button(link))
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            // Under the screen the tab counts as on screen too.
            try s.check(!s.ui.views(in: window).contains { $0 is InboxCardView }, "the card off screen", got: "there")
            let tab = try s.found(project.tab(of: pane), "the agent's tab")
            try s.check(project.activeTab === tab, "the agent's tab in front", got: "another")
            try ScenarioCheckFailure.requireEqual(tab.focusedPaneID, pane.id, "the focused pane")
            try s.requireTyping(into: pane, in: window)
        }
    }

    /// Presses ⌘W on the tab of a working agent: it asks.
    private static func pressCloseTab(_ run: InboxRun, of pane: PaneModel) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Press ⌘W on the tab of a working agent: it asks") {
            try s.user.press("w", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Close", in: window)
            _ = try s.ui.button("Stop claude", in: window, inside: dialog)
        }
    }

    private static func stopAgent(_ run: InboxRun, of pane: PaneModel) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Click Stop claude: the tab closes") {
            let dialog = try s.ui.requireDialog("Close", in: window)
            try s.user.press(try s.ui.button("Stop claude", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Close", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(project.tab(of: pane) == nil, "the agent's tab gone", got: "still there")
        }
    }

    /// Presses ⌘W on the tab of an agent that finished: it closes with no question.
    private static func closeFinishedTab(_ run: InboxRun, of pane: PaneModel) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘W: an agent that finished closes with no question") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(project.dialog == nil, "no question", got: "\(project.dialog as Any)")
            try s.check(project.tab(of: pane) == nil, "the agent's tab gone", got: "still there")
        }
    }

    private static func backOnThePoint(
        _ run: InboxRun,
        _ point: PointOnCard,
        _ words: String,
        link: String
    ) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘8: “\(words)” on the point, its link \(link)") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try point.requireLine(words, link: link)
        }
    }

    /// Throws unless Sessions is on screen with the row titled `title` selected and in sight, its buttons on it.
    private static func requireSessionShown(_ title: String, _ run: InboxRun) throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try ScenarioCheckFailure.requireEqual(project.viewState.mode, .sessions, "the mode")
        try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
        let row = try s.ui.drawnRow(title, inListLabeled: "Sessions", in: window)
        try s.check(row.object.isAccessibilitySelected?() == true, "“\(title)” selected", got: "not selected")
        let list = try s.found((row.object.accessibilityParent?() ?? nil) as? NSView, "the Sessions list")
        let frame = try s.found(row.object.accessibilityFrameInParentSpace?(), "the row's frame")
        try s.check(
            list.visibleRect.contains(frame),
            "the row in sight",
            got: "\(frame) with \(list.visibleRect) in sight"
        )
        let view = try s.ui.sessionButton("View", in: window)
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: list)
        try s.check(frame.contains(middle), "View on the row", got: "\(middle), the row at \(frame)")
    }
}

/// A point of a report as its card shows it.
private struct PointOnCard {
    let run: InboxRun
    let report: UUID
    let title: String

    private var s: ScenarioContext { run.s }

    /// The row or the card of the point, in or out of sight.
    func view() throws -> NSView {
        let document = try s.found(try run.cardScroll().documentView, "the document of the card")
        let name = UIProbe.subtree(document).first { ($0 as? NSTextField)?.stringValue == title }
        return try s.found(name?.superview, "“\(title)” on the card")
    }

    private func buttons() throws -> [ChromeButton] {
        UIProbe.subtree(try view()).compactMap { $0 as? ChromeButton }
    }

    /// The button of the point titled `name`, in or out of sight: a press scrolls to it.
    func button(_ name: String) throws -> ChromeButton {
        let all = try buttons()
        return try s.found(all.first { $0.title == name }, "“\(name)” on “\(title)”", got: "\(all.map(\.title))")
    }

    private func point() throws -> InboxPlanPoint {
        let plan = try s.found(run.inbox.item(report)?.planPoints, "the report")
        return try s.found(plan.first { $0.title == title }, "the point “\(title)”")
    }

    func taken() throws -> InboxPlanPoint.Taken {
        try s.found(try point().taken, "“\(title)” taken")
    }

    /// The pane the point names.
    func pane(in project: ProjectStore) throws -> PaneModel {
        let id = try s.found(try taken().paneID, "the pane of “\(title)”")
        let panes = project.tabs.flatMap(\.orderedPanes)
        return try s.found(panes.first { $0.id == id }, "the pane the point names")
    }

    /// Throws unless the point says `words`, with `link` for its only link and no buttons to take it.
    func requireLine(_ words: String, link: String?) throws {
        let texts = run.texts(of: try view())
        try s.check(texts.contains(words), "“\(words)” on “\(title)”", got: "\(texts)")
        let titles = try buttons().map(\.title).filter { $0 != "Details" }
        try ScenarioCheckFailure.requireEqual(titles, link.map { [$0] } ?? [], "the buttons of “\(title)”")
    }

    /// Throws unless the point can be taken again: nothing of its agent is left.
    func requireFree() throws {
        try s.check(try point().taken == nil, "“\(title)” free", got: "still taken")
        let titles = Set(try buttons().map(\.title).filter { $0 != "Details" })
        try ScenarioCheckFailure.requireEqual(titles, ["Start agent", "Add to Backlog"], "the buttons of “\(title)”")
    }

    func openMenu() async throws {
        try await s.step("Click Start agent on “\(title)”: a menu asks where the agent runs") {
            try s.user.press(try button("Start agent"))
        } expect: {
            try run.requirePlaceMenu()
        }
    }
}
#endif
