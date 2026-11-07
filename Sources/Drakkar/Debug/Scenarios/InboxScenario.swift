import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The Inbox over a project, with automations and results of its own and the stand-in claude for their sessions.
///
/// ⌘8 and the rail's icon open it over the mode and take it back to where it was. Its cards take a plan's point to the
/// backlog or to an agent, send a question's answer to the background program, which resumes the stand-in, and lead to
/// the automation's Tools. `Continue in terminal` runs the stand-in with what its run had; Archive asks about a busy
/// session and ends an idle one quietly. `Start agent` asks where the agent runs, and the point follows that agent
/// (``agentStates(_:)``).
///
/// A scenario's app never becomes active, so it can't show that a launch with a waiting request to start a task stays
/// behind other apps.
enum InboxScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Inbox/",
            "Sources/DrakkarCore/Automations/InboxItem.swift",
            "Sources/DrakkarCore/Design/TagPalette.swift",
            "Sources/DrakkarState/Automations/InboxPanes.swift",
            "Sources/DrakkarState/Automations/InboxStore.swift",
            "Sources/DrakkarState/Automations/InboxStore+Plan.swift",
            "Sources/DrakkarState/Automations/InboxStore+TakenPoints.swift",
            "Sources/DrakkarState/Automations/InboxStore+Tasks.swift",
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarServices/Claude/ClaudeLauncher.swift",
            "Sources/DrakkarServices/Automations/AutomationSessionFiles.swift",
            "Sources/Drakkar/Debug/InboxSample.swift"
        ),
        summary:
            "⌘8 and the rail's icon open the Inbox over the mode and return to it; a plan's point goes to the backlog and "
            + "to an agent; an answer resumes the stand-in claude; the reason row leads to Tools; Continue in terminal "
            + "runs the session with its run's flags and a config outside the run files; with all read and answered "
            + "the segment has no number, the icon no dot, a failure read a grey dot and its red word; Esc goes to "
            + "the agent; "
            + "Archive asks about a busy agent and ends an idle one quietly; a banner's click with no project window "
            + "opens the last project and the Inbox; a report of problems shows cards whose Details opens in place and "
            + "whose Start agent puts a workspace on them, while a report with a plain plan stays as it was; deleting "
            + "the workspace of a taken point brings its buttons back, and that Delete's Undo brings Needs you; "
            + "Start agent asks where, and in the main checkout leaves the user in the Inbox; a point follows its agent "
            + "through Working in, Needs you, Agent finished and Done; its link leads to the pane or the session; a "
            + "tab closed before the agent finished frees the point, one closed after keeps Agent finished; a started "
            + "task whose agent runs into the usage limit stays working and keeps its place, the queued one does "
            + "not start, and after the limit starts over it is still working"
    ) { s in
        let run = try await InboxRun.start(s)
        try await emptyScreens(run)
        try await openAndClose(run)
        try await openedFromNotice(run)
        try await chipAndArchive(run)
        try await planOfProject(run)
        try await workspaceOfPointDeleted(run)
        try await reasonRow(run)
        try await noProject(run)
        try await question(run)
        try await otherCards(run)
        try await allRead(run)
        try await problemCards(run)
        try await problemNoProject(run)
        try await oldPlanStays(run)
        try await agentStates(run)
        try await terminal(run)
        try await archiveSession(run)
        try await sessionEnds(run)
        try await limitedTask(run)
        try await bannerWithNoWindow(run)
        s.note(
            "A launch with a waiting request to start a task stays behind other apps: a scenario's app is never active."
        )
    }

    // MARK: - Empty

    private static func emptyScreens(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("Press ⌘8: the Inbox opens over the project, with no automations yet") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            _ = try s.ui.label("No automations yet", in: window)
            let icon = try s.ui.railButton("Inbox", in: window)
            try s.check(icon.isAccessibilitySelected(), "the Inbox icon lit", got: "not lit")
            try ScenarioCheckFailure.requireEqual(icon.toolTip, "Inbox (⌘8)", "the Inbox icon's tooltip")
        }
        await s.shot("inbox-no-automations", of: window)
        try await run.addAutomations()
        try await s.step("The automations are there: the empty Inbox says what comes here") {
        } expect: {
            _ = try s.ui.label("Nothing in the Inbox", in: window)
            try s.check(s.app.store.inbox.railDot == nil, "no dot to come back to", got: "a dot")
        }
        await s.shot("inbox-empty", of: window)
        try await run.addItems()
    }

    // MARK: - ⌘8

    private static func openAndClose(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("The results came: the newest is selected and counts as read") {
        } expect: {
            try s.check(run.inbox.visibleItems.count == 7, "7 items listed", got: "\(run.inbox.visibleItems.count)")
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.question,
                "the selection"
            )
            _ = try run.row(InboxSample.Title.report)
        }
        try await s.step("Right-click an item: no menu, nor the one of the side panel under the Inbox") {
            try s.user.rightClick(try run.row(InboxSample.Title.question))
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "no menu", got: "a menu opened")
        }
        try await s.step("Press ⌘8 again: back on the project, a dot on the icon") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            let dot = try s.found(s.app.store.inbox.railDot, "the Inbox's dot")
            try ScenarioCheckFailure.requireEqual(dot.status, .error, "the dot of a failure, the most important")
            try s.check(dot.isUnseen, "the ring of what was not seen", got: "none")
        }
        await s.shot("inbox-closed-dot", of: window)
        try await s.step("Press ⌘3, then click Inbox in the rail: it opens over the Backlog") {
            try s.user.press("3", .command, in: window)
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode, as it was")
            let mode = try s.ui.railButton("Backlog", in: window)
            try s.check(!mode.isAccessibilitySelected(), "the Backlog icon not lit", got: "lit")
            let inbox = try s.ui.railButton("Inbox", in: window)
            try s.check(inbox.isAccessibilitySelected(), "the Inbox icon lit", got: "not lit")
        }
        try await s.step("Click Inbox in the rail again: back on the Backlog") {
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
        }
        try await s.step("Press ⌘8, then ⌘3: the mode's own key returns to the Backlog with its panel as it was") {
            try s.user.press("8", .command, in: window)
            try s.user.press("3", .command, in: window)
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
        }
        try await s.step("Press ⌘1: Workspaces") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            let mode = try s.ui.railButton("Workspaces", in: window)
            try s.check(mode.isAccessibilitySelected(), "the Workspaces icon lit", got: "not lit")
        }
        try await s.step("Press ⌘8: the Inbox over Workspaces") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            _ = try run.row(InboxSample.Title.report)
            let keys = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
            try s.check(keys.contains("InboxRowsView"), "the list with the keyboard", got: keys)
            // A covered terminal's I-beam rect would stay live under the Inbox and keep a link's hand off its text.
            let shown = shownTerminals(in: window)
            try s.check(shown == 0, "no terminal shown under the Inbox", got: "\(shown)")
        }
        try await s.step("Press ↓: the next row") {
            s.user.pressInFocus(String(UnicodeScalar(NSDownArrowFunctionKey) ?? " "), [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.queued,
                "the selection"
            )
        }
        try await s.step("Press Esc: the Inbox closes") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(shownTerminals(in: window) > 0, "the terminals shown again", got: "none")
        }
        try await s.step("Press ⌘8") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            _ = try run.row(InboxSample.Title.report)
        }
    }

    /// The terminals of `window` on screen, those of its hidden modes and of what the Inbox covers left out.
    private static func shownTerminals(in window: NSWindow) -> Int {
        views(of: TerminalView.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.count
    }

    // MARK: - The list

    /// What a notice or a banner opens counts as read at once, with the Inbox closed before.
    private static func openedFromNotice(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let before = run.inbox.selectedID
        let unread = try s.found(
            run.inbox.items.first { item in
                guard !item.isSeen, item.archivedAt == nil, case .report = item.kind else { return false }
                return true
            },
            "an unread report"
        )
        try await s.step("Press ⌘8 to close the Inbox") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(!run.project.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(!run.inbox.isScreenOpen, "the screen told", got: "still open")
        }
        try await s.step("Click Show on a notice of an unread report: read at once") {
            run.inbox.show(unread.id)
        } expect: {
            try s.check(run.project.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, unread.id, "the selection")
            try s.check(run.inbox.item(unread.id)?.isSeen == true, "the report read", got: "unread")
        }
        await s.shot("inbox-opened-from-notice", of: window)
        try await s.prepare("Back to the row selected before") { run.inbox.select(before) }
    }

    private static func chipAndArchive(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        try await s.step("Click the Project chip: its menu lists the projects and No project") {
            try s.user.press(try run.chip())
        } expect: {
            _ = try s.ui.menuItem("billing", in: window)
            _ = try s.ui.menuItem("No project", in: window)
        }
        await s.shot("inbox-filter-menu", of: window)
        try await s.step("Choose No project: only those rows, with N of M") {
            try s.user.press(try s.ui.menuItem("No project", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.inbox.filter, .noProject, "the filter")
            try s.check(run.inbox.visibleItems.count == 3, "3 items listed", got: "\(run.inbox.visibleItems.count)")
            _ = try s.ui.label("3 of 7", in: window)
            _ = try run.row(InboxSample.Title.noProject)
        }
        await s.shot("inbox-filter", of: window)
        try await s.step("Click Archive: nothing without a project there, the chip stays") {
            try s.user.press(try run.segment("Archive"))
        } expect: {
            _ = try s.ui.label("No items match", in: window)
            _ = try s.ui.button("Clear filters", in: window)
        }
        await s.shot("inbox-filter-empty", of: window)
        try await s.step("Click Clear filters: the archived report") {
            try s.user.press(try s.ui.button("Clear filters", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.inbox.filter, .any, "the filter")
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.archived,
                "the selection"
            )
            _ = try s.ui.button("Restore to Inbox", in: window)
        }
        await s.shot("inbox-archive", of: window)
        // The question waits for its answer, and four rows were never selected: the segment counts what asks.
        try await s.step("Click Inbox 5: the list again") {
            try s.user.press(try run.segment("Inbox 5"))
        } expect: {
            try s.check(run.inbox.visibleItems.count == 7, "7 items listed", got: "\(run.inbox.visibleItems.count)")
            _ = try run.row(InboxSample.Title.report)
        }
    }

    // MARK: - A plan

    private static func planOfProject(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let report = try await run.selectRow(InboxSample.Title.report)
        await s.shot("inbox-report", of: window)
        let backlog = try s.found(project.rootBacklog, "the backlog of billing")
        try await s.step("Click Add to Backlog on the first point: a task, no agent") {
            try s.user.press(try s.ui.button("Add to Backlog", in: window))
        } expect: {
            try s.check(
                backlog.tasks.contains { $0.title == "Fix the 500 on /invoices/export" },
                "the task in the backlog",
                got: "\(backlog.tasks.map(\.title))"
            )
            try s.check(project.workspaces.isEmpty, "no workspace made", got: "\(project.workspaces.count)")
            _ = try s.ui.label("In billing backlog", in: window)
        }
        await s.shot("inbox-point-taken", of: window)
        let workspaces = project.workspaces.count
        try await s.step("Click Start agent on the next point: a menu asks where the agent runs") {
            try s.user.press(try s.ui.button("Start agent", in: window))
        } expect: {
            try run.requirePlaceMenu()
            try s.check(project.workspaces.count == workspaces, "no workspace yet", got: "\(project.workspaces.count)")
        }
        await s.shot("inbox-start-menu", of: window)
        try await s.step("Choose In new workspace: a workspace with an agent", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("In new workspace", in: window))
        } expect: {
            try s.check(
                project.workspaces.count == workspaces + 1,
                "a workspace made",
                got: "\(project.workspaces.count)"
            )
            _ = try s.ui.button("Go to workspace", in: window)
            guard case .report(let plan, _)? = run.inbox.item(report.id)?.kind else {
                throw ScenarioCheckFailure(expected: "the report", actual: "gone")
            }
            try s.check(plan[1].taken?.workspace != nil, "the point names its workspace", got: "\(plan[1])")
            try s.check(project.isInboxOpen, "the Inbox still open", got: "closed")
        }
        await s.shot("inbox-agent-started", of: window)
        try await s.step("Click Go to workspace: the Inbox gives way to it") {
            try s.user.press(try s.ui.button("Go to workspace", in: window))
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        try await s.step("Press ⌘8: the same report") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.report,
                "the selection"
            )
            _ = try s.ui.button("Go to workspace", in: window)
        }
    }

    private static func workspaceOfPointDeleted(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let id = try s.found(run.inbox.selectedID, "the selected report")
        func point() throws -> InboxPlanPoint {
            let plan = try s.found(run.inbox.item(id)?.planPoints, "the report")
            let point = plan.first { $0.taken?.workspace != nil || $0.released != nil }
            return try s.found(point, "the point of the agent")
        }
        let taken = try s.found(try point().taken, "the point taken")
        let path = URL(filePath: try s.found(taken.workspacePath, "its folder"), directoryHint: .isDirectory)
        let workspace = try s.found(project.workspace(at: path), "its workspace")
        let line = "Working in \(try s.found(taken.workspace, "its workspace's name"))"
        let name = workspace.name
        let startButtons = {
            s.ui.views(in: window).compactMap { $0 as? ChromeButton }.count { $0.title == "Start agent" }
        }
        let before = startButtons()

        try await s.step("Press ⌘8 to close the Inbox: the row of the point's workspace") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            // Under the screen the row counts as on screen too, and the screen takes the right click.
            try s.check(!s.ui.views(in: window).contains { $0 is InboxCardView }, "its card off screen", got: "there")
            try s.check(UIProbe.isOnScreen(try s.ui.workspaceRow(name, in: window)), "the \(name) row", got: "not yet")
        }
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Delete workspace", in: window)
        }
        try await s.step("Press ⌘↵ to delete: the point is free again", within: .seconds(40)) {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(path), "the folder in the trash", got: "still there")
            let point = try point()
            try s.check(point.taken == nil, "the point free", got: "\(String(describing: point.taken))")
            try s.check(point.released != nil, "the point remembering the Delete", got: "nothing")
            _ = try s.notice("\(name) deleted", in: window)
        }
        try await s.step("Press ⌘8: the buttons are back, Working in is gone") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, id, "the selection")
            try s.check(s.ui.labels(line, in: window).isEmpty, "no “\(line)”", got: "still there")
            try ScenarioCheckFailure.requireEqual(startButtons(), before + 1, "the Start agent buttons")
        }
        await s.shot("inbox-point-released", of: window)
        try await s.step("Click Undo on the notice: the Delete stopped the agent, so Needs you", within: .seconds(40)) {
            let notice = try s.notice("\(name) deleted", in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(s.disk.exists(path), "the folder back", got: "still gone")
            let point = try point()
            let back = try s.found(point.taken, "the point taken again")
            try ScenarioCheckFailure.requireEqual(back.workspacePath, taken.workspacePath, "the point's folder")
            try ScenarioCheckFailure.requireEqual(back.status, .needsYou, "the point's status")
            try s.check(point.released == nil, "the Delete forgotten", got: "still remembered")
            _ = try s.ui.label("Needs you", in: window)
            try s.check(s.ui.labels(line, in: window).isEmpty, "no “\(line)”", got: "still there")
            _ = try s.ui.button("Go to workspace", in: window)
            try ScenarioCheckFailure.requireEqual(startButtons(), before, "the Start agent buttons")
        }
    }

    private static func reasonRow(_ run: InboxRun) async throws {
        let s = run.s
        s.ui.exposeSwiftUIAccessibility()
        try await s.step(
            "Click “Agent wasn't allowed to use \(InboxSample.refusedTool)”: it leads to Tools, ticks nothing"
        ) {
            try s.user.press(try run.pressable("Agent wasn't allowed to use \(InboxSample.refusedTool)"))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("Automations", in: settings)
            let name = s.ui.views(in: settings).compactMap { $0 as? NSTextField }.first {
                $0.isEditable && $0.stringValue == "Morning logs"
            }
            try s.check(name != nil, "Morning logs selected", got: s.ui.summary(of: settings))
            let tool = s.ui.accessibleElements(in: settings).first { $0.reads(AutomationInboxTools.startTaskName) }
            try ScenarioCheckFailure.requireEqual(tool?.value, "off", "its Tools on show, the tool's tick")
            let automation = s.app.store.automations.entry(id: run.morningID)?.automation
            try s.check(automation?.tools.isEmpty == true, "no tool ticked", got: "\(automation?.tools ?? [])")
        }
        try await s.prepare("Settings goes away") {
            NSApp.windows.filter { $0.windowController is SettingsWindowController }.forEach { $0.orderOut(nil) }
        }
    }

    private static func noProject(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        _ = try await run.selectRow(InboxSample.Title.noProject)
        await s.shot("inbox-no-project", of: window)
        let shop = try await s.prepare("Drakkar also knows shop, a folder of several repositories") {
            let web = try await s.disk.makeGitRepository("shop/web")
            _ = try await s.disk.makeGitRepository("shop/api")
            return await s.app.store.open(web.deletingLastPathComponent(), focus: false)
        }
        let backlog = try s.found(project.rootBacklog, "the backlog of billing")
        let before = backlog.tasks.count
        try await projectMenuOfStart(run)
        try await s.step("Click Add to Backlog of a point with no project: the menu asks") {
            try s.user.press(try s.ui.button("Add to Backlog", in: window))
        } expect: {
            let billing = run.texts(of: try s.ui.menuItem("billing", in: window))
            try s.check(billing.contains("suggested"), "billing marked suggested", got: "\(billing)")
            let shop = run.texts(of: try s.ui.menuItem("shop", in: window))
            try s.check(shop.contains("folder"), "shop marked folder", got: "\(shop)")
            try s.check(backlog.tasks.count == before, "nothing added yet", got: "\(backlog.tasks.count)")
        }
        await s.shot("inbox-project-menu", of: window)
        try await s.step("Choose billing: the task is in its backlog") {
            try s.user.press(try s.ui.menuItem("billing", in: window))
        } expect: {
            try s.check(backlog.tasks.count == before + 1, "the task added", got: "\(backlog.tasks.count)")
            _ = try s.ui.label("In billing backlog", in: window)
        }
        try await agentInFolderOfRepositories(run, shop: shop)
    }

    // MARK: - The question

    private static func question(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.question)
        await s.shot("inbox-question", of: window)
        try await s.step("Click billing: the answer goes to the stand-in, which resumes", within: .seconds(90)) {
            try s.user.press(try run.pressable("billing"))
        } expect: {
            guard case .question(_, let answer)? = run.inbox.item(item.id)?.kind else {
                throw ScenarioCheckFailure(expected: "the question", actual: "gone")
            }
            try ScenarioCheckFailure.requireEqual(answer, "billing", "the answer the program took")
            let runs = await s.app.store.automations.runs(of: run.chatsID)
            let resumed = runs.first { $0.sessionID == InboxSample.questionSession }
            try ScenarioCheckFailure.requireEqual(resumed?.status, .done, "the run that went on with the session")
        }
        await s.shot("inbox-answered", of: window)
    }

    // MARK: - The other cards

    private static func otherCards(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        _ = try await run.selectRow(InboxSample.Title.failure)
        await s.shot("inbox-failure", of: window)
        _ = try await run.selectRow(InboxSample.Title.queued)
        await s.shot("inbox-queued", of: window)
        let digest = try await run.selectRow(InboxSample.Title.digest)
        await s.shot("inbox-digest", of: window)
        _ = try await run.selectRow(InboxSample.Title.repositories)
        try await s.step("The points of a report name the repositories they touch") {
        } expect: {
            _ = try s.ui.label("admin-panel", in: window)
        }
        await s.shot("inbox-repositories", of: window)
        try await s.step("Select another row: the digest that was read leaves for Archive, with Undo") {
            try s.user.press(try run.row(InboxSample.Title.report))
        } expect: {
            try s.check(run.inbox.item(digest.id)?.archivedAt != nil, "the digest in Archive", got: "still here")
            _ = try s.notice("Archived", saying: InboxSample.Title.digest, in: window)
        }
        try await s.step("Click Undo: the digest is back and selected") {
            let notice = try s.notice("Archived", saying: InboxSample.Title.digest, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(run.inbox.item(digest.id)?.archivedAt == nil, "the digest back", got: "in Archive")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, digest.id, "the selection")
        }
    }

    // MARK: - All read

    /// With every item read and the question answered nothing asks: no number, no dot on the icon, grey row dots.
    private static func allRead(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("All is read and answered: the segment is Inbox, a failure read has a grey dot, a red word") {
        } expect: {
            _ = try run.segment("Inbox")
            let row = try run.row(InboxSample.Title.failure)
            let dot = try s.found(UIProbe.subtree(row).compactMap { $0 as? StatusDotView }.first, "the row's dot")
            try ScenarioCheckFailure.requireEqual(dot.style, .quiet, "the dot of a failure read")
            try s.check(dot.unseenRing == nil, "no ring of what was not seen", got: "a ring")
            let line = try s.found(
                UIProbe.subtree(row).compactMap { $0 as? NSTextField }.first {
                    $0.stringValue.hasPrefix("failed · ")
                },
                "the line “failed · …”"
            )
            let color = line.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil)
            try ScenarioCheckFailure.requireEqual(
                color as? NSColor,
                Theme.Color.statusError.nsColor,
                "the colour of “failed”"
            )
        }
        await s.shot("inbox-all-read", of: window)
        try await s.step("Press ⌘8 to close the Inbox: no dot on its icon") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(!project.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(s.app.store.inbox.railDot == nil, "nothing to come back to", got: "a dot")
            try ScenarioCheckFailure.requireEqual(try s.ui.railDot(of: "Inbox", in: window), .hidden, "the icon's dot")
        }
        await s.shot("inbox-all-read-closed", of: window)
        try await s.step("Press ⌘8: the Inbox again") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            _ = try run.row(InboxSample.Title.report)
        }
    }

    // MARK: - Problems

    private static func problemCards(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await run.addProblemReports()
        try await s.step("The reports came: their rows are in the list") {
        } expect: {
            _ = try run.row(InboxSample.Title.problems)
            _ = try run.row(InboxSample.Title.problemsNoProject)
        }
        let report = try await run.selectRow(InboxSample.Title.problems)
        try await s.step("The problems show as cards: counts, what has no group first, urgent first, one page of text")
        {
        } expect: {
            _ = try s.ui.label("Urgent: 2 · Normal: 3", in: window)
            let cards = try run.problemCards()
            try s.check(cards.count == 5, "5 cards", got: "\(cards.count)")
            let first = try s.found(cards.first, "the first card")
            _ = try s.ui.label(InboxSample.urgentProblem, in: window, inside: first)
            _ = try s.ui.label("export", in: window, inside: first)
            let pages = try run.pages()
            try s.check(pages == 1, "the page of the body alone", got: "\(pages) pages")
            try s.check(try run.isCardSettled(), "the card's text laid out", got: "hidden")
            let page = try s.found(try run.pageViews().first, "the page of the body")
            let shape = await run.shape(of: page)
            try ScenarioCheckFailure.requireEqual(shape.breaks, 2, "the line breaks of the body")
            try ScenarioCheckFailure.requireEqual(shape.code, 0, "the code blocks of the body")
        }
        await s.shot("inbox-problems", of: window)
        try await s.step("Scroll the card down: the other groups") {
            try s.user.scroll(at: try run.pointOverCard(), by: NSSize(width: 0, height: 300), in: window)
        } expect: {
            let top = try run.cardScroll().documentVisibleRect.minY
            try s.check(top > 0, "the card scrolled", got: "\(top)")
            _ = try s.ui.label("PAYMENTS", in: window)
        }
        await s.shot("inbox-problems-scrolled", of: window)
        let firstCard = try run.problemCard(InboxSample.urgentProblem)
        var top: CGFloat = 0
        var closedHeight: CGFloat = 0
        try await s.step("Click Details of the card on show: its analysis opens in place, the scroll stays") {
            let details = try s.ui.button("Details", in: window, inside: firstCard)
            try UIProbe.revealWhole(details, "Details")
            top = try run.cardScroll().documentVisibleRect.minY
            closedHeight = firstCard.frame.height
            try s.user.press(details)
        } expect: {
            let pages = try run.pages()
            try s.check(pages == 2, "a page for the open Details", got: "\(pages) pages")
            try s.check(firstCard.frame.height > closedHeight + 20, "the card grown", got: "\(firstCard.frame)")
            let now = try run.cardScroll().documentVisibleRect.minY
            try ScenarioCheckFailure.requireEqual(now, top, "the scroll")
            let page = try s.found(try run.pageViews().last, "the page of the analysis")
            let shape = await run.shape(of: page)
            try ScenarioCheckFailure.requireEqual(shape.breaks, 1, "the line break of the analysis")
            try ScenarioCheckFailure.requireEqual(shape.code, 1, "the fenced code of the analysis")
        }
        await s.shot("inbox-problem-details", of: window)
        try await s.step("Click Details again: it closes, its page goes, the scroll stays") {
            try s.user.press(try s.ui.button("Details", in: window, inside: firstCard))
        } expect: {
            let pages = try run.pages()
            try s.check(pages == 1, "the page of the body alone", got: "\(pages) pages")
            try ScenarioCheckFailure.requireEqual(firstCard.frame.height, closedHeight, "the card's height")
            let now = try run.cardScroll().documentVisibleRect.minY
            try ScenarioCheckFailure.requireEqual(now, top, "the scroll")
        }
        let workspaces = project.workspaces.count
        func plan() throws -> [InboxPlanPoint] {
            guard case .report(let plan, _)? = run.inbox.item(report.id)?.kind else {
                throw ScenarioCheckFailure(expected: "the report", actual: "gone")
            }
            return plan
        }
        try await s.step("Click Start agent on the urgent card: a menu asks where") {
            let card = try run.problemCard("The payment webhook loses an event after a 429")
            try s.user.press(try s.ui.button("Start agent", in: window, inside: card))
        } expect: {
            try run.requirePlaceMenu()
        }
        try await s.step(
            "Choose In new workspace twice before the first has begun: one workspace",
            within: .seconds(30)
        ) {
            let card = try run.problemCard("The payment webhook loses an event after a 429")
            let start = try s.ui.button("Start agent", in: window, inside: card)
            try s.user.press(try s.ui.menuItem("In new workspace", in: window))
            try s.user.press(start)
            // The rows of a menu get their place on the next pass of layout, and this one waits for nothing.
            window.contentView?.layoutSubtreeIfNeeded()
            try s.user.press(try s.ui.menuItem("In new workspace", in: window))
        } expect: {
            let taken = try plan().first { $0.title.hasPrefix("The payment webhook") }?.taken
            try s.check(taken?.workspace != nil, "the point names its workspace", got: "\(String(describing: taken))")
            let card = try run.problemCard("The payment webhook loses an event after a 429")
            _ = try s.ui.button("Go to workspace", in: window, inside: card)
            _ = try s.ui.button("Details", in: window, inside: card)
            try s.check(
                (try? s.ui.button("Start agent", in: window, inside: card)) == nil,
                "its buttons gone",
                got: "still there"
            )
            let name = try s.ui.label("The payment webhook loses an event after a 429", in: window, inside: card)
            try ScenarioCheckFailure.requireEqual(
                (name as? TextLabel)?.color,
                Theme.Color.textBody,
                "the title's colour, no longer urgent"
            )
            try s.check(
                UIProbe.subtree(card).allSatisfy { !($0 is SelectableText) },
                "summary and solution gone",
                got: "still there"
            )
            _ = try s.ui.label("Urgent: 2 · Normal: 3", in: window)
        }
        await s.shot("inbox-problem-started", of: window)
        try await s.step("Click Add to Backlog on the next card: a task, no second agent") {
            let card = try run.problemCard("Currency rate asked for on every invoice")
            try s.user.press(try s.ui.button("Add to Backlog", in: window, inside: card))
        } expect: {
            let card = try run.problemCard("Currency rate asked for on every invoice")
            _ = try s.ui.label("In billing backlog", in: window, inside: card)
            try s.check(
                project.workspaces.count == workspaces + 1,
                "a single workspace, for the second start too",
                got: "\(project.workspaces.count - workspaces)"
            )
            let edges = try [
                InboxSample.urgentProblem, "The payment webhook loses an event after a 429",
                "Currency rate asked for on every invoice",
            ]
            .map { title in
                let details = try s.ui.button("Details", in: window, inside: try run.problemCard(title))
                return details.convert(details.bounds, to: nil).maxX
            }
            try s.check(Set(edges).count == 1, "Details at one edge, taken or not", got: "\(edges)")
        }
        await s.shot("inbox-problem-backlog", of: window)
        try await s.step("Click Undo: the card can be taken again") {
            let card = try run.problemCard("Currency rate asked for on every invoice")
            try s.user.press(try s.ui.button("Undo", in: window, inside: card))
        } expect: {
            let card = try run.problemCard("Currency rate asked for on every invoice")
            _ = try s.ui.button("Add to Backlog", in: window, inside: card)
            try s.check(
                UIProbe.subtree(card).contains { $0 is SelectableText },
                "summary and solution back",
                got: "gone"
            )
        }
        try await refusedAtItsCard(run)
    }

    /// A failing `post-checkout` hook refuses the worktree: the refusal stands on the card that was clicked, and goes
    /// once taking it works.
    private static func refusedAtItsCard(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let title = "Currency rate asked for on every invoice"
        let workspaces = run.project.workspaces.count
        let hook = try await s.prepare("billing gets a post-checkout hook that fails") {
            let hooks = URL(
                filePath: try await s.disk.git(
                    ["rev-parse", "--path-format=absolute", "--git-path", "hooks"],
                    in: run.repo
                )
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
        try await s.step("Click Start agent on a card: a menu asks where") {
            let card = try run.problemCard(title)
            try s.user.press(try s.ui.button("Start agent", in: window, inside: card))
        } expect: {
            try run.requirePlaceMenu()
        }
        try await s.step("Choose In new workspace: the refusal stands on that card", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("In new workspace", in: window))
        } expect: {
            let card = try run.problemCard(title)
            let line = UIProbe.subtree(card).first { $0 is InboxRefusalLine }
            let shown = try s.found(line, "the refusal on the card")
            try s.check(UIProbe.isOnScreen(shown), "the refusal on screen", got: "out of sight")
            let count = run.project.workspaces.count
            try s.check(count == workspaces, "no workspace made", got: "\(count)")
            let point = run.inbox.selectedItem?.planPoints.first { $0.title == title }
            try s.check(point != nil && point?.taken == nil, "the point free", got: "\(String(describing: point))")
            _ = try s.ui.button("Start agent", in: window, inside: card)
        }
        await s.shot("inbox-problem-refused", of: window)
        try await s.prepare("The hook goes away") {
            try FileManager.default.removeItem(at: hook)
        }
        try await s.step("Click Start agent again: a menu asks where") {
            let card = try run.problemCard(title)
            try s.user.press(try s.ui.button("Start agent", in: window, inside: card))
        } expect: {
            try run.requirePlaceMenu()
        }
        try await s.step("Choose In new workspace: it works and the refusal goes", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("In new workspace", in: window))
        } expect: {
            let card = try run.problemCard(title)
            _ = try s.ui.button("Go to workspace", in: window, inside: card)
            let line = UIProbe.subtree(card).first { $0 is InboxRefusalLine }
            try s.check(line == nil, "no refusal left", got: "still there")
        }
    }

    private static func problemNoProject(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        _ = try await run.selectRow(InboxSample.Title.problemsNoProject)
        let backlog = try s.found(project.rootBacklog, "the backlog of billing")
        let before = backlog.tasks.count
        try await s.step("Click Add to Backlog of a card with no project: the same menu asks") {
            try s.user.press(try s.ui.button("Add to Backlog", in: window))
        } expect: {
            let billing = run.texts(of: try s.ui.menuItem("billing", in: window))
            try s.check(billing.contains("suggested"), "billing marked suggested", got: "\(billing)")
            try s.check(backlog.tasks.count == before, "nothing added yet", got: "\(backlog.tasks.count)")
        }
        await s.shot("inbox-problem-project-menu", of: window)
        try await s.step("Choose billing: the task has the title and the analysis") {
            try s.user.press(try s.ui.menuItem("billing", in: window))
        } expect: {
            try s.check(backlog.tasks.count == before + 1, "the task added", got: "\(backlog.tasks.count)")
            let task = backlog.tasks.first { $0.title == "VAT field is missing on the invoice form" }
            try ScenarioCheckFailure.requireEqual(task?.body, "#billing-dev · Anna", "the task's text")
            _ = try s.ui.label("In billing backlog", in: window)
        }
    }

    private static func oldPlanStays(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        _ = try await run.selectRow(InboxSample.Title.repositories)
        try await s.step("A report with a plain plan is as it was: its rows, buttons in their order, no counts") {
        } expect: {
            _ = try s.ui.label("PLAN", in: window)
            _ = try s.ui.label("A competitor now charges less for the same plan.", in: window)
            try s.check(try run.problemCards().isEmpty, "no cards of problems", got: "some")
            try s.check((try? s.ui.button("Details", in: window)) == nil, "no Details", got: "Details")
            let labels = s.ui.views(in: window).compactMap { $0 as? NSTextField }
            let counts = labels.filter { $0.stringValue.hasPrefix("Urgent:") || $0.stringValue.hasPrefix("Normal:") }
            try s.check(counts.isEmpty, "no counts", got: "\(counts.map(\.stringValue))")
            let add = try s.ui.button("Add to Backlog", in: window)
            let start = try s.ui.button("Start agent", in: window)
            let addX = add.convert(add.bounds, to: nil).minX
            let startX = start.convert(start.bounds, to: nil).minX
            try s.check(addX < startX, "Add to Backlog before Start agent", got: "\(addX) and \(startX)")
        }
        await s.shot("inbox-plain-plan", of: window)
    }

    // MARK: - The terminal

    private static func terminal(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.report)
        let folder = try s.found(run.inbox.supportFolder, "the data folder")
        let files = AutomationSessionFolder(folder: folder).files(ofItem: item.id)
        try await s.step("Click Continue in terminal: its terminal takes the card's place", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Continue in terminal", in: window))
        } expect: {
            let pane = try run.session(of: item)
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Fake claude is ready"), "the stand-in up", got: text)
            try s.requireTyping(into: pane, in: window)
            _ = try s.ui.button("‹ Card", in: window)
        }
        let record = s.root.url.appending(path: "session-arguments")
        try await s.step("Have the agent write down how it was started") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
        } expect: {
            let text = try String(contentsOf: record, encoding: .utf8)
            let arguments = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for word in [
                "--resume", InboxSample.reportSession, "--strict-mcp-config", "--setting-sources", "--tools",
                "--add-dir", "--settings", "--mcp-config",
            ] {
                try s.check(arguments.contains(word), "“\(word)” in its arguments", got: "\(arguments)")
            }
            for word in ["--permission-mode", "--allowedTools", "-p"] {
                try s.check(!arguments.contains(word), "no “\(word)” in its arguments", got: "\(arguments)")
            }
            try s.check(
                arguments.contains("Read,Edit,Write,Skill,Glob,Grep,ToolSearch"),
                "the run's tools",
                got: "\(arguments)"
            )
            let model = arguments.firstIndex(of: "--model").map { arguments[$0 + 1] }
            try ScenarioCheckFailure.requireEqual(model, InboxSample.model, "the automation's model")
            let config = try s.found(
                arguments.firstIndex(of: "--mcp-config").map { arguments[$0 + 1] },
                "the MCP config"
            )
            try s.check(!config.contains("automation-run-files"), "the config apart from the run files", got: config)
            let attributes = try FileManager.default.attributesOfItem(atPath: config)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
            try ScenarioCheckFailure.requireEqual(mode, 0o600, "the config for the owner alone")
        }
        await s.shot("inbox-terminal", of: window)
        try await s.step("Press Esc: it goes to the agent, the terminal stays") {
            s.user.type("\u{1b}\n", in: window)
        } expect: {
            let pane = try run.session(of: item)
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Esc received."), "the stand-in told", got: text)
            try s.check(run.project.isInboxOpen, "the Inbox open", got: "closed")
        }
        try await s.step("Click ‹ Card: the card again, the session goes on") {
            try s.user.press(try s.ui.button("‹ Card", in: window))
        } expect: {
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
            _ = try s.ui.button("Back to terminal", in: window)
        }
        try await s.step("Select another row and come back: the terminal again") {
            try s.user.press(try run.row(InboxSample.Title.failure))
            try s.user.press(try run.row(InboxSample.Title.report))
        } expect: {
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        try await overAnotherProject(run, item: item)
        try await s.step("Close the Inbox: the session goes on") {
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(!run.project.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
            try s.check(
                FileManager.default.fileExists(atPath: files.path(percentEncoded: false)),
                "its files there",
                got: "gone"
            )
        }
        try await s.step("Press ⌘8") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(run.project.isInboxOpen, "the Inbox open", got: "closed")
        }
    }

    /// Clicks the tab of a project in the title bar, the highest label of that name in the window.
    private static func clickProjectTab(_ name: String, _ run: InboxRun) throws {
        let (s, window) = (run.s, run.window)
        let middles = s.ui.labels(name, in: window).map { label in
            label.convert(NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil)
        }
        let tab = try s.found(middles.max { $0.y < $1.y }, "the tab of \(name)")
        try s.user.click(at: tab, in: window)
    }

    /// A click on another project's tab leaves the Inbox and its terminal where they are.
    private static func overAnotherProject(_ run: InboxRun, item: InboxItem) async throws {
        let (s, window) = (run.s, run.window)
        let other = try await s.prepare("Another project in the window") {
            let repo = try await s.disk.makeRepository("ledger")
            return await s.app.store.open(repo, in: s.app.store.window(of: run.project), focus: false)
        }
        try await s.step("Click the tab of ledger: the Inbox stays, with the terminal") {
            try clickProjectTab("ledger", run)
        } expect: {
            try s.check(other.isInboxOpen, "the Inbox over ledger", got: "closed")
            try s.check(!run.project.isInboxOpen, "billing behind it", got: "open")
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        await s.shot("inbox-over-another-project", of: window)
        try await s.step("Click the tab of billing: the same Inbox") {
            try clickProjectTab("billing", run)
        } expect: {
            try s.check(run.project.isInboxOpen, "the Inbox over billing", got: "closed")
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        try await s.prepare("Close ledger") { s.app.store.closeProject(other) }
        try await s.step("ledger's tab goes, and with it the view whose rail would be pressed next") {
        } expect: {
            try s.check(s.ui.labels("ledger", in: window).isEmpty, "no tab of ledger", got: "still there")
        }
    }

    private static func archiveSession(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.report)
        let pane = try run.session(of: item)
        try await s.prepare("The agent works") {
            run.send(.sessionStart, from: pane)
            run.send(.userPromptSubmit, from: pane)
        }
        try await s.step("Click ‹ Card, then Archive: a busy agent asks first") {
            try s.user.press(try s.ui.button("‹ Card", in: window))
        } expect: {
            _ = try s.ui.button("Archive", in: window)
            try ScenarioCheckFailure.requireEqual(run.panes.state(ofItem: item.id), .busy, "the session")
        }
        try await s.step("Click Archive") {
            try s.user.press(try s.ui.button("Archive", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Archive and stop the agent?", in: window)
            _ = try s.ui.label(InboxSample.Title.report, in: window, inside: dialog)
            _ = try s.ui.label("inbox", in: window, inside: dialog)
        }
        await s.shot("inbox-archive-busy", of: window)
        try await s.step("Click Cancel: nothing changed") {
            let dialog = try s.ui.requireDialog("Archive and stop the agent?", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Archive and stop the agent?", in: window) == nil, "the dialog gone", got: "open")
            try s.check(run.inbox.item(item.id)?.archivedAt == nil, "the item in the Inbox", got: "in Archive")
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
        }
        try await s.prepare("The agent finishes its turn") {
            run.send(.stop, from: pane)
        }
        let folder = try s.found(run.inbox.supportFolder, "the data folder")
        let files = AutomationSessionFolder(folder: folder).files(ofItem: item.id)
        try await s.step("Click Archive: an idle agent ends quietly") {
            try s.user.press(try s.ui.button("Archive", in: window))
        } expect: {
            try s.check(s.ui.dialog("Archive and stop the agent?", in: window) == nil, "no question", got: "the dialog")
            try s.check(run.inbox.item(item.id)?.archivedAt != nil, "the item in Archive", got: "in the Inbox")
            try s.check(run.panes.pane(ofItem: item.id) == nil, "the session ended", got: "alive")
            try s.check(
                !FileManager.default.fileExists(atPath: files.path(percentEncoded: false)),
                "its files gone",
                got: "there"
            )
            _ = try s.notice("Archived", saying: InboxSample.Title.report, in: window)
        }
        try await s.step("Click Undo: the report is back") {
            let notice = try s.notice("Archived", saying: InboxSample.Title.report, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(run.inbox.item(item.id)?.archivedAt == nil, "the report back", got: "in Archive")
        }
    }

    private static func sessionEnds(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.noProject)
        try await s.step("Click Continue in terminal", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Continue in terminal", in: window))
        } expect: {
            let pane = try run.session(of: item)
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Fake claude is ready"), "the stand-in up", got: text)
            try s.requireTyping(into: pane, in: window)
        }
        try await s.prepare("The agent reported in") {
            run.send(.sessionStart, from: try run.session(of: item))
        }
        try await s.step("Type /exit: the card again, and a notice", within: .seconds(30)) {
            s.user.type("/exit\n", in: window)
        } expect: {
            try s.check(run.panes.pane(ofItem: item.id) == nil, "the session ended", got: "alive")
            _ = try s.ui.button("Continue in terminal", in: window)
            _ = try s.notice("Session ended", saying: item.title, in: window)
        }
        await s.shot("inbox-session-ended", of: window)
    }

    // MARK: - Started tasks

    /// Has the agent of a started task run into the usage limit: the task is not over, so its card stays working
    /// and the queued one does not take its place, before the limit starts over and after.
    private static func limitedTask(_ run: InboxRun) async throws {
        let (s, project) = (run.s, run.project)
        // The limit is the automation's own, and the new one has no task yet: one more than its limit waits.
        let places = Automation.defaultTasksAtOnce
        let titles = (0...places).map { "Fix part \($0 + 1)" }
        try await s.prepare(
            "An automation of billing that may start tasks runs and asks for \(titles.count) (start_task)"
        ) {
            let folder = try s.found(run.inbox.supportFolder, "the data folder")
            let id = UUID()
            let automation = Automation(
                id: id,
                name: "Fixes",
                projectPath: FilePaths.plainPath(of: run.repo),
                tools: [AutomationInboxTools.startTaskName]
            )
            _ = try await s.app.store.automations.create(automation, prompt: "Fix what the logs show.")
            await s.app.store.automations.refresh()
            let runID = UUID()
            try AutomationRunStore(folder: folder).write(
                AutomationRun(id: runID, automationID: id, status: .running, startedAt: Date())
            )
            let requests = AutomationRequestFolder(folder: folder)
            for title in titles {
                try requests.submit(
                    .startTask(AutomationTaskRequest(runID: runID, title: title, prompt: "Do: \(title)")),
                    now: Date()
                )
            }
            await run.inbox.takeRequests()
        }
        func task(_ title: String) -> InboxStartedTask? {
            run.inbox.items.lazy.compactMap { item -> InboxStartedTask? in
                guard item.title == title, case .started(let task) = item.kind else { return nil }
                return task
            }.first
        }
        // The requests are read in no set order: which task waits is known once they are taken.
        func tasks(_ status: InboxStartedTask.Status) -> [String] { titles.filter { task($0)?.status == status } }
        var picked: (limited: String, queued: String)?
        var limited: PaneModel?
        try await s.step(
            "Look at the tasks: those with a place start, the last one taken waits in the queue",
            within: .seconds(30)
        ) {
        } expect: {
            let working = tasks(.working)
            try ScenarioCheckFailure.requireEqual(working.count, places, "the tasks working")
            let queued = try s.found(tasks(.queued).first, "the task in the queue")
            let first = try s.found(working.first, "a working task")
            let path = try s.found(task(first)?.path, "the folder of “\(first)”")
            let workspace = try s.found(
                project.workspace(at: URL(filePath: path, directoryHint: .isDirectory)),
                "the workspace of “\(first)”"
            )
            let pane = try s.found(project.tab(for: workspace)?.agentPane, "the agent of “\(first)”")
            try s.check(pane.command != nil, "the agent launched", got: "not yet")
            picked = (first, queued)
            limited = pane
        }
        let (limitedTitle, queued) = try s.found(picked, "the tasks")
        let pane = try s.found(limited, "the limited task's agent")
        let reset = Date().addingTimeInterval(4)
        try await s.prepare(
            "The status line of the first task's agent shows its five-hour limit used up for 4 s; the agent starts, "
                + "works and runs into the limit (status line, SessionStart, UserPromptSubmit, StopFailure rate_limit)"
        ) {
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: reset))
            _ = s.app.store.statusLine(usage, fromAgent: pane.agentID)
            // The session Drakkar launched the agent with: hooks of another one would not reach its pane.
            let session = try s.found(pane.sessionID, "the session Drakkar started the agent with")
            for (name, error) in [
                (ClaudeHookEvent.Name.sessionStart, nil), (.userPromptSubmit, nil), (.stopFailure, "rate_limit"),
            ] {
                s.app.store.handle(ClaudeHookEvent(name: name, sessionID: session, agentID: pane.agentID, error: error))
            }
        }
        try await s.step("Look at the tasks at the limit: the first stays working, the last still waits") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(pane.displayStatus, .limit(resetsAt: reset), "the agent's status")
            try ScenarioCheckFailure.requireEqual(task(limitedTitle)?.status, .working, "the limited task's status")
            try ScenarioCheckFailure.requireEqual(task(queued)?.status, .queued, "the last task's status")
        }
        try await s.step("Wait until the limit starts over: the agent is idle, its task still working") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(pane.displayStatus, .idle, "the agent's status")
        }
        try await s.step("Look at the tasks a moment later: nothing took the first task's place") {
            // The Inbox follows its agents' statuses a moment after they change.
            try await Task.sleep(for: .seconds(1))
        } expect: {
            try ScenarioCheckFailure.requireEqual(task(limitedTitle)?.status, .working, "the limited task's status")
            try ScenarioCheckFailure.requireEqual(task(queued)?.status, .queued, "the last task's status")
        }
    }

    // MARK: - A banner with no window

    /// Clicking a banner comes from outside the app, so its request is made by hand.
    private static func bannerWithNoWindow(_ run: InboxRun) async throws {
        let s = run.s
        let item = try s.found(run.inbox.items.first { $0.title == InboxSample.Title.report }, "the report")
        try await s.prepare("Close every project window") {
            s.app.store.windows.forEach(s.app.store.closeWindow)
        }
        try await s.step("Click a banner: the project opened last opens, on the Inbox and the record") {
            run.inbox.show(item.id)
        } expect: {
            let window = try s.found(s.app.store.windows.first, "a project window")
            let project = try s.found(window.selectedProject, "the project in it")
            try ScenarioCheckFailure.requireEqual(
                project.project.root,
                s.app.store.projectToOpenForInbox,
                "the last project opened"
            )
            try s.check(project.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, item.id, "the record selected")
            try s.check(run.inbox.itemToShow == nil, "the request handled", got: "still waiting")
        }
    }
}

/// A run of the `inbox` scenario.
struct InboxRun {
    let s: ScenarioContext
    let window: NSWindow
    let project: ProjectStore
    let repo: URL
    let morningID: UUID
    let chatsID: UUID

    var inbox: InboxStore { s.app.store.inbox }
    var panes: InboxPanes { s.app.store.inboxPanes }

    /// Opens the project, Drakkar in front, with the stand-in as the program the background program runs.
    static func start(_ s: ScenarioContext) async throws -> InboxRun {
        let repo = try await s.prepare("Make the repository billing on main") {
            try await s.disk.makeRepository("billing")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Drakkar is in front, and the background program finds the stand-in") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = s.app.store.window(of: project)?.id
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"]
            await s.app.store.saveSettings(settings)
        }
        return InboxRun(s: s, window: window, project: project, repo: repo, morningID: UUID(), chatsID: UUID())
    }

    private var repoPath: String { FilePaths.plainPath(of: repo) }

    func addAutomations() async throws {
        let automations = s.app.store.automations
        try await s.prepare("Two automations, as the form makes them: allowed at once") {
            _ = try await automations.create(InboxSample.morningLogs(id: morningID, project: repoPath), prompt: "Logs.")
            _ = try await automations.create(InboxSample.chatRequests(id: chatsID), prompt: "Chats.")
            await automations.refresh()
        }
    }

    func addItems() async throws {
        try await s.prepare("The background program left its results") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder"))
            let items = InboxSample.items(morning: morningID, chats: chatsID, project: repoPath, now: Date())
            for item in items { try folder.write(item) }
            await inbox.reload()
        }
    }

    func addProblemReports() async throws {
        try await s.prepare("The background program left two reports of problems") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder"))
            let now = Date()
            try folder.write(InboxSample.problemsReport(morning: morningID, project: repoPath, now: now))
            try folder.write(InboxSample.problemNoProject(chats: chatsID, now: now))
            await inbox.reload()
        }
    }

    func addAgentsReport() async throws -> InboxItem {
        try await s.prepare("The background program left a report for the agents") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder"))
            let item = InboxSample.agentsReport(morning: morningID, project: repoPath, now: Date())
            try folder.write(item)
            await inbox.reload()
            return item
        }
    }

    /// Throws unless the open menu is the one of `Start agent` for an item with a project: where, and nothing else.
    func requirePlaceMenu() throws {
        let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
        try ScenarioCheckFailure.requireEqual(rows, ["In new workspace", "In main checkout"], "the rows of the menu")
        // Each row has its place only on the next pass of layout, and only then takes a press.
        for row in rows { _ = try s.ui.menuItem(row, in: window) }
    }

    /// The scroll view of the card on show.
    func cardScroll() throws(ScenarioCheckFailure) -> NSScrollView {
        let card = s.ui.views(in: window).first { $0 is InboxCardView }
        return try s.found(card?.enclosingScrollView, "the scroll view of the card")
    }

    /// The point in the window over the card's scroll view, for the wheel.
    func pointOverCard() throws(ScenarioCheckFailure) -> NSPoint {
        let scroll = try cardScroll()
        let frame = scroll.convert(scroll.bounds, to: nil)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    /// The problems on the card, in or out of sight, from the top down.
    func problemCards() throws(ScenarioCheckFailure) -> [InboxProblemCard] {
        guard let card = try cardScroll().documentView else { return [] }
        return UIProbe.subtree(card).compactMap { $0 as? InboxProblemCard }
    }

    /// The card of the problem titled `title`.
    func problemCard(_ title: String) throws(ScenarioCheckFailure) -> InboxProblemCard {
        let found = try problemCards().first { card in
            UIProbe.subtree(card).contains { ($0 as? NSTextField)?.stringValue == title }
        }
        return try s.found(found, "the card “\(title)”")
    }

    /// The pages of Markdown the card holds, in or out of sight, the body's first.
    func pageViews() throws(ScenarioCheckFailure) -> [MarkdownPreviewView] {
        guard let card = try cardScroll().documentView else { return [] }
        return UIProbe.subtree(card).compactMap { $0 as? MarkdownPreviewView }
    }

    /// How many pages of Markdown the card holds.
    func pages() throws(ScenarioCheckFailure) -> Int {
        try pageViews().count
    }

    /// Whether the card is on show at its full opacity, its page's height known.
    func isCardSettled() throws(ScenarioCheckFailure) -> Bool {
        (try cardScroll().documentView?.alphaValue ?? 0) == 1
    }

    /// The line breaks and code blocks of what `page` shows, -1 while it can't tell: a snapshot of a page proves nothing.
    func shape(of page: MarkdownPreviewView) async -> (breaks: Int, code: Int) {
        let breaks = await page.evaluate("return document.querySelectorAll('#md-root br').length", [:])
        let code = await page.evaluate("return document.querySelectorAll('#md-root pre').length", [:])
        return ((breaks as? NSNumber)?.intValue ?? -1, (code as? NSNumber)?.intValue ?? -1)
    }

    /// What the labels inside `view` read.
    func texts(of view: NSView) -> [String] {
        UIProbe.subtree(view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    /// A row or a row of decisions by what it reads.
    func pressable(_ name: String) throws(ScenarioCheckFailure) -> NSView {
        let found = s.ui.views(in: window).first {
            $0.isAccessibilityElement() && $0.accessibilityRole() == .button && $0.accessibilityLabel() == name
                && UIProbe.isOnScreen($0)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "“\(name)” to press", actual: s.ui.summary(of: window))
        }
        return found
    }

    func row(_ title: String) throws(ScenarioCheckFailure) -> NSView {
        try pressable(title)
    }

    /// Selects the row and waits for its card.
    @discardableResult
    func selectRow(_ title: String) async throws -> InboxItem {
        let item = try s.found(inbox.items.first { $0.title == title }, "the item “\(title)”")
        try await s.step("Select “\(title)”") {
            try s.user.press(try row(title))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, item.id, "the selection")
            // The row and the card's title: the next step must not press a button of the card before it.
            let titles = s.ui.labels(title, in: window).count
            try s.check(
                panes.showsTerminal(ofItem: item.id) || titles == 2,
                "its card on show",
                got: "\(titles) titles"
            )
        }
        return item
    }

    func chip() throws(ScenarioCheckFailure) -> NSView {
        try s.found(s.ui.views(in: window).first { $0 is FilterChip && UIProbe.isOnScreen($0) }, "the Project chip")
    }

    func segment(_ title: String) throws(ScenarioCheckFailure) -> NSView {
        let found = s.ui.views(in: window).first {
            $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == title && UIProbe.isOnScreen($0)
        }
        return try s.found(found, "the segment “\(title)”")
    }

    func session(of item: InboxItem) throws(ScenarioCheckFailure) -> PaneModel {
        try s.found(panes.pane(ofItem: item.id), "the session of “\(item.title)”")
    }

    /// Hands the app an event of the agent of `pane` as the hook server does: the stand-in sends none.
    ///
    /// - Parameters:
    ///   - name: The event.
    ///   - pane: The agent's pane.
    ///   - session: The session it comes from, for a pane that doesn't know its own yet.
    ///   - tool: The tool it is about.
    func send(_ name: ClaudeHookEvent.Name, from pane: PaneModel, session: String? = nil, tool: String? = nil) {
        s.app.store.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: session ?? pane.sessionID ?? "session",
                agentID: pane.agentID,
                toolName: tool
            )
        )
    }
}
