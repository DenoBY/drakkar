#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The Inbox over a project, with automations and results of its own and the stand-in claude for their sessions.
///
/// ⌘8 and the rail's icon open it over the mode and take it back to where it was. Its cards take a task or a problem to
/// the backlog or to an agent, send a question's answer to the background program, which resumes the stand-in, and
/// lead to the automation's Tools. The icon `Continue in terminal` runs the stand-in with what its run had; the icon
/// Archive asks about a busy session and ends an idle one quietly. `Start agent` asks where the agent runs, and the
/// point follows that agent (``agentStates(_:)``). A row's right click offers what the card does and Delete, which
/// Undo takes back; a failure reads as its explanation with its output folded; a task in the queue leads to its
/// automation's Tasks at once.
///
/// A scenario's app never becomes active, so it can't show that a launch with a waiting request to start a task stays
/// behind other apps.
enum InboxScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Inbox/",
            "Sources/DrakkarModel/Automations/InboxItem.swift",
            "Sources/DrakkarCore/Design/TagPalette.swift",
            "Sources/DrakkarState/Automations/InboxPanes.swift",
            "Sources/DrakkarState/Automations/InboxApp.swift",
            "Sources/DrakkarState/Automations/InboxProject.swift",
            "Sources/DrakkarState/Automations/InboxStore.swift",
            "Sources/DrakkarState/Automations/InboxGroups.swift",
            "Sources/DrakkarUI/Components/ListHeading.swift",
            "Sources/DrakkarState/Automations/InboxStore+Plan.swift",
            "Sources/DrakkarState/Automations/InboxStore+TakenPoints.swift",
            "Sources/DrakkarState/Automations/InboxStore+Tasks.swift",
            "Sources/DrakkarState/Automations/InboxStore+Delete.swift",
            "Sources/DrakkarState/Automations/InboxStore+Selection.swift",
            "Sources/DrakkarState/Automations/AutomationServices.swift",
            "Sources/Drakkar/Debug/Scenarios/InboxScenario+Agents.swift",
            "Sources/Drakkar/Debug/Scenarios/InboxScenario+IdleSession.swift",
            "Sources/DrakkarHost/Agents/EngineIdleEnds.swift",
            "Sources/DrakkarState/Automations/AutomationNotice.swift",
            "Sources/DrakkarUI/Sidebar/ModeRail.swift",
            "Sources/DrakkarUI/Window/ProjectView.swift",
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarState/App/InboxOpening.swift",
            "Sources/DrakkarServices/Claude/ClaudeLauncher.swift",
            "Sources/DrakkarServices/Automations/AutomationSessionFiles.swift",
            "Sources/Drakkar/Debug/InboxSample.swift"
        ),
        summary:
            "⌘8 and the rail's icon open the Inbox over the mode and return to it; the list has the question under "
            + "NEEDS AN ANSWER, then the days, ↓ goes over a heading, a filter drops the groups it empties, an "
            + "answered question goes to its day and Archive has no headings; a row's right click lights the row "
            + "and offers Continue in terminal, Archive and Delete, whose Undo brings the item and its file back; a "
            + "task or a problem goes to the backlog and to an agent; an answer resumes the stand-in claude and says "
            + "Sent to the agent; Allow in Tools leads to Tools; a failure reads as its explanation, Show output "
            + "unfolds its lines, the API error red, and Copy raw output copies what it printed; Continue in terminal "
            + "runs the session with its run's flags and a config outside the run files; with all read and answered "
            + "the segment has no number, the icon no dot, a failure read a grey dot and its red word; Esc goes to "
            + "the agent while it works, else back to the card, and ⌘W closes no tab under the Inbox; ⌘-click and "
            + "⇧-click select several, the right side says what they are, their menu, Archive "
            + "and ⌘⌫ act on all of them with one notice and one Undo, ⌘A selects every row and ↓ leaves one; "
            + "a session with nothing to do ends by itself unless it is in front of the user or holds text not sent, and "
            + "Continue in terminal goes on with it; "
            + "Archive asks about a busy agent and ends an idle one quietly; a banner's click with no project window "
            + "opens the last project and the Inbox; a report of problems shows cards whose Details opens in place and "
            + "whose Start agent puts a workspace on them, while a report with a plain plan stays as it was; deleting "
            + "the workspace of a taken point brings its buttons back, and that Delete's Undo brings Needs you; "
            + "Start agent asks where, and in the main checkout leaves the user in the Inbox; a point follows its agent "
            + "through Working in, Needs you, Agent finished and Done; its link leads to the pane or the session; a "
            + "tab closed before the agent finished frees the point, one closed after keeps Agent finished; a started "
            + "task whose agent runs into the usage limit stays working and keeps its place, the queued one does "
            + "not start, and after the limit starts over it is still working; the queued task tells its automation's "
            + "limit with the tasks that run, Change limit opens its General, and a higher Tasks at once starts it"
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
        try await severalAtOnce(run)
        try await allRead(run)
        try await problemCards(run)
        try await problemNoProject(run)
        try await oldPlanStays(run)
        try await agentStates(run)
        try await terminal(run)
        try await idleSessionEnds(run)
        try await archiveSession(run)
        try await sessionEnds(run)
        let queued = try await limitedTask(run)
        try await changeLimit(run, queued: queued)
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
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
        try await s.step("The results came: the question, over the days, is selected and counts as read") {
        } expect: {
            try s.check(run.inbox.visibleItems.count == 6, "6 items listed", got: "\(run.inbox.visibleItems.count)")
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.question,
                "the selection"
            )
            try run.requireGroups(
                question: InboxSample.Title.question,
                [
                    InboxSample.Title.report, InboxSample.Title.noProject, "Run failed", InboxSample.Title.digest,
                    InboxSample.Title.repositories,
                ]
            )
            let older = run.texts(of: try run.row(InboxSample.Title.noProject))
            try s.check(older.contains { $0.count == 5 && $0.contains(":") }, "the clock alone", got: "\(older)")
            let report = try run.row(InboxSample.Title.report)
            try s.check(!run.isLit(report), "a row not chosen unlit", got: "lit")
            // The head over the list stands on the tab strip's line, as the bars of the modes.
            let switcher = try s.found(try run.segment("Archive").superview, "Inbox | Archive")
            try s.ui.requireStripHigh(try s.found(switcher.superview, "the head over the list"), in: window)
            try s.ui.requireOnStripLine(switcher, in: window)
        }
        try await s.step("Right-click the report's row: its own menu, not the side panel's, and the row lit") {
            try s.user.rightClick(try run.row(InboxSample.Title.report))
        } expect: {
            let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try ScenarioCheckFailure.requireEqual(
                rows,
                ["Continue in terminal", "Archive", "Delete"],
                "the rows of the menu"
            )
            let delete = run.texts(of: try s.ui.menuItem("Delete", in: window))
            try s.check(delete.contains("⌘⌫"), "Delete with ⌘⌫", got: "\(delete)")
            try s.check(run.isLit(try run.row(InboxSample.Title.report)), "the row of the menu lit", got: "unlit")
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.question,
                "the selection, as it was"
            )
        }
        await s.shot("inbox-row-menu", of: window)
        try await s.step("Press Esc: the menu closes, the row goes out") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "the menu closed", got: "still open")
            try s.check(!run.isLit(try run.row(InboxSample.Title.report)), "the row unlit", got: "lit")
            try s.check(project.viewState.isInboxOpen, "the Inbox still open", got: "closed")
        }
        try await s.step("Press ⌘8 again: back on the project, a dot on the icon") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            let dot = try s.found(s.app.store.inbox.railDot, "the Inbox's dot")
            try ScenarioCheckFailure.requireEqual(dot.status, .error, "the dot of a failure, the most important")
            try s.check(dot.isUnseen, "the ring of what was not seen", got: "none")
        }
        await s.shot("inbox-closed-dot", of: window)
        try await s.step("Press ⌘3, then click Inbox in the rail: it opens over the Backlog") {
            try s.user.press("3", .command, in: window)
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode, as it was")
            let mode = try s.ui.railButton("Backlog", in: window)
            try s.check(!mode.isAccessibilitySelected(), "the Backlog icon not lit", got: "lit")
            let inbox = try s.ui.railButton("Inbox", in: window)
            try s.check(inbox.isAccessibilitySelected(), "the Inbox icon lit", got: "not lit")
        }
        try await s.step("Click Inbox in the rail again: back on the Backlog") {
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
        }
        try await s.step("Press ⌘8, then ⌘3: the mode's own key returns to the Backlog with its panel as it was") {
            try s.user.press("8", .command, in: window)
            try s.user.press("3", .command, in: window)
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
        }
        try await s.step("Press ⌘1: Workspaces") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            let mode = try s.ui.railButton("Workspaces", in: window)
            try s.check(mode.isAccessibilitySelected(), "the Workspaces icon lit", got: "not lit")
        }
        // A terminal for the Inbox to cover: the project opened with none.
        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }
        try await s.step("Click Shell: a terminal on show", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            try s.check(shownTerminals(in: window) > 0, "a terminal on show", got: "none")
        }
        try await s.step("Press ⌘8: the Inbox over Workspaces") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            _ = try run.row(InboxSample.Title.report)
            let keys = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
            try s.check(keys.contains("InboxRowsView"), "the list with the keyboard", got: keys)
            // A covered terminal's I-beam rect would stay live under the Inbox and keep a link's hand off its text.
            let shown = shownTerminals(in: window)
            try s.check(shown == 0, "no terminal shown under the Inbox", got: "\(shown)")
        }
        try await s.step("Press ↓: from the question over the heading to the first row of the days") {
            s.user.pressInFocus(String(UnicodeScalar(NSDownArrowFunctionKey) ?? " "), [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                run.inbox.selectedItem?.title,
                InboxSample.Title.report,
                "the selection"
            )
        }
        try await s.step("Press Esc: the Inbox closes") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(shownTerminals(in: window) > 0, "the terminals shown again", got: "none")
        }
        try await s.step("Press ⌘8") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
            try s.check(!run.project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(!run.inbox.isScreenOpen, "the screen told", got: "still open")
        }
        try await s.step("Click Show on a notice of an unread report: read at once") {
            run.inbox.show(unread.id)
        } expect: {
            try s.check(run.project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
            _ = try s.ui.label("3 of 6", in: window)
            try run.requireGroups(
                question: InboxSample.Title.question,
                [InboxSample.Title.noProject, InboxSample.Title.digest]
            )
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
            try ScenarioCheckFailure.requireEqual(try run.listed(), [InboxSample.Title.archived], "the flat list")
            _ = try run.iconButton("Restore to Inbox")
            try s.check(
                (try? run.iconButton("Archive")) == nil && (try? run.iconButton("Continue in terminal")) == nil,
                "Restore to Inbox alone",
                got: "Archive or Continue in terminal"
            )
        }
        await s.shot("inbox-archive", of: window)
        // The question waits for its answer, and three rows were never selected: the segment counts what asks.
        try await s.step("Click Inbox 4: the list again") {
            try s.user.press(try run.segment("Inbox 4"))
        } expect: {
            try s.check(run.inbox.visibleItems.count == 6, "6 items listed", got: "\(run.inbox.visibleItems.count)")
            _ = try run.row(InboxSample.Title.report)
        }
    }

    // MARK: - A plan

    private static func planOfProject(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        let report = try await run.selectRow(InboxSample.Title.report)
        try await s.step("Look at the report: the context line over its title, Tasks with a plate, no footer") {
        } expect: {
            let context = s.ui.views(in: window).compactMap { $0 as? NSTextField }.map(\.stringValue).filter {
                $0.hasPrefix("Report · Утренние логи · billing · ")
            }
            try s.check(
                context.count == 1 && context.allSatisfy { $0.hasSuffix(" · 3m 12s · 18.4k tokens") },
                "the context line: kind, automation, project, when, how long and the tokens",
                got: "\(context)"
            )
            let footer = s.ui.views(in: window).compactMap { $0 as? NSTextField }.filter {
                $0.stringValue.hasPrefix("Утренние логи · billing · ")
            }
            try s.check(footer.isEmpty, "no footer of the run", got: "\(footer.map(\.stringValue))")
            _ = try s.ui.label("3 tasks", in: window)
            _ = try s.ui.label("Tasks", in: window)
            _ = try run.iconButton("Continue in terminal")
            _ = try run.iconButton("Archive")
        }
        await s.shot("inbox-report", of: window)
        let backlog = try s.found(project.rootBacklog, "the backlog of billing")
        try await s.step("Click Add to Backlog on the first point: a task, no agent") {
            try s.user.press(try s.ui.button("Add to Backlog", in: window))
        } expect: {
            try s.check(
                backlog.tasks.contains { $0.title == "Исправить 500 на /invoices/export" },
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
        try await s.step("Choose New workspace: a workspace with an agent", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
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
            try s.check(project.viewState.isInboxOpen, "the Inbox still open", got: "closed")
        }
        await s.shot("inbox-agent-started", of: window)
        try await s.step("Click Go to workspace: the Inbox gives way to it") {
            try s.user.press(try s.ui.button("Go to workspace", in: window))
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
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
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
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
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
        let (s, window) = (run.s, run.window)
        s.ui.exposeSwiftUIAccessibility()
        let warning =
            "Agent wasn't allowed to use \(InboxSample.refusedTool) — this report may be missing what it would have "
            + "found."
        try await s.step("The refused tool stands on a bar over the report's text, with Allow in Tools") {
        } expect: {
            let bar = try s.ui.label(warning, in: window)
            let allow = try s.ui.button("Allow in Tools", in: window)
            let barFrame = bar.convert(bar.bounds, to: nil)
            let allowFrame = allow.convert(allow.bounds, to: nil)
            try s.check(
                barFrame.maxX <= allowFrame.minX,
                "Allow in Tools at its right",
                got: "\(barFrame), \(allowFrame)"
            )
        }
        try await s.step("Click Allow in Tools: it leads to Tools, ticks nothing") {
            try s.user.press(try s.ui.button("Allow in Tools", in: window))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("Automations", in: settings)
            let name = s.ui.views(in: settings).compactMap { $0 as? NSTextField }.first {
                $0.isEditable && $0.stringValue == "Утренние логи"
            }
            try s.check(name != nil, "Утренние логи selected", got: s.ui.summary(of: settings))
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
            return try s.found(
                await s.app.store.open(web.deletingLastPathComponent(), focus: false),
                "the project shop"
            )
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
            _ = try s.ui.label("Sent to the agent", in: window)
            try s.check((try? run.pressable("admin-panel")) == nil, "the other choice gone", got: "still there")
            let word = (try run.row(InboxSample.Title.question).accessibilityValue() as? String) ?? ""
            try s.check(word.hasPrefix("answered · "), "the row answered", got: word)
            let listed = try run.listed()
            try s.check(!listed.contains("NEEDS AN ANSWER"), "the question under its day", got: "\(listed)")
        }
        await s.shot("inbox-answered", of: window)
    }

    // MARK: - The other cards

    private static func otherCards(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        try await timedOut(run)
        try await refusedByNetwork(run)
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

    // MARK: - Failures

    /// The run that timed out reads as Drakkar explains its own code: no link, Run again, the output folded.
    private static func timedOut(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        _ = try await run.selectRow("Run failed", of: "Утренние логи", card: InboxSample.Title.failure)
        try await s.step("The run that timed out reads as Drakkar explains it, its output folded") {
        } expect: {
            _ = try s.ui.label("The time limit stopped the run. The next one runs on schedule.", in: window)
            _ = try s.ui.button("Run again", in: window)
            _ = try s.ui.button("Show output · 2 events", in: window)
            try s.check((try? s.ui.button("Copy raw output", in: window)) == nil, "no Copy raw output", got: "there")
            _ = try run.iconButton("Continue in terminal")
            _ = try run.iconButton("Archive")
        }
        await s.shot("inbox-failure", of: window)
    }

    /// A run the network refused before the API reads as its agent explains the code, its output in lines a person
    /// reads; the row's menu sends it to the Trash, and Undo brings it back.
    private static func refusedByNetwork(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let automation = "Проверка primrose.example"
        let item = try await s.prepare("A run of a third automation failed a day ago: the network refused it") {
            let check = UUID()
            let automations = s.app.store.automations
            _ = try await automations.create(InboxSample.siteCheck(id: check, project: run.repoPath), prompt: "Check.")
            await automations.refresh()
            let item = InboxSample.blockedRun(check: check, project: run.repoPath, now: Date())
            try InboxFolder(folder: try s.found(run.inbox.supportFolder, "the data folder").url).write(item)
            await run.inbox.reload()
            return item
        }
        try await s.step("Its row is in the list, Run failed") {
        } expect: {
            _ = try run.row("Run failed", of: automation)
        }
        _ = try await run.selectRow("Run failed", of: automation, card: InboxSample.Title.blocked)
        let apiError = "403 network_edge_blocked"
        let lines = [
            "session started · model claude-opus · project billing", "API response: \(apiError)",
            "run ended with an error · 0 tokens",
        ]
        try await s.step("It reads as its agent explains the code: what happened, What to do and its link, Run again") {
        } expect: {
            let context = s.ui.views(in: window).compactMap { $0 as? NSTextField }.map(\.stringValue).filter {
                $0.hasPrefix("Failed · \(automation) · billing · ")
            }
            try s.check(
                context.count == 1 && context.allSatisfy { $0.hasSuffix(" · 55s") },
                "the context line, no tokens of a run that took none",
                got: "\(context)"
            )
            let reason = s.ui.views(in: window).compactMap { $0 as? NSTextField }.first {
                $0.stringValue.hasPrefix("The request was stopped before it reached Anthropic’s API")
            }
            try s.check(reason != nil, "the reason in Drakkar's words", got: s.ui.summary(of: window))
            _ = try s.ui.label("What to do: Check your VPN or network and run again.", in: window)
            _ = try s.ui.button("Supported regions ↗", in: window)
            _ = try s.ui.button("Run again", in: window)
            _ = try s.ui.button("Show output · \(lines.count) events", in: window)
            let raw = s.ui.views(in: window).compactMap { $0 as? NSTextField }.filter {
                $0.stringValue.contains("API Error:") || $0.stringValue.contains(#"{"type""#)
            }
            try s.check(raw.isEmpty, "not the agent's text of the error", got: "\(raw.map(\.stringValue))")
        }
        await s.shot("inbox-failure-explained", of: window)
        try await s.step("Click Show output: its lines as a person reads them, and Copy raw output") {
            try s.user.press(try s.ui.button("Show output · \(lines.count) events", in: window))
        } expect: {
            _ = try s.ui.button("Hide output · \(lines.count) events", in: window)
            _ = try s.ui.button("Copy raw output", in: window)
            let card = try s.found(s.ui.views(in: window).first { $0 is InboxCardView }, "the card")
            let texts = UIProbe.subtree(card).compactMap { $0 as? SelectableText }
            let output = try s.found(
                texts.first { $0.string == lines.joined(separator: "\n") },
                "the output's lines",
                got: "\(texts.map(\.string).filter { !$0.isEmpty })"
            )
            // Only the API error's status and code read red, in the colour of errors.
            let shown = output.attributedString()
            let red = (0..<shown.length).filter {
                shown.attribute(.foregroundColor, at: $0, effectiveRange: nil) as? NSColor
                    == Theme.Color.statusError.nsColor
            }
            let error = (shown.string as NSString).range(of: apiError)
            try ScenarioCheckFailure.requireEqual(red, Array(error.location..<NSMaxRange(error)), "the red part")
        }
        await s.shot("inbox-failure-output", of: window)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.drakkar.scenarios.inbox.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        try await s.step("Click Copy raw output: what the agent printed, as it printed it") {
            let card = try s.found(s.ui.views(in: window).first { $0 is InboxCardView } as? InboxCardView, "the card")
            card.pasteboard = pasteboard
            try s.user.press(try s.ui.button("Copy raw output", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                pasteboard.string(forType: .string),
                InboxSample.blockedOutput,
                "what was copied"
            )
        }
        try await s.step("Click Hide output: folded again") {
            try s.user.press(try s.ui.button("Hide output · \(lines.count) events", in: window))
        } expect: {
            _ = try s.ui.button("Show output · \(lines.count) events", in: window)
            try s.check((try? s.ui.button("Copy raw output", in: window)) == nil, "no Copy raw output", got: "there")
        }
        try await deleteAndUndo(run, item: item, automation: automation)
    }

    /// Delete of a row's menu sends the item's file to the Trash, and the notice's Undo brings both back.
    private static func deleteAndUndo(_ run: InboxRun, item: InboxItem, automation: String) async throws {
        let (s, window) = (run.s, run.window)
        let folder = InboxFolder(folder: try s.found(run.inbox.supportFolder, "the data folder").url)
        try await s.step("Right-click its row: Continue in terminal, Archive, Delete") {
            try s.user.rightClick(try run.row(item.title, of: automation))
        } expect: {
            let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try ScenarioCheckFailure.requireEqual(
                rows,
                ["Continue in terminal", "Archive", "Delete"],
                "the rows of the menu"
            )
            // A row of a menu takes a press once it has its place, on the next pass of layout.
            _ = try s.ui.menuItem("Delete", in: window)
        }
        await s.shot("inbox-row-menu-failure", of: window)
        try await s.step("Choose Delete: the item and its file go, with no question") {
            try s.user.press(try s.ui.menuItem("Delete", in: window))
        } expect: {
            try s.check(s.ui.dialog("Delete and stop the agent?", in: window) == nil, "no question", got: "the dialog")
            try s.check(run.inbox.item(item.id) == nil, "the item gone", got: "still listed")
            try s.check((try? run.row(item.title, of: automation)) == nil, "its row gone", got: "still there")
            try s.check(folder.item(item.id) == nil, "its file in the Trash", got: "still in the Inbox folder")
            try s.check(run.inbox.selectedID != item.id, "another row selected", got: "still the deleted one")
            _ = try s.notice("Deleted", saying: item.title, in: window)
        }
        await s.shot("inbox-deleted", of: window)
        try await s.step("Click Undo: the item, its file and the selection are back") {
            let notice = try s.notice("Deleted", saying: item.title, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try s.check(folder.item(item.id) != nil, "its file back", got: "still in the Trash")
            try s.check(run.inbox.item(item.id) != nil, "the item back", got: "gone")
            try ScenarioCheckFailure.requireEqual(run.inbox.selectedID, item.id, "the selection")
            _ = try run.row(item.title, of: automation)
            _ = try s.ui.label(InboxSample.Title.blocked, in: window)
        }
    }

    // MARK: - All read

    /// With every item read and the question answered nothing asks: no number, no dot on the icon, grey row dots.
    private static func allRead(_ run: InboxRun) async throws {
        let (s, window, project) = (run.s, run.window, run.project)
        try await s.step("All is read and answered: the segment is Inbox, a failure read has a grey dot, a red word") {
        } expect: {
            _ = try run.segment("Inbox")
            let row = try run.row("Run failed", of: "Утренние логи")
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
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try s.check(s.app.store.inbox.railDot == nil, "nothing to come back to", got: "a dot")
            try ScenarioCheckFailure.requireEqual(try s.ui.railDot(of: "Inbox", in: window), .hidden, "the icon's dot")
        }
        await s.shot("inbox-all-read-closed", of: window)
        try await s.step("Press ⌘8: the Inbox again") {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
        try await s.step("The problems show as cards: plates, what has no group first, urgent first, one page of text")
        {
        } expect: {
            try run.requirePlaques(["● 2 urgent", "● 2 high", "1 normal", "1 task"])
            let cards = try run.problemCards()
            try s.check(cards.count == 5, "5 cards", got: "\(cards.count)")
            let first = try s.found(cards.first, "the first card")
            _ = try s.ui.label(InboxSample.urgentProblem, in: window, inside: first)
            _ = try s.ui.label("#export", in: window, inside: first)
            let edges = cards.map(\.edgeColor)
            let expected: [RGBA?] = [
                Theme.Color.statusError, Theme.Color.statusError, Theme.Color.statusWaiting, Theme.Color.statusWaiting,
                nil,
            ]
            try ScenarioCheckFailure.requireEqual(edges, expected, "the edges: urgent red, high yellow, normal none")
            let fixes = UIProbe.subtree(first).compactMap { ($0 as? SelectableText)?.string }
            try s.check(
                fixes.contains("Fix:\nПропускать счета без клиента и перечислять их в конце выгрузки."),
                "the solution as Fix:",
                got: "\(fixes)"
            )
            _ = try s.ui.label("Tasks", in: window)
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
            _ = try s.ui.label("Платежи", in: window)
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
        let webhook = "Вебхук оплаты теряет событие после 429"
        let rates = "Курс валют запрашивается на каждый счёт"
        try await s.step("Click Start agent on the urgent card: a menu asks where") {
            let card = try run.problemCard(webhook)
            try s.user.press(try s.ui.button("Start agent", in: window, inside: card))
        } expect: {
            try run.requirePlaceMenu()
        }
        try await s.step(
            "Choose New workspace twice before the first has begun: one workspace",
            within: .seconds(30)
        ) {
            let card = try run.problemCard(webhook)
            let start = try s.ui.button("Start agent", in: window, inside: card)
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
            try s.user.press(start)
            // The rows of a menu get their place on the next pass of layout, and this one waits for nothing.
            window.contentView?.layoutSubtreeIfNeeded()
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
        } expect: {
            let taken = try plan().first { $0.title == webhook }?.taken
            try s.check(taken?.workspace != nil, "the point names its workspace", got: "\(String(describing: taken))")
            let card = try run.problemCard(webhook)
            _ = try s.ui.button("Go to workspace", in: window, inside: card)
            _ = try s.ui.button("Details", in: window, inside: card)
            try s.check(
                (try? s.ui.button("Start agent", in: window, inside: card)) == nil,
                "its actions gone",
                got: "still there"
            )
            // The level stays the card's: its edge, and the title in text-primary as on every card.
            let name = try s.ui.label(webhook, in: window, inside: card)
            try ScenarioCheckFailure.requireEqual((name as? TextLabel)?.color, Theme.Color.textPrimary, "the title")
            try ScenarioCheckFailure.requireEqual(card.edgeColor, Theme.Color.statusError, "the edge")
            let texts = UIProbe.subtree(card).count { $0 is SelectableText }
            try ScenarioCheckFailure.requireEqual(texts, 2, "the summary and Fix: kept")
            try run.requirePlaques(["● 2 urgent", "● 2 high", "1 normal", "1 task"])
        }
        await s.shot("inbox-problem-started", of: window)
        try await s.step("Click Add to Backlog on the next card: a task, no second agent") {
            let card = try run.problemCard(rates)
            try s.user.press(try s.ui.button("Add to Backlog", in: window, inside: card))
        } expect: {
            let card = try run.problemCard(rates)
            _ = try s.ui.label("In billing backlog", in: window, inside: card)
            try s.check(
                project.workspaces.count == workspaces + 1,
                "a single workspace, for the second start too",
                got: "\(project.workspaces.count - workspaces)"
            )
            let edges = try [InboxSample.urgentProblem, webhook, rates].map { title in
                let details = try s.ui.button("Details", in: window, inside: try run.problemCard(title))
                return details.convert(details.bounds, to: nil).minX
            }
            try s.check(Set(edges).count == 1, "Details at one edge, taken or not", got: "\(edges)")
        }
        await s.shot("inbox-problem-backlog", of: window)
        try await s.step("Click Undo: the card can be taken again") {
            let card = try run.problemCard(rates)
            try s.user.press(try s.ui.button("Undo", in: window, inside: card))
        } expect: {
            let card = try run.problemCard(rates)
            _ = try s.ui.button("Add to Backlog", in: window, inside: card)
            _ = try s.ui.button("Start agent", in: window, inside: card)
            try s.check(
                (try? s.ui.button("Undo", in: window, inside: card)) == nil,
                "no Undo left",
                got: "still there"
            )
        }
        try await refusedAtItsCard(run)
    }

    /// A failing `post-checkout` hook refuses the worktree: the refusal stands on the card that was clicked, and goes
    /// once taking it works.
    private static func refusedAtItsCard(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let title = "Курс валют запрашивается на каждый счёт"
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
        try await s.step("Choose New workspace: the refusal stands on that card", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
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
        try await s.step("Choose New workspace: it works and the refusal goes", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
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
            let task = backlog.tasks.first { $0.title == "В форме счёта нет поля VAT" }
            try ScenarioCheckFailure.requireEqual(
                task?.body,
                "**Откуда:** `#billing-dev`, Анна, 11:20. Поле нужно в форме и в PDF счёта.",
                "the task's text"
            )
            _ = try s.ui.label("In billing backlog", in: window)
        }
    }

    private static func oldPlanStays(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        _ = try await run.selectRow(InboxSample.Title.repositories)
        try await s.step("A report of tasks alone: Tasks with its count, a plate of tasks, Start agent before Add") {
        } expect: {
            _ = try s.ui.label("Tasks", in: window)
            _ = try s.ui.label("Конкурент теперь берёт меньше за тот же тариф.", in: window)
            try s.check(try run.problemCards().isEmpty, "no cards of problems", got: "some")
            try s.check((try? s.ui.button("Details", in: window)) == nil, "no Details", got: "Details")
            try run.requirePlaques(["2 tasks"])
            let add = try s.ui.button("Add to Backlog", in: window)
            let start = try s.ui.button("Start agent", in: window)
            let addX = add.convert(add.bounds, to: nil).minX
            let startX = start.convert(start.bounds, to: nil).minX
            try s.check(startX < addX, "Start agent before Add to Backlog", got: "\(startX) and \(addX)")
        }
        await s.shot("inbox-plain-plan", of: window)
    }

    // MARK: - The terminal

    private static func terminal(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.report)
        let folder = try s.found(run.inbox.supportFolder, "the data folder")
        let files = AutomationSessionFolder(folder: folder).files(ofItem: item.id)
        let tabsUnderInbox = run.project.tabs.count
        try s.check(tabsUnderInbox > 0, "a tab under the Inbox", got: "none")
        try await s.step("Click Continue in terminal: its terminal takes the card's place", within: .seconds(30)) {
            try s.user.press(try run.iconButton("Continue in terminal"))
        } expect: {
            let pane = try run.session(of: item)
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Fake claude is ready"), "the stand-in up", got: text)
            try s.requireTyping(into: pane, in: window)
            _ = try run.iconButton(InboxRun.backToCard)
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
        try await s.step("Press ⌘W: off, and the tab under the Inbox stays") {
            try s.user.pressPastMenu("w", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.project.tabs.count, tabsUnderInbox, "the tabs of the project")
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
        }
        try await s.prepare("The agent works") {
            let pane = try run.session(of: item)
            run.send(.sessionStart, from: pane)
            run.send(.userPromptSubmit, from: pane)
        }
        try await s.step("Press Esc while the agent works: it goes to the agent, the terminal stays") {
            s.user.type("\u{1b}\n", in: window)
        } expect: {
            let pane = try run.session(of: item)
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Esc received."), "the stand-in told", got: text)
            try s.check(run.project.viewState.isInboxOpen, "the Inbox open", got: "closed")
        }
        try await s.prepare("The agent finishes its turn") {
            run.send(.stop, from: try run.session(of: item))
        }
        try await s.step("Press Esc: the card again, the Inbox and the session stay") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!run.panes.showsTerminal(ofItem: item.id), "the card on show", got: "the terminal")
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
            try s.check(run.project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            _ = try run.iconButton("Back to terminal")
        }
        try await s.step("Click Back to terminal") {
            try s.user.press(try run.iconButton("Back to terminal"))
        } expect: {
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        try await s.step("Click ×: the card again, the session goes on") {
            try s.user.press(try run.iconButton(InboxRun.backToCard))
        } expect: {
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
            _ = try run.iconButton("Back to terminal")
        }
        try await s.step("Select another row and come back: the terminal again") {
            try s.user.press(try run.row("Run failed", of: "Утренние логи"))
            try s.user.press(try run.row(InboxSample.Title.report))
        } expect: {
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        try await overAnotherProject(run, item: item)
        try await s.step("Close the Inbox: the session goes on") {
            try s.user.press(try s.ui.railButton("Inbox", in: window))
        } expect: {
            try s.check(!run.project.viewState.isInboxOpen, "the Inbox closed", got: "open")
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
            try s.check(run.project.viewState.isInboxOpen, "the Inbox open", got: "closed")
        }
    }

    private static func projectTab(_ name: String, _ run: InboxRun) throws -> NSTextField {
        let (s, window) = (run.s, run.window)
        let titleBar = try s.found(s.ui.views(in: window).first { $0 is TitleBarView }, "the title bar")
        return try s.ui.label(name, in: window, inside: titleBar)
    }

    private static func clickProjectTab(_ name: String, _ run: InboxRun) throws {
        let (s, window) = (run.s, run.window)
        let tab = try projectTab(name, run)
        let middle = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
        try s.user.clickTracked(at: middle, in: window)
    }

    /// A click on another project's tab leaves the Inbox and its terminal where they are.
    private static func overAnotherProject(_ run: InboxRun, item: InboxItem) async throws {
        let (s, window) = (run.s, run.window)
        let other = try await s.prepare("Another project in the window") {
            let repo = try await s.disk.makeRepository("ledger")
            let opened = await s.app.store.open(repo, in: s.app.store.appWindows.window(of: run.project), focus: false)
            return try s.found(opened, "the project ledger")
        }
        try await s.step("ledger's tab comes beside billing's") {
        } expect: {
            _ = try projectTab("ledger", run)
        }
        try await s.step("Click the tab of ledger: the Inbox stays, with the terminal") {
            try clickProjectTab("ledger", run)
        } expect: {
            // The state changes at once, the window after it: a click back before that would switch nothing.
            try ScenarioCheckFailure.requireEqual(window.title, "ledger", "the project in the window")
            try s.check(other.viewState.isInboxOpen, "the Inbox over ledger", got: "closed")
            try s.check(!run.project.viewState.isInboxOpen, "billing behind it", got: "open")
            try s.check(run.panes.showsTerminal(ofItem: item.id), "the terminal on show", got: "the card")
            try s.requireTyping(into: try run.session(of: item), in: window)
            _ = try projectTab("billing", run)
        }
        await s.shot("inbox-over-another-project", of: window)
        try await s.step("Click the tab of billing: the same Inbox") {
            try clickProjectTab("billing", run)
        } expect: {
            try ScenarioCheckFailure.requireEqual(window.title, "billing", "the project in the window")
            try s.check(run.project.viewState.isInboxOpen, "the Inbox over billing", got: "closed")
            try s.requireTyping(into: try run.session(of: item), in: window)
        }
        try await s.prepare("Close ledger") { s.app.store.appWindows.closeProject(other) }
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
        try await s.step("Click ×, then Archive: a busy agent asks first") {
            try s.user.press(try run.iconButton(InboxRun.backToCard))
        } expect: {
            _ = try run.iconButton("Archive")
            try ScenarioCheckFailure.requireEqual(run.panes.state(ofItem: item.id), .busy, "the session")
        }
        try await s.step("Click Archive") {
            try s.user.press(try run.iconButton("Archive"))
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
        try await deleteBusy(run, item: item)
        try await s.prepare("The agent finishes its turn") {
            run.send(.stop, from: pane)
        }
        let folder = try s.found(run.inbox.supportFolder, "the data folder")
        let files = AutomationSessionFolder(folder: folder).files(ofItem: item.id)
        try await s.step("Click Archive: an idle agent ends quietly") {
            try s.user.press(try run.iconButton("Archive"))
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

    /// Delete of the row's menu asks about a busy agent as Archive does; Cancel leaves the item and its session.
    private static func deleteBusy(_ run: InboxRun, item: InboxItem) async throws {
        let (s, window) = (run.s, run.window)
        let inbox = InboxFolder(folder: try s.found(run.inbox.supportFolder, "the data folder").url)
        try await s.step("Right-click the row of the busy session: Back to terminal, Archive, Delete") {
            try s.user.rightClick(try run.row(item.title))
        } expect: {
            let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            try ScenarioCheckFailure.requireEqual(
                rows,
                ["Back to terminal", "Archive", "Delete"],
                "the rows of the menu"
            )
            _ = try s.ui.menuItem("Delete", in: window)
        }
        try await s.step("Choose Delete: a busy agent asks first") {
            try s.user.press(try s.ui.menuItem("Delete", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete and stop the agent?", in: window)
            _ = try s.ui.label("This agent stops, and the item goes to the Trash.", in: window, inside: dialog)
            _ = try s.ui.label(item.title, in: window, inside: dialog)
            _ = try s.ui.button("Delete", in: window, inside: dialog)
        }
        await s.shot("inbox-delete-busy", of: window)
        try await s.step("Click Cancel: nothing changed") {
            let dialog = try s.ui.requireDialog("Delete and stop the agent?", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete and stop the agent?", in: window) == nil, "the dialog gone", got: "open")
            try s.check(run.inbox.item(item.id) != nil, "the item listed", got: "gone")
            try s.check(inbox.item(item.id) != nil, "its file kept", got: "in the Trash")
            try s.check(run.panes.pane(ofItem: item.id) != nil, "the session alive", got: "gone")
        }
    }

    private static func sessionEnds(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.noProject)
        try await s.step("Click Continue in terminal", within: .seconds(30)) {
            try s.user.press(try run.iconButton("Continue in terminal"))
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
            _ = try run.iconButton("Continue in terminal")
            _ = try s.notice("Session ended", saying: item.title, in: window)
        }
        await s.shot("inbox-session-ended", of: window)
    }

    // MARK: - Started tasks

    /// Has the agent of a started task run into the usage limit: the task is not over, so its card stays working
    /// and the queued one does not take its place, before the limit starts over and after.
    /// - Returns: The title of the task that waits in the queue.
    private static func limitedTask(_ run: InboxRun) async throws -> String {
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
                projectPath: PathKey.plain(run.repo),
                tools: [AutomationInboxTools.startTaskName]
            )
            _ = try await s.app.store.automations.create(automation, prompt: "Fix what the logs show.")
            await s.app.store.automations.refresh()
            let runID = UUID()
            try AutomationRunStore(folder: folder.url).write(
                AutomationRun(id: runID, automationID: id, status: .running, startedAt: Date())
            )
            let requests = AutomationRequestFolder(folder: folder.url)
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
            let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the agent of “\(first)”")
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
            s.app.store.playUsage(usage, ofAgent: pane.agentID)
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
        // The Inbox follows its agents' statuses on a later turn, which shows nothing when it changes nothing: following
        // at once makes the look below read what that turn decides.
        try await s.prepare("The Inbox follows the idle agent") {
            s.app.store.inbox.followStartedTasks()
        }
        try await s.step("Look at the tasks: nothing took the first task's place") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(task(limitedTitle)?.status, .working, "the limited task's status")
            try ScenarioCheckFailure.requireEqual(task(queued)?.status, .queued, "the last task's status")
        }
        return queued
    }

    /// The task in the queue tells why it waits, with the tasks that hold its automation's places; `Change limit`
    /// opens that automation's General, where a higher Tasks at once starts it at once.
    private static func changeLimit(_ run: InboxRun, queued: String) async throws {
        let (s, window) = (run.s, run.window)
        let item = try s.found(run.inbox.items.first { $0.title == queued }, "the task in the queue")
        let running = run.inbox.items.compactMap { other -> InboxStartedTask? in
            guard other.automationID == item.automationID, case .started(let task) = other.kind,
                task.status == .working
            else { return nil }
            return task
        }
        try await s.step("The task in the queue is in the list") {
        } expect: {
            _ = try run.row(queued)
        }
        _ = try await run.selectRow(queued)
        try await s.step("Its card: In queue, the limit of Fixes with Change limit, and the tasks that run") {
        } expect: {
            _ = try s.ui.label("In queue", in: window)
            let note =
                "Fixes runs at most \(Automation.defaultTasksAtOnce) tasks at once; this one starts when one "
                + "of them ends."
            _ = try s.ui.label(note, in: window)
            _ = try s.ui.button("Change limit", in: window)
            try ScenarioCheckFailure.requireEqual(running.count, Automation.defaultTasksAtOnce, "the tasks that run")
            for task in running {
                let workspace = try s.found(task.workspace, "the workspace of “\(task.title)”")
                _ = try s.ui.label("Working in \(workspace)", in: window)
            }
            try s.check((try? run.iconButton("Continue in terminal")) == nil, "no session to go on with", got: "one")
        }
        await s.shot("inbox-queued", of: window)
        try await s.step("Click Change limit: Settings › Automations on Fixes, its Tasks at once at 3") {
            try s.user.press(try s.ui.button("Change limit", in: window))
        } expect: {
            let settings = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("Automations", in: settings)
            let name = s.ui.views(in: settings).compactMap { $0 as? NSTextField }.first {
                $0.isEditable && $0.stringValue == "Fixes"
            }
            try s.check(name != nil, "Fixes selected", got: s.ui.summary(of: settings))
            let field = try s.ui.accessibleButton("Tasks at once", in: settings)
            try ScenarioCheckFailure.requireEqual(field.value, "\(Automation.defaultTasksAtOnce)", "Tasks at once")
        }
        let higher = Automation.defaultTasksAtOnce + 1
        try await s.step("Click Tasks at once") {
            try s.user.press(try s.ui.accessibleButton("Tasks at once", in: try s.ui.settingsWindow()))
        } expect: {
            _ = try AutomationsSettingsScenario.option("\(higher)", in: try s.ui.settingsWindow(), s: s)
        }
        try await s.step("Choose \(higher): the task in the queue starts", within: .seconds(30)) {
            let settings = try s.ui.settingsWindow()
            try s.user.press(try AutomationsSettingsScenario.option("\(higher)", in: settings, s: s))
        } expect: {
            let entry = s.app.store.automations.entry(id: item.automationID)
            try ScenarioCheckFailure.requireEqual(entry?.automation?.tasksAtOnce, higher, "Tasks at once")
            guard case .started(let task)? = run.inbox.item(item.id)?.kind else {
                throw ScenarioCheckFailure(expected: "the task", actual: "gone")
            }
            try ScenarioCheckFailure.requireEqual(task.status, .working, "the task's status")
        }
        try await s.prepare("Settings goes away") {
            NSApp.windows.filter { $0.windowController is SettingsWindowController }.forEach { $0.orderOut(nil) }
        }
    }

    // MARK: - A banner with no window

    /// Clicking a banner comes from outside the app, so its request is made by hand.
    private static func bannerWithNoWindow(_ run: InboxRun) async throws {
        let s = run.s
        let item = try s.found(run.inbox.items.first { $0.title == InboxSample.Title.report }, "the report")
        try await s.prepare("Close every project window") {
            s.app.store.appWindows.windows.forEach(s.app.store.appWindows.closeWindow)
        }
        try await s.step("Click a banner: the project opened last opens, on the Inbox and the record") {
            run.inbox.show(item.id)
        } expect: {
            let window = try s.found(s.app.store.appWindows.windows.first, "a project window")
            let project = try s.found(window.selectedProject, "the project in it")
            let last = await s.app.store.projectToOpenForInbox()
            try ScenarioCheckFailure.requireEqual(project.project.root, last, "the last project opened")
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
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
            try await s.disk.makeGitRepository("billing")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("Drakkar is in front, and the background program finds the stand-in") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"]
            await s.app.store.appSettings.save(settings)
        }
        return InboxRun(s: s, window: window, project: project, repo: repo, morningID: UUID(), chatsID: UUID())
    }

    var repoPath: String { PathKey.plain(repo) }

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
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let items = InboxSample.items(morning: morningID, chats: chatsID, project: repoPath, now: Date())
            for item in items { try folder.write(item) }
            await inbox.reload()
        }
    }

    /// The text of the report of problems as an agent may write one, in lines and with an indent: 2 breaks, no code.
    static let linedBody = """
        За ночь пять новых проблем.
        Две бьют по клиентам прямо сейчас:

            экспорт счетов не работает,
            оплаченные счета висят в `pending`.
        """
    /// The analysis of ``InboxSample/urgentProblem`` in lines and with a fence: 1 break, 1 block of code.
    static let linedAnalysis = """
        **Где:** `InvoiceExporter.php:88` читает `$invoice->customer->name` без проверки на null.
        41 ошибка с 02:10, на 6 аккаунтах.

        ```
        curl -s localhost:8000/invoices/export
        ```
        """

    func addProblemReports() async throws {
        try await s.prepare("The background program left two reports of problems, their text in lines") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let now = Date()
            var report = InboxSample.problemsReport(morning: morningID, project: repoPath, now: now)
            report.body = Self.linedBody
            if case .report(var plan, let started) = report.kind,
                let urgent = plan.firstIndex(where: { $0.title == InboxSample.urgentProblem })
            {
                plan[urgent].detail = Self.linedAnalysis
                report.kind = .report(plan: plan, startedTasks: started)
            }
            try folder.write(report)
            try folder.write(InboxSample.problemNoProject(chats: chatsID, now: now))
            await inbox.reload()
        }
    }

    func addAgentsReport() async throws -> InboxItem {
        try await s.prepare("The background program left a report for the agents") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let item = InboxSample.agentsReport(morning: morningID, project: repoPath, now: Date())
            try folder.write(item)
            await inbox.reload()
            return item
        }
    }

    /// Throws unless the open menu is the one of `Start agent` for an item of billing: where, each with what it
    /// means, and nothing else.
    func requirePlaceMenu() throws {
        let rows = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
        try ScenarioCheckFailure.requireEqual(rows, ["New workspace", "Main checkout"], "the rows of the menu")
        // Each row has its place only on the next pass of layout, and only then takes a press.
        for row in rows { _ = try s.ui.menuItem(row, in: window) }
        let workspace = texts(of: try s.ui.menuItem("New workspace", in: window))
        try s.check(
            workspace.contains("Own copy and branch — merge when it's done"),
            "what New workspace means",
            got: "\(workspace)"
        )
        let main = texts(of: try s.ui.menuItem("Main checkout", in: window))
        try s.check(
            main.contains("Works right in billing, on your current branch") && main.contains("main"),
            "what Main checkout means, and its branch",
            got: "\(main)"
        )
    }

    /// Throws unless the plates under the title read `texts`, in their order, in or out of sight.
    func requirePlaques(_ texts: [String]) throws {
        let words = ["urgent", "high", "normal", "task", "tasks"]
        let document = try s.found(try cardScroll().documentView, "the document of the card")
        let plaques = UIProbe.subtree(document).compactMap { $0 as? NSTextField }
            .filter { label in
                let parts = label.stringValue.split(separator: " ")
                return parts.count >= 2 && parts.count <= 3 && words.contains(String(parts.last ?? ""))
                    && Int(parts[parts.count - 2]) != nil
            }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            .map(\.stringValue)
        try ScenarioCheckFailure.requireEqual(plaques, texts, "the plates under the title")
    }

    static let backToCard = "Back to the card (Esc). The session keeps running"

    /// The icon button named `name`, as its tooltip and VoiceOver name it: it has no words.
    func iconButton(_ name: String) throws(ScenarioCheckFailure) -> ChromeButton {
        let found = s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first {
            $0.title.isEmpty && $0.toolTip == name && $0.accessibilityLabel() == name && UIProbe.isOnScreen($0)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "an icon button “\(name)”", actual: s.ui.summary(of: window))
        }
        return found
    }

    /// True while `row` draws its fill: the chosen row, or the one whose menu is open.
    func isLit(_ row: NSView) -> Bool {
        guard row.bounds.width > 0, let bitmap = row.bitmapImageRepForCachingDisplay(in: row.bounds) else {
            return false
        }
        row.cacheDisplay(in: row.bounds, to: bitmap)
        // Left of the dot, where only the fill draws.
        let scale = CGFloat(bitmap.pixelsWide) / row.bounds.width
        let pixel = bitmap.colorAt(x: Int(3 * scale), y: Int(row.bounds.midY * scale))
        return (pixel?.alphaComponent ?? 0) > 0.05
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

    private func listViews() throws(ScenarioCheckFailure) -> [NSView] {
        let list = s.ui.views(in: window).first { String(describing: type(of: $0)) == "InboxRowsView" }
        return try s.found(list, "the list", got: s.ui.summary(of: window)).subviews
            .filter { view in
                !view.isHidden && !view.bounds.isEmpty
                    && (view is ListHeadingView || view.accessibilityRole() == .button)
            }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    func listed() throws(ScenarioCheckFailure) -> [String] {
        try listViews().map { $0.accessibilityLabel() ?? "" }
    }

    func requireGroups(question: String, _ titles: [String]) throws(ScenarioCheckFailure) {
        var expected = ["NEEDS AN ANSWER", question]
        var last = ""
        for title in titles {
            let item = try s.found(inbox.items.first { $0.title == title }, "the item “\(title)”")
            let day = SessionDates.heading(of: item.createdAt, now: Date(), calendar: .current)
            if day != last { expected.append(day) }
            last = day
            expected.append(title)
        }
        try ScenarioCheckFailure.requireEqual(try listed(), expected, "the list")
    }

    /// The row titled `title`, of the automation named `automation` when rows share a title, as failed runs do.
    func row(_ title: String, of automation: String? = nil) throws(ScenarioCheckFailure) -> NSView {
        let found = try listViews().first { view in
            guard !(view is ListHeadingView), view.accessibilityLabel() == title else { return false }
            guard let automation else { return true }
            return (view.accessibilityValue() as? String)?.contains(" · \(automation) · ") == true
        }
        guard let found else {
            throw ScenarioCheckFailure(
                expected: "the row “\(title)”" + (automation.map { " of \($0)" } ?? ""),
                actual: s.ui.summary(of: window)
            )
        }
        return found
    }

    /// Selects the row and waits for its card.
    ///
    /// - Parameters:
    ///   - title: The row's title.
    ///   - automation: The automation of the row, when rows share a title.
    ///   - card: The title of its card, when not the row's: a failure's explanation names it.
    /// - Returns: The row's item.
    /// - Throws: ``ScenarioCheckFailure`` when there is no such item, ``ScenarioStepFailed`` when its card
    ///   does not show.
    @discardableResult
    func selectRow(_ title: String, of automation: String? = nil, card: String? = nil) async throws -> InboxItem {
        let item = try s.found(
            inbox.items.first { $0.title == title && (automation == nil || $0.automationName == automation) },
            "the item “\(title)”"
        )
        try await s.step("Select “\(title)”" + (automation.map { " of \($0)" } ?? "")) {
            try s.user.press(try row(title, of: automation))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, item.id, "the selection")
            // The row and the card's title: the next step must not press a button of the card before it.
            let shown =
                card.map { s.ui.labels($0, in: window).count == 1 } ?? (s.ui.labels(title, in: window).count == 2)
            try s.check(
                panes.showsTerminal(ofItem: item.id) || shown,
                "its card on show",
                got: "\(s.ui.labels(card ?? title, in: window).count) titles"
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
#endif
