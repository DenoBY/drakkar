#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import WebKit

/// The pictures of the docs pages, after the site's: stills of the window, some cut to a dialog or a corner.
///
/// The history under the bell comes first, while the notices of the agents are its newest rows; then Sessions, Find in
/// files, Commit and Merge of health-endpoint, a report in the Inbox and pages of Settings; then Workspace settings, the
/// agents' copies, find in a terminal and the status bar, and Settings › Notifications and Proxy last
/// (``showWorkspaceSettings(_:s:)`` on). Welcome's pictures come from the first launch (``welcomeShots(s:)``).
extension SiteShotsScenario {
    static let docShots: [Shot] = [
        Shot.still("notifications-history") { site, s in
            try await openHistory(site, s: s)
        }
        .cropped { site, s in try historyCorner(site, s: s) }
        .keepingNotices(),
        Shot.still("sessions-list") { site, s in
            try await closeHistory(site, s: s)
            try await showSessionsList(site, s: s)
        },
        Shot.still("files-find-in-files") { site, s in
            try await findInFiles(site, s: s)
        },
        Shot.still("git-commit") { site, s in
            try await closeFindInFiles(site, s: s)
            try await openCommit(site, s: s)
        }
        .cropped { site, s in try dialogFrame("Commit to", site, s: s) },
        Shot.still("review-merge-dialog") { site, s in
            try await commitHealth(site, s: s)
            try await openMerge(site, s: s)
        }
        .cropped { site, s in try dialogFrame("Merge into", site, s: s) },
        Shot.still("inbox-report") { site, s in
            try await cancelMerge(site, s: s)
            try await showReport(site, s: s)
        }
        .uncoveredForPicture(),
        Shot.still("settings-general") { site, s in
            try await openSettings(at: "General", site, s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("settings-keymap") { site, s in
            try await openSettings(at: "Keymap", site, s: s)
            try await recordTakenShortcut(s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("settings-automations") { site, s in
            try await stopRecording(s: s)
            try await makeAutomations(s: s)
            try await openSettings(at: "Automations", site, s: s)
            try await showMorningTriage(s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("settings-flows") { site, s in
            try await writeDefaultFlow(s: s)
            try await openSettings(at: "Flows", site, s: s)
            try await showFinishCheck(s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("servers-machines") { site, s in
            // The history's steps finish the server's setup; a run without them finishes it here.
            if !takes("notifications-history") { try await finishServerSetup(s: s) }
            try await openSettings(at: "Machines", site, s: s)
            try await showServer(s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("workspace-settings") { site, s in
            try await showWorkspaceSettings(site, s: s)
        }
        .cropped { site, s in workspaceSettingsCard(site, s: s) },
        Shot.still("agent-worktrees") { site, s in
            try await showAgentWorktrees(site, s: s)
        }
        .cropped { site, s in sidebarFrame(site, s: s) },
        Shot.still("terminal-find") { site, s in
            try await showTerminalFind(site, s: s)
        },
        Shot.still("terminal-status-bar") { site, s in
            try await showStatusBar(site, s: s)
        }
        .cropped { site, s in statusBarFrame(site, s: s) },
        Shot.still("settings-notifications") { site, s in
            try await showNotificationsPage(site, s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        Shot.still("settings-proxy") { site, s in
            try await showProxyPage(site, s: s)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
    ]

    /// The picture of `shot`: the whole window, or for a cut one the whole window as `<id>-full` and the cut beside it.
    static func picture(_ shot: Shot, of window: NSWindow, _ site: Site, s: ScenarioContext) async throws {
        guard let crop = shot.crop else {
            await s.shot(shot.id, of: window)
            return
        }
        let part = try crop(site, s)
        let full = "\(shot.id)-full"
        await s.shot(full, of: window)
        let files = (try? FileManager.default.contentsOfDirectory(at: s.root.shots, includingPropertiesForKeys: nil))
        // The number before the name grows with each picture: the last of the name is this one.
        let taken = (files ?? []).filter { $0.lastPathComponent.hasSuffix("-\(full).png") }
            .max { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let taken else { return }
        let name = taken.lastPathComponent.replacing("-\(full).png", with: "-\(shot.id).png")
        let cut = taken.deletingLastPathComponent().appending(path: name)
        if let problem = SiteShotCrop.cut(taken, to: part, of: window.frame.size, into: cut) {
            s.note("\(shot.id): no cut picture, \(problem)")
        }
    }

    /// The middle of `view`, in its window.
    static func middle(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The dialog titled `title` over the project window, to its edges: the window behind it would cut its text.
    static func dialogFrame(_ title: String, _ site: Site, s: ScenarioContext) throws -> NSRect {
        let dialog = try s.ui.requireDialog(title, in: site.window)
        return dialog.convert(dialog.bounds, to: nil)
    }

    /// The project's folder as an automation and a report name it: no `/` at its end.
    static var projectPath: String {
        let path = projectFolder.path(percentEncoded: false)
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The window around the history in its cut picture, in points.
    static let cropMargin: CGFloat = 20

    // MARK: - The history under the bell

    /// The teardown of bookmarks' workspaces: it stops the dev server a workspace started, by its pid file.
    ///
    /// A workspace that never started a server has no such file, and the teardown fails.
    static let teardown = "pid=$(cat .devserver.pid) && kill \"$pid\""
    /// The workspace deleted for the history: its teardown fails, a problem pinned on top.
    static let deletedWorkspace = "delete-endpoint"
    /// Undo of a Delete before the run's change: the teardown runs once it is over.
    @MainActor private static var undoWindow: Duration?

    /// Notices go to the history again, the agents' notices go unanswered, delete-endpoint's teardown fails, and the
    /// bell opens the history.
    static func openHistory(_ site: Site, s: ScenarioContext) async throws {
        try await finishServerSetup(s: s)
        // The server's row in the bell and its panel go by what its host told when it started.
        try await openSettings(at: "Machines", site, s: s)
        try await showServer(s: s)
        try await closeSettings(s: s)
        let center = s.app.store.noticeCenter
        let place = try s.found(NoticeStack.of(site.window)?.place, "the notice stack of the window")
        try await s.prepare("Settings › Notifications: no notices in the window; the pointer leaves the stack") {
            var settings = s.app.store.settings
            for category in NoticeCategory.allCases { settings.notifications[category].inWindow = false }
            await s.app.store.saveSettings(settings)
            center.release(place)
        }
        try await s.step("Leave the notices of the agents unanswered until they go", within: .seconds(60)) {
        } expect: {
            let left = center.stack(in: place).filter { if case .agent = $0.content { true } else { false } }
            try s.check(left.isEmpty, "no notice of an agent in the window", got: "\(left.count)")
        }
        try await deleteWithFailingTeardown(site, s: s)
        for ask in historyAsks {
            try await self.ask(ask.workspace, ask.words, until: ask.until, site, s: s)
        }
        try await waitForQuiet(site.window, s: s)
        try await s.step("Click the bell") {
            try s.user.press(try NotificationsScenario.bell(in: site.window, s: s))
        } expect: {
            let rows = NotificationsScenario.historyRows(in: site.window, s: s)
            let first = try s.found(rows.first, "the rows of the history")
            try s.check(
                first.face.title.hasSuffix("teardown failed"),
                "the teardown's failure pinned on top",
                got: rows.map(\.face.title).joined(separator: " | ")
            )
            try s.check(rows.count >= 4, "the agents' rows under it", got: "\(rows.count) rows")
        }
    }

    /// What the user asks the agent of a workspace, and what it ends in.
    struct HistoryAsk {
        let workspace: String
        let words: String
        let until: AgentStatus
    }

    /// What the user asks agents after the Delete: the newest rows of the history.
    static let historyAsks = [
        HistoryAsk(
            workspace: "port-option",
            words: "Which variable sets the port now? One line, do not run anything.",
            until: .done
        ),
        HistoryAsk(
            workspace: "port-option",
            words: "And what is its default? One line, do not run anything.",
            until: .done
        ),
        HistoryAsk(
            workspace: "pagination",
            words: "Use the AskUserQuestion tool to ask me whether ?limit=0 should be allowed. Change nothing until I "
                + "answer.",
            until: .needsYou
        ),
    ]

    /// Types `ask` to the claude of the workspace `name` and waits for it to work and then to end in `wanted`.
    private static func ask(
        _ name: String,
        _ ask: String,
        until wanted: AgentStatus,
        _ site: Site,
        s: ScenarioContext
    ) async throws {
        let workspace = try s.found(handedOutWorkspace(name, site), "the workspace \(name)")
        let tab = try s.found(site.project.tab(for: workspace), "the tab of \(name)")
        let pane = try s.found(tab.agentPane, "the claude of \(name)")
        try await s.step("Ask \(name)’s claude: “\(ask)”", within: .seconds(60)) {
            try s.ui.terminal(of: pane).sendText(ask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "\(name) at work", got: "\(tab.status)")
        }
        try await s.step("Wait for \(name)’s answer", within: .seconds(180)) {
        } expect: {
            try s.check(tab.status == wanted, "\(name) \(wanted)", got: "\(tab.status)")
        }
    }

    /// Gives bookmarks ``teardown`` and deletes ``deletedWorkspace`` from its row's menu, as the user does; its
    /// teardown fails once Undo is over.
    private static func deleteWithFailingTeardown(_ site: Site, s: ScenarioContext) async throws {
        let project = site.project
        let workspace = try s.found(handedOutWorkspace(deletedWorkspace, site), "the workspace \(deletedWorkspace)")
        try await s.prepare("Workspace settings of bookmarks: a teardown that stops the dev server; Undo lasts 5 s") {
            let shown = project.workspaceSettings()
            try s.check(
                project.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: shown.copy, shown: shown),
                "the teardown saved",
                got: "refused"
            )
            project.markWorkspaceSetupAnswered()
            undoWindow = s.app.store.trashUndoWindow
            s.app.store.trashUndoWindow = .seconds(5)
            project.showPlace(project)
            project.show(.workspaces)
        }
        try await s.step("Right-click \(deletedWorkspace) in the sidebar") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: site.window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: site.window)
        }
        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: site.window))
        } expect: {
            _ = try s.ui.requireDialog("Delete workspace", in: site.window)
        }
        // Its claude's changes were never committed: Delete loses them only once the user agrees.
        let agree = "Delete this work too"
        if let tick = try? s.ui.checkbox(
            agree,
            in: site.window,
            inside: s.ui.requireDialog("Delete workspace", in: site.window)
        ),
            !tick.isOn
        {
            try await s.step("Tick \(agree)") {
                try s.user.press(tick)
            } expect: {
                try s.check(tick.isOn, "the box ticked", got: "clear")
            }
        }
        try await s.step("Confirm the deletion", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: site.window)
            try s.user.press(try TeardownAtPurgeScenario.confirmButton(in: dialog, window: site.window, s: s))
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the folder of \(deletedWorkspace) gone", got: "still there")
        }
        try await s.step("Wait for Undo to end: the teardown runs and fails", within: .seconds(60)) {
        } expect: {
            let problems = s.app.store.noticeCenter.problems
            let failed = problems.contains { if case .teardownFailed = $0 { true } else { false } }
            try s.check(failed, "the teardown's failure among the problems", got: "\(problems.count) problems")
        }
        try await s.prepare("Undo lasts as long as it did") {
            if let undoWindow { s.app.store.trashUndoWindow = undoWindow }
        }
    }

    /// The window's top right corner with the bell and the open history under it.
    static func historyCorner(_ site: Site, s: ScenarioContext) throws -> NSRect {
        let rows = NotificationsScenario.historyRows(in: site.window, s: s)
        let popover = try s.found(rows.first?.enclosingScrollView?.superview, "the history's popover")
        let frame = popover.convert(popover.bounds, to: nil)
        let size = site.window.frame.size
        let left = frame.minX - cropMargin
        let bottom = max(0, frame.minY - cropMargin)
        return NSRect(x: left, y: bottom, width: size.width - left, height: size.height - bottom)
    }

    /// Erases the folder whose teardown failed from its pinned row, as the user does, and closes the history with Esc:
    /// the bell is quiet in the next pictures.
    static func closeHistory(_ site: Site, s: ScenarioContext) async throws {
        try await s.step("Click Erase anyway on the pinned row", within: .seconds(30)) {
            let rows = NotificationsScenario.historyRows(in: site.window, s: s)
            let row = try s.found(rows.first { $0.face.title.hasSuffix("teardown failed") }, "the pinned row")
            try s.user.press(try s.ui.button("Erase anyway", in: site.window, inside: row))
        } expect: {
            try s.check(s.app.store.noticeCenter.problems.isEmpty, "no problem left", got: "still one")
        }
        if !NotificationsScenario.historyRows(in: site.window, s: s).isEmpty {
            try await s.step("Press Esc: the history closes") {
                s.user.pressInFocus("\u{1b}", [], in: site.window)
            } expect: {
                let rows = NotificationsScenario.historyRows(in: site.window, s: s)
                try s.check(rows.isEmpty, "the history closed", got: "\(rows.count) rows")
            }
        }
        try await waitForQuiet(site.window, s: s)
    }

    // MARK: - Sessions

    /// The sessions of bookmarks from yesterday, ended: the agents' own are all from today.
    static let yesterday: [SessionsScenario.Session] = [
        SessionsScenario.Session(
            id: "3b6e1f20-7c4d-4a8e-9f31-5d2c8b7a6e10",
            prompt: "Add tags to bookmarks, with a ?tag= filter on GET /bookmarks",
            reply: "Bookmarks take a list of tags now, and GET /bookmarks?tag=python lists only those tagged python.",
            minutesAgo: 0
        ),
        SessionsScenario.Session(
            id: "8d2f4a61-0b9e-4c35-a7d8-2e6f1c9b3a74",
            prompt: "Why does POST /bookmarks answer 400 when the body is empty?",
            reply: "An empty body reads as {}, so data[\"url\"] raises KeyError, and do_POST answers it with 400.",
            minutesAgo: 0
        ),
        SessionsScenario.Session(
            id: "c41a9e72-5f38-4d06-b2e1-7a8c3d5f9b26",
            prompt: "Write the README section on running the tests",
            reply: "README.md has a Tests section now: python3 -m unittest, and how to run one file.",
            minutesAgo: 0
        ),
    ]

    /// The session starred in the picture, and the one selected, whose row shows its buttons.
    static let starred = yesterday[0].prompt
    static let selectedSession = yesterday[1].prompt

    /// The sessions of ``yesterday``, at their times of yesterday afternoon.
    private static func yesterdaySessions() -> [SessionsScenario.Session] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let day = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let times = [(17, 40), (15, 5), (11, 20)]
        return zip(yesterday, times).map { session, time in
            let start = calendar.date(bySettingHour: time.0, minute: time.1, second: 0, of: day) ?? day
            return SessionsScenario.Session(
                id: session.id,
                prompt: session.prompt,
                reply: session.reply,
                minutesAgo: Int(Date.now.timeIntervalSince(start) / 60)
            )
        }
    }

    /// Sessions mode of bookmarks: today's sessions of the agents and yesterday's, one starred, one selected.
    static func showSessionsList(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.prepare("bookmarks has three sessions from yesterday in the scenario's ~/.claude") {
            try SessionsScenario.write(yesterdaySessions(), of: projectFolder, home: s.root.home)
        }
        try await s.step("Press ⌘2 (Sessions)", within: .seconds(30)) {
            try s.user.press("2", .command, in: window)
        } expect: {
            try s.check(site.project.mode == .sessions, "the Sessions mode", got: "\(site.project.mode)")
            // The film of the sessions left a transcript open; the list reads yesterday's sessions too.
            if s.ui.transcript(in: window) == nil {
                _ = try s.ui.drawnRow(starred, inListLabeled: "Sessions", in: window)
            }
        }
        if s.ui.transcript(in: window) != nil {
            try await s.step("Click ‹ Sessions", within: .seconds(30)) {
                try s.user.press(try s.ui.sessionButton("Back to sessions (Esc)", in: window))
            } expect: {
                try s.check(s.ui.transcript(in: window) == nil, "the list", got: "the transcript")
                _ = try s.ui.drawnRow(starred, inListLabeled: "Sessions", in: window)
            }
        }
        for title in [starred, selectedSession] {
            try await s.step("Click “\(title)”", within: .seconds(30)) {
                try s.user.press(try s.ui.drawnRow(title, inListLabeled: "Sessions", in: window))
            } expect: {
                let row = try s.ui.drawnRow(title, inListLabeled: "Sessions", in: window)
                try s.check(row.object.isAccessibilitySelected?() == true, "the row selected", got: "not selected")
                _ = try s.ui.sessionButton("Continue", in: window)
            }
            guard title == starred else { continue }
            try await s.step("Choose View › Add to Favourites") {
                try s.user.choose("View", "Add to Favourites", in: window)
            } expect: {
                try s.check(
                    favouriteItemTitle(in: window) == "Remove from Favourites",
                    "the session starred",
                    got: favouriteItemTitle(in: window) ?? "no item"
                )
            }
        }
        try await s.step("Look at the list") {
        } expect: {
            let count = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
                .first { $0.hasSuffix(" live") && $0.contains(" sessions · ") }
            try s.check(count != nil, "the count under the list", got: "none")
            for button in ["View", "Continue", "Fork", "Rename"] { _ = try s.ui.sessionButton(button, in: window) }
        }
    }

    /// The title View › Add to Favourites has for the session selected: Remove from Favourites once it is starred.
    private static func favouriteItemTitle(in window: NSWindow) -> String? {
        let action = #selector(SessionMenuCommands.toggleFavouriteSession(_:))
        var responder = window.firstResponder
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        guard let validation = responder as? NSMenuItemValidation else { return nil }
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        _ = validation.validateMenuItem(item)
        return item.title
    }

    // MARK: - Find in files

    /// What the user looks for in Find in files.
    static let findQuery = "store"

    /// ⇧⌘F over health-endpoint with Files beside it: “store” in its files, a match in app.py in the preview.
    static func findInFiles(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await showTab(of: .health, site, s: s)
        try await setFilesPanel(shown: true, site, s: s)
        try await s.step("Press ⇧⌘F (Find in Files…)") {
            try s.user.press("F", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
        }
        try await s.step("Type “\(findQuery)”", within: .seconds(30)) {
            s.user.type(findQuery, in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let files = Set(matches(in: panel, window, s: s).map { $0.prefix { $0 != ":" } })
            try s.check(files.count >= 3, "matches in several files", got: "\(files.sorted())")
            try s.check(countLine(in: panel) != nil, "“N matches in M files”", got: "none")
        }
        try await s.step("Click the first match in bookmarks/app.py") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let name = try s.found(
                matches(in: panel, window, s: s).first { $0.hasPrefix("bookmarks/app.py:") },
                "a match in bookmarks/app.py"
            )
            try s.user.press(try s.ui.drawnRow(name, inListLabeled: "Matches", in: window, inside: panel))
        } expect: {
            let lines = try FindInFilesScenario.previewLines(in: window, s: s)
            try s.check(lines.hitLine > 1, "the preview on the match's line", got: "line \(lines.hitLine)")
        }
        try await dismissLanguageServers(in: window, s: s)
    }

    /// The names of the rows of Find in files: `path:line · text`.
    private static func matches(in panel: NSView, _ window: NSWindow, s: ScenarioContext) -> [String] {
        (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
    }

    /// The count under the matches: `12 matches in 4 files`.
    private static func countLine(in panel: NSView) -> String? {
        UIProbe.subtree(panel).compactMap { ($0 as? NSTextField)?.stringValue }
            .first { $0.contains(" matches in ") && $0.contains(" files") }
    }

    /// Closes Find in files with Esc.
    static func closeFindInFiles(_ site: Site, s: ScenarioContext) async throws {
        guard let panel = s.ui.findInFiles(in: site.window) else { return }
        try await s.step("Click the query and press Esc: Find in files closes") {
            let field = UIProbe.subtree(panel).compactMap { $0 as? NSTextField }.first { $0.isEditable }
            try s.user.focus(try s.found(field, "the query field"))
            s.user.pressInFocus("\u{1b}", [], in: site.window)
        } expect: {
            try s.check(s.ui.findInFiles(in: site.window) == nil, "Find in files closed", got: "open")
        }
    }

    // MARK: - Commit

    /// The requests the user keeps beside the code of health-endpoint for trying the API, never committed.
    static let requestsFile = "requests.http"
    static let requests = """
        ### Health
        GET http://localhost:8000/health

        ### Add a bookmark
        POST http://localhost:8000/bookmarks
        Content-Type: application/json

        {"url": "https://example.com", "title": "Example"}

        """
    /// The message typed in Commit.
    static let commitMessage = "Add GET /health for the load balancer"
    /// The second commit of health-endpoint, before its merge.
    static let readmeMessage = "Document GET /health in the README"
    static let readmeLines = """

        ## Health

        `GET /health` answers the status, the uptime in seconds and the number of bookmarks:

        ```sh
        curl localhost:8000/health
        ```

        """

    /// The folder of the workspace of `agent`.
    private static func folder(of agent: Agent, _ site: Site, s: ScenarioContext) throws -> URL {
        try s.found(site.workspaces[agent], "the workspace of \(agent.name)").path
    }

    /// ⌘K in health-endpoint: its claude's files ticked, requests.http unversioned and not, the message typed.
    static func openCommit(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let folder = try folder(of: .health, site, s: s)
        try await s.prepare("bookmarks has origin, a repository of the team's that main went to") {
            let remote = s.root.url.appending(path: "origin/bookmarks.git", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            _ = try await s.disk.git(["init", "-q", "--bare", "-b", "main"], in: remote)
            _ = try await s.disk.git(
                ["remote", "add", "origin", remote.path(percentEncoded: false)],
                in: projectFolder
            )
            _ = try await s.disk.git(["push", "-q", "-u", "origin", "main"], in: projectFolder)
        }
        try await s.prepare("health-endpoint's claude staged its files; the user keeps \(requestsFile) there") {
            _ = try await s.disk.git(["add", "-A"], in: folder)
            try Data(requests.utf8).write(to: folder.appending(path: requestsFile))
        }
        try await showTab(of: .health, site, s: s)
        try await s.step("Press ⌘K (Commit…)", within: .seconds(30)) {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try commitButton(in: dialog, window, s: s)
            _ = try s.ui.button("Commit and push…", in: window, inside: dialog)
        }
        let shown = { (dialog: DialogView) in (try? CommitScenario.fileRow(requestsFile, in: dialog, s: s)) != nil }
        if !shown(try s.ui.requireDialog("Commit to", in: window)) {
            try await openUnversioned(in: window, s: s)
        }
        try await s.step("Look at \(requestsFile): not ticked") {
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(
                try CommitScenario.tick(of: requestsFile, in: dialog, s: s),
                0,
                "the box of \(requestsFile)"
            )
        }
        try await s.step("Click the message and type “\(commitMessage)”") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let message = UIProbe.subtree(dialog).compactMap { $0 as? NSTextView }.first { $0.isEditable }
            try s.user.focus(try s.found(message, "the message's box"))
            s.user.type(commitMessage, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try commitButton(in: dialog, window, s: s)
            try s.check(commit.isEnabled, "Commit enabled", got: "disabled")
        }
    }

    /// Opens the UNVERSIONED group of the Commit window with its chevron, as the user does.
    private static func openUnversioned(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the chevron of UNVERSIONED") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let row = try s.found(
                UIProbe.subtree(dialog).first {
                    $0.accessibilityRole() == .checkBox && $0.accessibilityLabel()?.uppercased() == "UNVERSIONED"
                },
                "the UNVERSIONED row"
            )
            let chevron = try s.found(UIProbe.subtree(row).first { $0 is IconView }, "its chevron")
            try s.user.click(at: middle(of: chevron), in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try CommitScenario.fileRow(requestsFile, in: dialog, s: s)
        }
    }

    /// `Commit 2 files` of the open Commit window.
    private static func commitButton(in dialog: DialogView, _ window: NSWindow, s: ScenarioContext) throws
        -> ChromeButton
    {
        let buttons = UIProbe.subtree(dialog).compactMap { $0 as? ChromeButton }
        return try s.found(
            buttons.first {
                $0.title.hasPrefix("Commit ") && ($0.title.hasSuffix(" files") || $0.title.hasSuffix(" file"))
            },
            "Commit N files",
            got: buttons.map(\.title).joined(separator: " | ")
        )
    }

    /// Commits the files of the picture, then the README's lines on /health, as the user does in Commit; the user
    /// deletes requests.http.
    static func commitHealth(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let folder = try folder(of: .health, site, s: s)
        let head = try await s.disk.hash(in: folder)
        try await s.step("Click Commit", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try commitButton(in: dialog, window, s: s))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            let now = try await s.disk.hash(in: folder)
            try s.check(now != head, "a new commit", got: "HEAD as it was")
        }
        try await s.prepare("health-endpoint's claude documents GET /health in README.md") {
            let readme = folder.appending(path: "README.md")
            let text = try String(contentsOf: readme, encoding: .utf8)
            try (text + readmeLines).write(to: readme, atomically: true, encoding: .utf8)
        }
        try await s.step("Press ⌘K (Commit…) and type “\(readmeMessage)”", within: .seconds(30)) {
            try s.user.press("k", .command, in: window)
            try await Task.sleep(for: .milliseconds(500))
            s.user.type(readmeMessage, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let commit = try s.ui.button("Commit 1 file", in: window, inside: dialog)
            try s.check(commit.isEnabled, "Commit enabled", got: "disabled")
        }
        let first = try await s.disk.hash(in: folder)
        try await s.step("Click Commit 1 file", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Commit 1 file", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
            let now = try await s.disk.hash(in: folder)
            try s.check(now != first, "the second commit", got: "HEAD as it was")
        }
        try await s.prepare("The user deletes \(requestsFile)") {
            try FileManager.default.removeItem(at: folder.appending(path: requestsFile))
        }
    }

    // MARK: - Merge

    /// Review of health-endpoint with its note cleared, and Merge into main… with Squash and Delete workspace ticked.
    static func openMerge(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(site.project.mode == .review, "the Review mode", got: "\(site.project.mode)")
        }
        try await closeCommit(site, s: s)
        try await s.step("Look at Merge into main…", within: .seconds(30)) {
        } expect: {
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        try await dismissLanguageServers(in: window, s: s)
        try await clearNotes(site, s: s)
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button("Squash", in: window, inside: dialog)
        }
        try await s.step("Click Squash") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Squash", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button("Squash and merge", in: window, inside: dialog)
        }
        try await s.step("Tick Delete workspace after merge") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            let box = try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog)
            try s.check(box.isOn, "the box ticked", got: "clear")
        }
    }

    /// Closes the commit the Git log's film opened in Review with the × of its chip: Review shows the copy's changes.
    private static func closeCommit(_ site: Site, s: ScenarioContext) async throws {
        let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
        guard review.shownCommit != nil else { return }
        try await s.step("Press × on the commit chip") {
            let close = s.ui.views(in: site.window).first {
                $0.accessibilityLabel() == "Close commit" && UIProbe.isOnScreen($0)
            }
            try s.user.press(try s.found(close, "the × of the commit chip"))
        } expect: {
            try s.check(review.shownCommit == nil, "Review on the copy's changes", got: "a commit")
        }
    }

    /// Clears the note of the review's film, as the user does with Clear notes or ⋯ › Clear notes.
    private static func clearNotes(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
        guard !review.notes.isEmpty else { return }
        if let clear = try? s.ui.button("Clear notes", in: window), UIProbe.isOnScreen(clear) {
            try await s.step("Click Clear notes") {
                try s.user.press(clear)
            } expect: {
                try s.check(review.notes.isEmpty, "no notes", got: "\(review.notes.count)")
            }
            return
        }
        try await s.step("Click ⋯ of the notes") {
            let more = s.ui.views(in: window).first { $0.accessibilityLabel() == "More note actions" }
            try s.user.press(try s.found(more, "the ⋯ of the notes"))
        } expect: {
            _ = try s.ui.menuItem("Clear notes", in: window)
        }
        try await s.step("Click Clear notes") {
            try s.user.press(try s.ui.menuItem("Clear notes", in: window))
        } expect: {
            try s.check(review.notes.isEmpty, "no notes", got: "\(review.notes.count)")
        }
    }

    /// Cancel in the Merge dialog.
    static func cancelMerge(_ site: Site, s: ScenarioContext) async throws {
        guard let dialog = s.ui.dialog("Merge into", in: site.window) else { return }
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.button("Cancel", in: site.window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: site.window) == nil, "Merge closed", got: "open")
        }
    }

    // MARK: - The Inbox

    /// The title of the report in the picture.
    static let reportTitle = "Nightly code review: 3 problems, 3 tasks"
    /// The problem whose Details are open in the picture.
    static let detailedProblem = "Bookmark ids carry on between stores"
    /// The task an agent takes before the picture.
    static let takenTask = "Time the slow test in tests/test_large.py"

    /// The report of a night's run of Nightly code review: three problems and three plain tasks.
    static func report(of automation: Automation) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: automation.id,
            automationName: automation.name,
            projectPath: projectPath,
            sessionID: UUID().uuidString.lowercased(),
            createdAt: Date.now.addingTimeInterval(-1),
            title: reportTitle,
            kind: .report(
                plan: [
                    InboxPlanPoint(
                        title: "POST /bookmarks drops the connection on a body that is not JSON",
                        detail: "**Where:** `do_POST` in `bookmarks/app.py` parses the body before its `try`.\n\n"
                            + "```sh\ncurl -s localhost:8000/bookmarks -d '{oops'\ncurl: (52) Empty reply from server\n"
                            + "```",
                        severity: .urgent,
                        tag: "api",
                        summary: "`json.loads` raises outside the `try`: the client gets **no answer at all**.",
                        solution: "Parse inside the `try` and answer `400` with the parser's message."
                    ),
                    InboxPlanPoint(
                        title: "One slow client holds up every request",
                        detail: "**Where:** `main()` in `bookmarks/app.py` serves with `HTTPServer`, one request "
                            + "at a time.",
                        severity: .high,
                        tag: "api",
                        summary: "`HTTPServer` answers one request at a time; a client that sends slowly blocks "
                            + "the rest."
                    ),
                    InboxPlanPoint(
                        title: detailedProblem,
                        detail: "**Where:** the top of `bookmarks/store.py`, shared by every `Store`:\n\n"
                            + "```python\n_ids = count(1)\n```",
                        severity: .normal,
                        tag: "store",
                        summary: "The ids come from one counter of the module, so a second `Store` starts where "
                            + "the first stopped."
                    ),
                    InboxPlanPoint(
                        title: takenTask
                    ),
                    InboxPlanPoint(
                        title: "Note the Python version in the README"
                    ),
                    InboxPlanPoint(
                        title: "Test GET /bookmarks on an empty store"
                    ),
                ],
                startedTasks: []
            ),
            durationSeconds: 214,
            tokens: AutomationTokens(input: 31000, output: 4200)
        )
    }

    /// ⌘8 with the report of Nightly code review selected: an agent took one of its tasks, Details of a problem open.
    static func showReport(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        let automations = s.app.store.automations
        let item = try await s.prepare("Last night's run of Nightly code review left its report") {
            let entry = try s.found(
                automations.entries.first { $0.automation?.name == SiteShotsScenario.automations[0].name },
                "Nightly code review"
            )
            let item = report(of: try s.found(entry.automation, "its settings"))
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            try folder.write(item)
            await inbox.reload()
            return item
        }
        try await s.step("Press ⌘8 (Inbox)", within: .seconds(30)) {
            if !site.project.isInboxOpen { try s.user.press("8", .command, in: window) }
        } expect: {
            try s.check(site.project.isInboxOpen, "the Inbox open", got: "closed")
            _ = try reportRow(in: window, s: s)
        }
        try await s.step("Click the report") {
            try s.user.press(try reportRow(in: window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, item.id, "the selection")
            _ = try planView(takenTask, in: window, s: s)
        }
        try await s.step("Click Start agent on “\(takenTask)”") {
            try s.user.press(try planButton("Start agent", of: takenTask, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("New workspace", in: window)
        }
        try await s.step("Choose New workspace: an agent takes the task", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem("New workspace", in: window))
        } expect: {
            let point = try s.found(
                inbox.item(item.id)?.planPoints.first { $0.title == takenTask },
                "the task in the report"
            )
            let taken = try s.found(point.taken, "the task taken")
            try ScenarioCheckFailure.requireEqual(taken.status, .working, "the agent's status")
            let texts = UIProbe.subtree(try planView(takenTask, in: window, s: s))
                .compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(texts.contains { $0.hasPrefix("Working in ") }, "“Working in …”", got: "\(texts)")
        }
        try await s.step("Click Details of “\(detailedProblem)”") {
            try s.user.press(try planButton("Details", of: detailedProblem, in: window, s: s))
        } expect: {
            let card = s.ui.views(in: window).first { $0 is InboxCardView }
            let document = try s.found(card?.enclosingScrollView?.documentView, "the report's card")
            let pages = UIProbe.subtree(document).compactMap { $0 as? MarkdownPreviewView }
            try s.check(!pages.isEmpty, "the analysis open under the card", got: "no page")
        }
        try await s.step("Look at the report while its agent works", within: .seconds(30)) {
        } expect: {
            let document = s.ui.views(in: window).first { $0 is InboxCardView }?.enclosingScrollView?.documentView
            let pages = document.map { UIProbe.subtree($0).compactMap { $0 as? MarkdownPreviewView } } ?? []
            try s.check(pages.allSatisfy(\.isLoaded), "the card's text loaded", got: "loading")
            let card = try s.found(s.ui.views(in: window).first { $0 is InboxCardView }, "the report's card")
            try s.check(card.enclosingScrollView?.documentView?.alphaValue == 1, "the card laid out", got: "fading in")
            let point = inbox.item(item.id)?.planPoints.first { $0.title == takenTask }
            try ScenarioCheckFailure.requireEqual(point?.taken?.status, .working, "the agent's status")
            // The whole report fits, with no scrolling.
            let last = "Test GET /bookmarks on an empty store"
            try UIProbe.requireWhole(try planView(last, in: window, s: s), "“\(last)”")
        }
        try await showPages(in: window, s: s)
    }

    /// Makes `view` draw whether or not macOS counts its window as covered, with WebKit's own switch for it.
    private static func ignoreOcclusion(of view: WKWebView) {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard view.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(view.method(for: selector), to: Setter.self)(view, selector, false)
    }

    /// The pages of Markdown in the report's card.
    private static func cardPages(in window: NSWindow, s: ScenarioContext) -> [MarkdownPreviewView] {
        let document = s.ui.views(in: window).first { $0 is InboxCardView }?.enclosingScrollView?.documentView
        return document.map { UIProbe.subtree($0).compactMap { $0 as? MarkdownPreviewView } } ?? []
    }

    /// What a page tells of itself: `visible` once WebKit draws it.
    private static func visibility(of page: MarkdownPreviewView) async -> String {
        await page.evaluate("return document.visibilityState", [:]) as? String ?? "unknown"
    }

    /// Tells WebKit the card's pages are on screen.
    ///
    /// WebKit draws nothing for a window macOS counts as covered, as the run's window is while the screen is locked or
    /// asleep, though the picture takes it whole: a page made then shows as a black band.
    static func showPages(in window: NSWindow, s: ScenarioContext) async throws {
        var hidden: [MarkdownPreviewView] = []
        for page in cardPages(in: window, s: s) where await visibility(of: page) != "visible" { hidden.append(page) }
        guard !hidden.isEmpty else { return }
        try await s.step("Tell WebKit the \(hidden.count) hidden pages of the card are on screen", within: .seconds(10))
        {
            for view in hidden.flatMap({ UIProbe.subtree($0) }).compactMap({ $0 as? WKWebView }) {
                ignoreOcclusion(of: view)
                view.isHidden = true
                view.isHidden = false
            }
        } expect: {
            for page in hidden {
                let state = await visibility(of: page)
                try s.check(state == "visible", "the page visible to WebKit", got: state)
            }
        }
        try await pause(1)
    }

    /// The row of ``reportTitle`` in the Inbox's list.
    private static func reportRow(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.views(in: window).first {
            $0.isAccessibilityElement() && $0.accessibilityRole() == .button && $0.accessibilityLabel() == reportTitle
                && UIProbe.isOnScreen($0)
        }
        return try s.found(row, "the row “\(reportTitle)”")
    }

    /// The card or the row of the point titled `title` in the open report, in or out of sight.
    private static func planView(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let card = s.ui.views(in: window).first { $0 is InboxCardView }
        let document = try s.found(card?.enclosingScrollView?.documentView, "the report's card")
        let name = UIProbe.subtree(document).first { ($0 as? NSTextField)?.stringValue == title }
        return try s.found(name?.superview, "“\(title)” on the card")
    }

    /// The button `name` of the point titled `title`.
    private static func planButton(_ name: String, of title: String, in window: NSWindow, s: ScenarioContext) throws
        -> ChromeButton
    {
        let buttons = UIProbe.subtree(try planView(title, in: window, s: s)).compactMap { $0 as? ChromeButton }
        return try s.found(
            buttons.first { $0.title == name },
            "“\(name)” on “\(title)”",
            got: "\(buttons.map(\.title))"
        )
    }

    // MARK: - Settings

    /// The Settings window of the docs' pictures, in points: its own size when it first opens.
    static let docsSettingsSize = NSSize(width: 1100, height: 760)

    /// Opens Settings from the project window, at ``docsSettingsSize``, on the page `page`.
    static func openSettings(at page: String, _ site: Site, s: ScenarioContext) async throws {
        if (try? s.ui.settingsWindow()) == nil {
            try await s.step("Press ⌘, (Settings…)") {
                try s.user.press(",", .command, in: site.window)
            } expect: {
                _ = try s.ui.settingsWindow()
            }
        }
        let settings = try s.ui.settingsWindow()
        try await resizeSettings(settings, s: s)
        try await s.step("Click \(page) in the list") {
            try s.user.press(try s.ui.accessibleButton(page, in: settings))
        } expect: {
            try s.ui.requireSettingsPage(page, in: settings)
        }
    }

    /// Makes Settings ``docsSettingsSize``, its top left corner where it is.
    private static func resizeSettings(_ settings: NSWindow, s: ScenarioContext) async throws {
        guard settings.frame.size != docsSettingsSize else { return }
        try await s.prepare("The user makes Settings \(Int(docsSettingsSize.width))×\(Int(docsSettingsSize.height))") {
            let frame = settings.frame
            let origin = NSPoint(x: frame.minX, y: frame.maxY - docsSettingsSize.height)
            settings.setFrame(NSRect(origin: origin, size: docsSettingsSize), display: true)
            settings.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// The Keymap row recorded in the picture: a command of WINDOW with no shortcut yet.
    static let recordedCommand = "Review"

    /// Records ⇧⌘K for Review: Push… has it, so the row asks whether to take it over.
    static func recordTakenShortcut(s: ScenarioContext) async throws {
        let settings = try s.ui.settingsWindow()
        try await s.step("Click \(recordedCommand) and press ⇧⌘K, which Push… uses") {
            try s.user.press(try s.ui.accessibleButton(recordedCommand, in: settings))
            s.user.postKey("k", [.command, .shift], in: settings)
        } expect: {
            let row = try s.ui.accessibleButton(recordedCommand, in: settings)
            try s.check(row.name.contains("⇧⌘K is used by Push…"), "the row naming Push…", got: row.name)
        }
    }

    /// Esc: the row of ``recordedCommand`` stays as it was.
    static func stopRecording(s: ScenarioContext) async throws {
        let settings = try s.ui.settingsWindow()
        let row = { s.ui.accessibleButtons(recordedCommand, in: settings).first?.name ?? "" }
        guard row().contains(" is used by ") else { return }
        try await s.step("Press Esc: \(recordedCommand) stays without a shortcut") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(!row().contains(" is used by "), "\(recordedCommand) as it was", got: row())
        }
    }

    // MARK: - Automations

    /// The automation of the picture: it collects the night's log with a script, and its skill sorts what it finds.
    static let triage = "Morning triage"
    static let triageScript = "collect.sh"
    static let triageSkill = "triage"
    static let triagePrompt = """
        # Morning triage

        Read `data/last-night.log`, which `collect.sh` wrote before you started, and the commits of the last day.
        Sort what failed with the `triage` skill and report each problem to the Inbox, most urgent first.

        """
    static let triageScriptText = """
        #!/bin/sh
        # The API's log of the last 24 hours and the commits since yesterday, for the agent to read.
        mkdir -p data
        tail -n 2000 "$HOME/.bookmarks/api.log" >data/last-night.log 2>/dev/null || : >data/last-night.log
        git -C "$DRAKKAR_PROJECT" log --since=yesterday --oneline >data/commits.txt

        """
    static let triageSkillText = """
        ---
        name: triage
        description: Sorting the night's failures by how soon they need a fix
        ---

        - **urgent**: requests fail or data is lost
        - **high**: slow or wrong answers that users notice
        - **normal**: everything else

        """
    /// The second project of the tree and its automation.
    static let extensionProject = "bookmarks-extension"
    /// The folder of the second project, beside bookmarks: an automation of a project that is not there fails.
    static var extensionFolder: URL {
        realHome.appending(path: "Projects/\(extensionProject)", directoryHint: .isDirectory)
    }
    static let releaseNotes = "Release notes draft"

    /// Morning triage of bookmarks, with its script, skill and daily schedule, and an automation of a second project.
    static func makeAutomations(s: ScenarioContext) async throws {
        let automations = s.app.store.automations
        try await s.prepare("The user's automations: \(triage) of bookmarks, \(releaseNotes) of \(extensionProject)") {
            guard let morning = AutomationTime(hour: 8, minute: 0), let monday = AutomationTime(hour: 9, minute: 30)
            else { return }
            try FileManager.default.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
            try Data().write(to: marker(of: extensionFolder))
            // The folder as the automations of the run name it, so they share one group of the tree.
            var made = Automation(
                id: UUID(),
                name: triage,
                projectPath: projectFolder.path(percentEncoded: false),
                schedule: .daily(morning),
                showInInbox: .whenSomethingToDo,
                model: model
            )
            let entry = try await automations.create(made, prompt: triagePrompt)
            made.runFirst = triageScript
            try await automations.edit(
                entry.slug,
                shown: entry.hash,
                edits: [
                    .write(path: triageScript, data: Data(triageScriptText.utf8), executable: true),
                    .write(
                        path: "skills/\(triageSkill)/\(AutomationSkillFile.fileName)",
                        data: Data(triageSkillText.utf8)
                    ),
                    .settings(made),
                ]
            )
            try await automations.setEnabled(true, slug: entry.slug)
            let other = Automation(
                id: UUID(),
                name: releaseNotes,
                projectPath: extensionFolder.path(percentEncoded: false),
                schedule: .mondays(monday),
                model: model
            )
            let notes = try await automations.create(
                other,
                prompt: "Draft the release notes of the commits since the last tag, in five bullets at most.\n"
            )
            try await automations.setEnabled(true, slug: notes.slug)
            await automations.refresh()
        }
    }

    /// Clicks Morning triage in the tree: its files under it, its General on the right.
    static func showMorningTriage(s: ScenarioContext) async throws {
        let settings = try s.ui.settingsWindow()
        let everything = {
            s.ui.accessibleElements(in: settings).map { "\($0.role?.rawValue ?? "-"):\($0.name)" }
                .joined(separator: " | ")
        }
        try await s.step("Click \(triage) in the tree") {
            try s.user.press(try s.ui.accessibleButton(triage, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("When", in: settings)
            try s.check(
                s.ui.showsText(startingWith: "scheduled", in: settings),
                "“scheduled · next …”",
                got: everything()
            )
        }
        guard s.ui.accessibleButtons(triageScript, in: settings).isEmpty else { return }
        s.user.postKey(String(Arrow.right), [], in: settings)
        let opened = await ScenarioWait.until(within: .seconds(10)) {
            _ = try s.ui.accessibleButton(triageScript, in: settings)
        }
        if opened != nil { s.note("\(triage) did not open with →: \(everything())") }
    }

    // MARK: - Flows

    /// The set of the default flow and the check selected in the picture.
    static let testsSet = FlowSet(id: "tests", name: "Tests", about: "Keep the suite green")
    static let finishCheck = "Run the tests"

    /// The lines of the default flow: the set Tests with a rule and a check before finishing, and a rule, a skill
    /// and a role outside it.
    static let flowLines: [FlowLine] = [
        FlowLine(
            id: "test-every-endpoint",
            title: "Test every endpoint",
            set: testsSet.id,
            about: "A test that calls it over HTTP",
            kind: .rule(
                text: "Each endpoint in bookmarks/app.py has a test in tests/test_app.py that calls it over HTTP."
            )
        ),
        FlowLine(
            id: "run-the-tests",
            title: finishCheck,
            set: testsSet.id,
            about: "The suite passes before claude says done",
            kind: .finishCheck(
                FlowFinishCheck(
                    condition: .filesChanged,
                    action: .command("python3 -m unittest -q"),
                    timeLimit: .seconds(300)
                )
            )
        ),
        FlowLine(
            id: "standard-library-only",
            title: "Standard library only",
            about: "No new dependencies without asking",
            kind: .rule(text: "The API runs on the Python standard library alone: ask before adding a dependency.")
        ),
        FlowLine(
            id: "curl-examples",
            title: "curl examples",
            about: "How the README shows an endpoint",
            kind: .skill(
                FlowSkill(
                    name: "curl-examples",
                    when: "Documenting an endpoint in README.md",
                    body: "Show each endpoint with one `curl` line against `localhost:8000` and the answer under it."
                )
            )
        ),
        FlowLine(
            id: "reviewer",
            title: "Reviewer",
            about: "A second look before a merge",
            kind: .role(
                FlowRole(
                    callItFor: "A second look at a change before it is merged",
                    instructions: "Read the diff against main. List what breaks the API or its tests, nothing else.",
                    model: .sonnet,
                    access: .readOnly
                )
            )
        ),
    ]

    /// Writes the set and the lines into the default flow, as Settings › Flows saves them.
    static func writeDefaultFlow(s: ScenarioContext) async throws {
        let flows = s.app.store.flows
        try await s.prepare("The user's default flow: the set Tests and four lines") {
            var slug = s.app.store.settings.defaultFlow
            if flows.flow(slug) == nil {
                slug = try await flows.createFlow(named: "Default")
                await flows.setDefaultFlow(slug)
            }
            try await flows.saveSet(testsSet, in: slug)
            for line in flowLines { try await flows.saveLine(line, in: slug, approvedByUser: true) }
        }
    }

    /// Clicks Run the tests in the tree: its fields on the right.
    static func showFinishCheck(s: ScenarioContext) async throws {
        let settings = try s.ui.settingsWindow()
        if s.ui.accessibleButtons(finishCheck, in: settings).isEmpty {
            try await s.step("Click the chevron of \(testsSet.name)") {
                let buttons = s.ui.accessibleElements(in: settings).filter { $0.role == .button }
                let row = try s.found(buttons.firstIndex { $0.name == testsSet.name }, "the row of \(testsSet.name)")
                let chevron = buttons[row...].dropFirst().first { $0.name == "Expand" }
                try s.user.press(try s.found(chevron, "its chevron", got: s.ui.buttonSummary(in: settings)))
            } expect: {
                _ = try s.ui.accessibleButton(finishCheck, in: settings)
            }
        }
        try await s.step("Click \(finishCheck) in the tree") {
            try s.user.press(try s.ui.accessibleButton(finishCheck, in: settings))
        } expect: {
            try s.check(s.ui.showsText("Time limit", in: settings), "Time limit", got: s.ui.buttonSummary(in: settings))
            try s.check(s.ui.showsText("Check before finishing", in: settings), "its kind", got: "another")
        }
    }

    // MARK: - Machines

    /// Clicks the run's server in Settings › Machines.
    static func showServer(s: ScenarioContext) async throws {
        let settings = try s.ui.settingsWindow()
        let server = try s.found(s.app.store.machines.servers.first?.name, "the run's server")
        try await s.step("Click \(server)") {
            try s.user.press(try s.ui.accessibleButton(server, in: settings))
        } expect: {
            try s.check(s.ui.showsText("Drakkar host", in: settings), "the server's rows", got: "not there")
        }
        // The run gave the server Claude Code through its host's calls, not the setup's card: the panel learns of it
        // when the host starts, as Restart host does.
        guard !s.ui.showsText("Claude Code", in: settings) else { return }
        try await s.step("Click Restart host", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Restart host", in: settings))
        } expect: {
            try s.check(
                s.ui.showsText("Claude Code", in: settings),
                "the Claude Code row",
                got: s.ui.buttonSummary(in: settings)
            )
            _ = try s.ui.accessibleButton("Restart host", in: settings)
        }
    }

    /// Notes the run's setup of the server as Set up server does at its end: finished, signed in with the token.
    ///
    /// The run set the server up through its host's calls, which leave the setup unfinished.
    static func finishServerSetup(s: ScenarioContext) async throws {
        let machines = s.app.store.machines
        let server = try s.found(machines.servers.first?.name, "the run's server")
        try await s.prepare("The admin of \(server) installs the sandbox's bubblewrap and socat; git knows its user") {
            let container = try ScenarioServer.ofThisRun()
            try await container.addPackages(["bubblewrap", "socat"])
            _ = try await container.run(
                "git config --global user.name 'Sam Rivera' && git config --global user.email sam@example.com"
            )
        }
        try await s.prepare("The setup of \(server) is finished, Claude signed in with the token from this Mac") {
            machines.update(server) { saved in
                saved.signInMethod = ClaudeSignInMethod.token.rawValue
                saved.tokenSince = Date()
                saved.setupFinished = true
                saved.setupStep = nil
                saved.setupCardDone = true
            }
        }
    }
}
/// Cuts a picture of a window to a part of it: a plain rectangle of the real frame.
enum SiteShotCrop {
    /// Writes the part `part` of the window, in its coordinates, of the picture `picture` into `target`.
    ///
    /// - Parameters:
    ///   - picture: The picture of the whole window.
    ///   - part: The part to keep, in the window's coordinates.
    ///   - size: The window's size in points.
    ///   - target: Where the cut goes.
    /// - Returns: Why there is no cut, `nil` once it is written.
    static func cut(_ picture: URL, to part: NSRect, of size: NSSize, into target: URL) -> String? {
        guard let data = try? Data(contentsOf: picture), let image = NSBitmapImageRep(data: data)?.cgImage else {
            return "the picture can't be read"
        }
        let scale = CGFloat(image.width) / size.width
        guard abs(CGFloat(image.height) / scale - size.height) < 1 else {
            return "the picture is \(image.width)×\(image.height), the window \(size.width)×\(size.height)"
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = CGRect(
            x: part.minX * scale,
            y: (size.height - part.maxY) * scale,
            width: part.width * scale,
            height: part.height * scale
        )
        .integral.intersection(bounds)
        guard !rect.isEmpty, let cut = image.cropping(to: rect),
            let png = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
        else { return "the part \(NSStringFromRect(part)) is outside the picture" }
        do {
            try png.write(to: target)
        } catch {
            return "not written: \(error.localizedDescription)"
        }
        return nil
    }
}
#endif
