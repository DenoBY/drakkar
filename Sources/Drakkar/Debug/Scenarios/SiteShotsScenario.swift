#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Pictures of the live app for the website and the docs, with the real Claude Code at work.
///
/// A tool, not a check (``Scenarios/tools``): `Scripts/site_shots.sh <folder>` runs it before a release and writes
/// each picture as `<id>.png` there. The project is ``project``, a small JSON API in Python; the agent of main is the
/// stand-in claude, which adds ``backlog`` with `backlog_add` and hands three of the tasks to workspaces of their own
/// with `create_workspaces`. Those three run the real `claude` (`SITE_SHOTS_CLAUDE`, the user's own sign-in) through
/// ``wrapper``: one may only edit and ends done, one asks before each edit and waits for the user, one runs a slow
/// test suite and is still working. Every picture is of the window at ``size``.
///
/// After them, the user's connections in Settings, a real claude in main that hands two tasks out with
/// `create_workspaces` and is woken with their reports, and the notices of agents that need the user or finished.
///
/// The project also has a place on the run's Docker server (``ScenarioServer``, `dev-1`): the first launch connects
/// the server, the second gives it Claude Code signed in with the access token in ``serverTokenVariable`` and makes
/// everything else. There main serves the API in a shell, and the workspace ``serverWorkspace`` has a real claude with
/// a shell below it with the git log of the server's copy and a shell tab that wrote to the API.
///
/// Each ``Shot`` gives `<id>.png`, the window before its motion and the poster of its film (or after it, for a
/// motion that leads to what the shot is about), and `<id>.mp4`, a few seconds of the window while its motion plays.
/// A picture taken elsewhere than the film's start has `<id>-start.png` beside it, the window as the film starts: the
/// film's poster. A new one is one more ``Shot`` in ``shots``: its id, the steps that bring the window to it and the
/// steps filmed, as a user does them. The shots run in order on the same window, so a shot that changes the mode or
/// the tab says what it wants.
///
/// The docs' pictures come after them, in ``docShots``: stills without a film (``Shot/still(_:in:show:)``), some cut to
/// a dialog or a corner of the window (``Shot/cropped(to:)``), the whole window kept beside the cut as `<id>-full.png`.
enum SiteShotsScenario {
    /// One picture and its film: `<id>.png` and `<id>.mp4` in the output folder.
    struct Shot {
        let id: String
        /// How long the film runs; its longest for a film that ends with its steps.
        let seconds: Int
        /// The window of the picture and the film, found once the shot's steps brought it.
        private(set) var window: @MainActor (Site, ScenarioContext) throws -> NSWindow
        /// The steps that bring the window to the picture, before the film.
        let show: @MainActor (Site, ScenarioContext) async throws -> Void
        /// The steps filmed.
        let play: @MainActor (Site, ScenarioContext) async throws -> Void
        /// True when the window must be uncovered for its picture: a Markdown text draws nothing covered.
        private(set) var uncovered: Bool
        /// The steps after the film that bring the window to the picture, for a picture of where the film leads
        /// rather than where it starts; `nil` for the window before the film.
        private(set) var afterFilm: (@MainActor (Site, ScenarioContext) async throws -> Void)?
        /// The steps between the picture and the film, for a film that starts elsewhere than the picture.
        private(set) var beforeFilm: (@MainActor (Site, ScenarioContext) async throws -> Void)?
        /// True when the notices in the window are what the shot is about: none is closed for it.
        private(set) var keepsNotices: Bool
        /// True for a picture alone, without a film.
        private(set) var isStill: Bool
        /// True for a film that ends as its steps end, at ``seconds`` the latest: steps whose length a real agent sets.
        private(set) var endsWithPlay: Bool
        /// The part of the window the picture is cut to, in its coordinates, `nil` for the whole window.
        ///
        /// Found once the shot's steps brought the window; the cut is `<id>.png`, the whole window `<id>-full.png`.
        private(set) var crop: (@MainActor (Site, ScenarioContext) throws -> NSRect)?

        init(
            id: String,
            seconds: Int,
            in window: KeyPath<Site, NSWindow> = \.window,
            show: @escaping @MainActor (Site, ScenarioContext) async throws -> Void,
            play: @escaping @MainActor (Site, ScenarioContext) async throws -> Void
        ) {
            self.id = id
            self.seconds = seconds
            self.window = { site, _ in site[keyPath: window] }
            self.show = show
            self.play = play
            uncovered = false
            afterFilm = nil
            beforeFilm = nil
            keepsNotices = false
            isStill = false
            endsWithPlay = false
            crop = nil
        }

        /// A picture without a film, of the window once `show` brought it.
        static func still(
            _ id: String,
            in window: KeyPath<Site, NSWindow> = \.window,
            show: @escaping @MainActor (Site, ScenarioContext) async throws -> Void
        ) -> Shot {
            var shot = Shot(id: id, seconds: 0, in: window, show: show) { _, _ in }
            shot.isStill = true
            return shot
        }

        /// This shot, its picture cut to the part of the window `part` gives, the whole window kept beside it.
        func cropped(to part: @escaping @MainActor (Site, ScenarioContext) throws -> NSRect) -> Shot {
            var shot = self
            shot.crop = part
            return shot
        }

        /// This shot, in the window `find` gives once its steps brought it, such as Settings.
        func inWindow(_ find: @escaping @MainActor (Site, ScenarioContext) throws -> NSWindow) -> Shot {
            var shot = self
            shot.window = find
            return shot
        }

        /// This shot, its film started after the picture and then `steps`.
        func filmFrom(_ steps: @escaping @MainActor (Site, ScenarioContext) async throws -> Void) -> Shot {
            var shot = self
            shot.beforeFilm = steps
            return shot
        }

        /// This shot, the notices in its window left for its picture and its film.
        func keepingNotices() -> Shot {
            var shot = self
            shot.keepsNotices = true
            return shot
        }

        /// This shot, its window uncovered for the picture and the film.
        func uncoveredForPicture() -> Shot {
            var shot = self
            shot.uncovered = true
            return shot
        }

        /// This shot, its film ended as its steps end, at ``seconds`` the latest.
        func filmUntilPlayEnds() -> Shot {
            var shot = self
            shot.endsWithPlay = true
            return shot
        }

        /// This shot, its picture taken after the film and then `steps`, not before the film.
        func pictureAfterFilm(_ steps: @escaping @MainActor (Site, ScenarioContext) async throws -> Void) -> Shot {
            var shot = self
            shot.afterFilm = steps
            return shot
        }
    }

    /// What the shots work on.
    struct Site {
        let repo: URL
        let project: ProjectStore
        let window: NSWindow
        /// The Scratch window, there from the start and shown with ⌘J.
        let scratch: NSWindow
        /// The workspace of each agent, by ``Agent``.
        let workspaces: [Agent: WorkspaceModel]
        /// The place of the project on the server and its shell workspace there.
        let server: (place: ProjectStore, workspace: WorkspaceModel)
    }

    /// The three real agents and what each is made to do.
    enum Agent: String, CaseIterable {
        /// May edit without asking: ends done, its change waiting in Review.
        case health
        /// Asks before each edit: waits for the user.
        case validation
        /// Runs the slow suite first: still working while the pictures are taken.
        case pagination

        var name: String {
            switch self {
            case .health: "health-endpoint"
            case .validation: "validate-urls"
            case .pagination: "pagination"
            }
        }

        var type: String { self == .validation ? "fix" : "feature" }
        var branch: String { "\(type)/\(name)" }
        /// The backlog task it takes, by its number.
        var task: Int { (Agent.allCases.firstIndex(of: self) ?? 0) + 1 }

        var prompt: String {
            switch self {
            case .health:
                "Add a GET /health endpoint to bookmarks/app.py that answers the status, the uptime in seconds "
                    + "and the number of bookmarks, with a test in tests/test_app.py. Do not run anything."
            case .validation:
                "Make Store.add in bookmarks/store.py reject a URL that does not start with http:// or https:// "
                    + "with a ValueError, and add a test for it in tests/test_store.py."
            case .pagination:
                "Run the test suite with python3 -m unittest first. Then add ?limit= and ?offset= to "
                    + "GET /bookmarks in bookmarks/app.py with tests, and run the suite again."
            }
        }

        /// What the wrapper adds to the agent's command line: how much it may do without asking.
        var options: [String] {
            switch self {
            case .health: ["--permission-mode", "acceptEdits", "--allowedTools", "Bash"]
            // Without Bash it edits with Edit, whose question shows the change, not an absolute path.
            case .validation: ["--permission-mode", "default", "--disallowedTools", "Bash"]
            case .pagination: ["--permission-mode", "acceptEdits", "--allowedTools", "Bash"]
            }
        }
    }

    /// The window of every picture, in points.
    static let size = NSSize(width: 1320, height: 860)
    /// The model of the real agents: quick and cheap, the pictures need little of it.
    static let model = "sonnet"
    /// The note written in Review, on the line of the health answer's status, else the first line the agent added.
    static let note = "Return the app's version here too, so the deploy check can read it."

    /// The pictures, in the order they are taken.
    static let shots: [Shot] = [
        Shot(id: "workspaces", seconds: 11) { site, s in
            try await showTab(of: .validation, site, s: s)
            try await runTests(beside: .validation, site, s: s)
        } play: { site, s in
            try await pause(1.5)
            try await allowEdit(of: .validation, site, s: s)
            try await pause(1.5)
            try await typeInShell(of: .validation, testCommand, site, s: s)
            try await pause(4)
        },
        Shot(id: "review", seconds: 8) { site, s in
            try await showReview(site, s: s)
        } play: { site, s in
            try await pause(1)
            try await writeNote(site, s: s)
            try await pause(1.5)
        },
        Shot(id: "sessions", seconds: 10) { site, s in
            try await s.prepare("The user clicks bookmarks of this Mac in the sidebar") {
                site.project.showPlace(site.project)
            }
            try await copySessions(s: s)
            try await s.step("Press ⌘2 (Sessions)", within: .seconds(30)) {
                try s.user.press("2", .command, in: site.window)
            } expect: {
                try s.check(site.project.mode == .sessions, "the Sessions mode", got: "\(site.project.mode)")
                let count = s.ui.views(in: site.window).compactMap { ($0 as? NSTextField)?.stringValue }
                    .first { $0.hasSuffix(" live") && $0.contains(" sessions · ") }
                try s.check(count != nil, "the sessions listed", got: "no count under the list")
            }
        } play: { site, s in
            try await readSession(of: .health, site, s: s)
        }
        .pictureAfterFilm { site, s in
            try await scrollTranscriptToTop(site, s: s)
        },
        Shot(id: "git-log", seconds: 7) { site, s in
            try await showTab(of: .health, site, s: s)
            try await s.step("Press ⌘9 (Git Log)") {
                try s.user.press("9", .command, in: site.window)
            } expect: {
                _ = try s.ui.drawnRow("Add the JSON API", inListLabeled: "Commits", in: site.window)
            }
        } play: { site, s in
            for subject in ["README with curl examples", "Add the JSON API", "Initial bookmarks store"] {
                try await pause(1.5)
                try s.user.press(try s.ui.drawnRow(subject, inListLabeled: "Commits", in: site.window))
            }
            try await pause(1.2)
        },
        Shot(id: "files", seconds: 7) { site, s in
            try await showFiles(site, s: s)
        } play: { site, s in
            for file in ["tests/test_app.py", "bookmarks/app.py"] {
                try await pause(1.6)
                let row = try s.found(
                    s.ui.treeRows(in: site.window).first { $0.accessibilityLabel()?.hasPrefix(file) == true },
                    "the tree row of \(file)"
                )
                try s.user.press(row)
            }
            try await pause(2)
        },
        Shot(id: "backlog", seconds: 6) { site, s in
            try await s.step("Press ⌘3 (Backlog)") {
                try s.user.press("3", .command, in: site.window)
            } expect: {
                try s.check(site.project.mode == .backlog, "the Backlog mode", got: "\(site.project.mode)")
                _ = try s.ui.label(backlog[0].title, in: site.window)
                try s.check(
                    (try? s.ui.label("Add a description", in: site.window)) == nil,
                    "the selected task's description in its card",
                    got: "Add a description"
                )
                _ = try cardEditButton(in: site.window, s: s)
            }
            // The card's Markdown is a web page, which a film shows black: its picture is backlog-card.png, and the
            // film edits the description in the card's own editor, which is text.
            try await waitForPointerAway(from: site.window, s: s)
            try await pause(1.5)
            await s.shot("backlog-card", of: site.window)
            try await s.step("Press ✎ on the card") {
                try s.user.press(try cardEditButton(in: site.window, s: s))
            } expect: {
                _ = try descriptionEditor(in: site.window, s: s)
            }
            // A click into the text would wait in its tracking loop for a mouse-up a posted click never brings: the
            // description takes the keys as VoiceOver gives them, the caret where the click would put it, at its end.
            try await s.step("Click after the description's last line") {
                let editor = try descriptionEditor(in: site.window, s: s)
                try s.user.focus(editor)
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            } expect: {
                let editor = try descriptionEditor(in: site.window, s: s)
                try s.check(
                    site.window.firstResponder === editor
                        && editor.selectedRange().location == (editor.string as NSString).length,
                    "the caret at the end of the description",
                    got: "\(s.ui.focus(in: site.window)) at \(editor.selectedRange()) of \(editor.string.utf16.count)"
                )
            }
        } play: { site, s in
            try await pause(1)
            for character in "\n- an empty file is an error" {
                s.user.type(String(character), in: site.window)
                try await pause(0.05)
            }
            try await pause(2.5)
        }
        .uncoveredForPicture(),
        Shot(id: "inbox", seconds: 6) { site, s in
            try await showTab(of: .health, site, s: s)
            try await s.step("Press ⌘8 (Inbox)", within: .seconds(300)) {
                try s.user.press("8", .command, in: site.window)
            } expect: {
                let items = s.app.store.inbox.visibleItems
                try s.check(items.count >= automations.count, "the automations' reports", got: "\(items.count)")
            }
        } play: { _, _ in
            try await pause(5.5)
        }
        .uncoveredForPicture(),
        Shot(id: "servers", seconds: 14) { site, s in
            try await showServerAgent(site, s: s)
            try await giveServerTask(site, s: s)
        } play: { site, s in
            try await walkWorkspaces(site, s: s)
        }
        .filmFrom { site, s in
            try await clickMain(site, s: s)
            // The window draws main before the film's first frame.
            try await pause(1)
        },
        Shot(id: "scratch", seconds: 14, in: \.scratch) { site, s in
            try await openScratch(site, s: s)
            try await askInScratch(scratchQuestions[0], site, s: s)
        } play: { site, s in
            try await pause(1)
            try await askInScratch(scratchQuestions[1], site, s: s)
        },
        Shot(id: "connections", seconds: 6) { site, s in
            try await showConnections(site, s: s)
        } play: { _, s in
            let settings = try s.ui.settingsWindow()
            for name in ["sentry", "bookmarks.prod"] {
                try await pause(1.6)
                try s.user.press(try s.ui.accessibleButton(name, in: settings))
            }
            try await pause(2)
        }
        .inWindow { _, s in try s.ui.settingsWindow() },
        // One take from the request to the lead's answer to both reports; the servers' shot hid Files, and the
        // terminals here take the width.
        Shot(id: "delegate", seconds: 900) { site, s in
            try await closeSettings(s: s)
            try await typeLeadRequest(site, s: s)
        } play: { site, s in
            try await pause(1.2)
            try await sendLeadRequest(site, s: s)
            try await waitForReports(site, s: s)
            try await pause(3)
        }
        .filmUntilPlayEnds()
        .pictureAfterFilm { _, _ in },
        Shot(id: "attention", seconds: 16) { site, s in
            try await setFilesPanel(shown: true, site, s: s)
            try await askForAttention(site, s: s)
        } play: { site, s in
            try await holdNotices(site, s: s)
            try await pause(2)
        }
        .pictureAfterFilm { site, s in
            try await waitForNotices(site, s: s)
        }
        .keepingNotices(),
    ]

    /// The ids in `SITE_SHOTS_ONLY`, comma-separated: only these shots are taken; empty for every shot.
    ///
    /// The setup the chosen shots stand on is still made. A picture that needs an earlier shot's steps names that
    /// shot too.
    static let only: Set<String> = Set(
        (ProcessInfo.processInfo.environment["SITE_SHOTS_ONLY"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    )
    /// The ids of Welcome's pictures, taken in the first launch.
    static let welcomeIds: Set<String> = ["first-run", "welcome-list"]

    /// Every shot in the order taken: the site's, then the docs'.
    static var allShots: [Shot] { shots + docShots }

    /// True when the shot `id` is taken in this run.
    static func takes(_ id: String) -> Bool { only.isEmpty || only.contains(id) }

    /// Waits `seconds` of the film.
    static func pause(_ seconds: Double) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths("Scripts/site_shots.sh"),
        summary: "Pictures and films for the website and the docs: three real Claude Code agents in workspaces, "
            + "Review with a note, Sessions, the Git log, Files, the Backlog, the Inbox, a server, Scratch, Settings › "
            + "Connections, a claude handing work out with create_workspaces and the notices of agents, each as "
            + "<id>.png and <id>.mp4; then stills for the docs: Welcome's first run and list, the history under the "
            + "bell, the Sessions list, Find in files, Commit, Merge, a report in the Inbox, pages of Settings, Workspace "
            + "settings, agents' copies, find in a terminal and the status bar (Scripts/site_shots.sh)",
        launches: 2,
        needsServer: true,
        looksOfficial: true,
        timeLimit: .seconds(1800)
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        try await s.prepare("Every shot in SITE_SHOTS_ONLY is one of the run's") {
            let known = Set(allShots.map(\.id)).union(welcomeIds)
            let unknown = only.subtracting(known).sorted()
            try s.check(unknown.isEmpty, "known shots", got: unknown.joined(separator: ", "))
        }
        guard s.launch > 1 else {
            if !welcomeIds.filter(takes).isEmpty { try await welcomeShots(s: s) }
            try await ServerConnectScenario.connect(server, s: s)
            return
        }
        let claude = try await s.prepare("Find the real claude in SITE_SHOTS_CLAUDE") {
            let path = ProcessInfo.processInfo.environment["SITE_SHOTS_CLAUDE"] ?? ""
            try s.check(
                FileManager.default.isExecutableFile(atPath: path),
                "the real claude in SITE_SHOTS_CLAUDE (Scripts/site_shots.sh sets it)",
                got: path.isEmpty ? "nothing" : path
            )
            return path
        }
        let repo = try await s.prepare("Make bookmarks, a small JSON API, with a few commits") {
            try await makeProject(s: s)
        }
        let serverFolder = try await s.prepare("The same bookmarks on \(server.name), cloned from this Mac's") {
            let bundle = s.root.url.appending(path: "bookmarks.bundle")
            _ = try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            return try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > bookmarks.bundle"
                    + " && git clone -q -b main bookmarks.bundle projects/bookmarks && cd projects/bookmarks"
                    + " && git config user.name 'Sam Rivera' && git config user.email sam@example.com && pwd"
            )
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("The user makes the window \(Int(size.width))×\(Int(size.height))") {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        let onServer = try await addServerPlace(server, folder: serverFolder, repo: repo, project: project, s: s)
        // After the server's workspace: the Location is one for every machine, and the server has no ~/Projects.
        try await s.prepare("The shells of the run: a plain prompt, no login line") {
            // The prompt names no user or machine, and the login line of login(1) is cleared away.
            let rc = "PROMPT='%1~ %# '\nprintf '\\033[2J\\033[3J\\033[H'\n"
            try rc.write(to: s.root.home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        }
        try await s.prepare(
            "Settings: workspaces in ~/Projects/.worktrees, Scratch in ~/Projects/scratch, no limits, no notices in the window"
        ) {
            project.showPlace(project)
            var settings = s.app.store.settings
            settings.worktreesFolder = worktreesFolder.path(percentEncoded: false)
            settings.scratch.folder = scratchFolder.path(percentEncoded: false)
            settings.statusBarParts.limits = false
            // Notices go to the history: a stack in the corner would cover the pictures.
            for category in NoticeCategory.allCases { settings.notifications[category].inWindow = false }
            await s.app.store.saveSettings(settings)
        }
        let main = try await startMainAgent(project: project, window: window, s: s)
        try await addBacklog(project: project, pane: main, s: s)
        try await s.prepare("New agents run the real claude through the wrapper") {
            let wrapper = try writeWrapper(claude: claude, s: s)
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = wrapper.path(percentEncoded: false)
            await s.app.store.saveSettings(settings)
        }
        try await startAutomations(s: s)
        let workspaces = try await handOut(project: project, pane: main, s: s)
        // The stand-in sends no hooks of its own: its row would say "starting" in every picture.
        try await s.step("The stand-in of main sends its session start, as claude's hook does") {
            try s.ui.terminal(of: main).sendText("start", submit: true)
        } expect: {
            try s.check(!main.isStarting, "the agent of main started", got: "starting")
        }
        let scratch = try s.found(
            NSApp.windows.first { $0.windowController is ScratchWindowController },
            "the Scratch window"
        )
        let site = Site(
            repo: repo,
            project: project,
            window: window,
            scratch: scratch,
            workspaces: workspaces,
            server: onServer
        )
        for agent in Agent.allCases { try await trustFolder(of: agent, site, s: s) }
        try await waitForAgents(site, s: s)
        try await startMainClaude(site, s: s)
        try await splitWithShell(of: .validation, site, s: s)
        try await fillServer(site, s: s)
        for shot in allShots where takes(shot.id) {
            if shot.uncovered {
                try await ScenarioWindowLevels.uncovered(window) { try await take(shot, site, s: s) }
            } else {
                try await take(shot, site, s: s)
            }
        }
        try await stopProxy(s: s)
        try await s.prepare("Leave no sessions of the run in the user's ~/.claude") {
            // Scratch and the automations run in the run's root, which claude names by its real path.
            for folder in try ownSessionFolders(s: s, also: [s.root.url, realPath(of: s.root.url)]) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// The steps of `shot`, its picture and then its film.
    private static func take(_ shot: Shot, _ site: Site, s: ScenarioContext) async throws {
        try await shot.show(site, s)
        let window = try shot.window(site, s)
        if !shot.keepsNotices { try await waitForQuiet(window, s: s) }
        try await waitForPointerAway(from: window, s: s)
        // A Markdown text drawn while the window was covered shows once it was uncovered a moment.
        if shot.uncovered { try await pause(1.5) }
        if shot.afterFilm == nil { try await picture(shot, of: window, site, s: s) }
        guard !shot.isStill else { return }
        if let beforeFilm = shot.beforeFilm {
            try await beforeFilm(site, s)
            if !shot.keepsNotices { try await waitForQuiet(window, s: s) }
        }
        if shot.afterFilm != nil || shot.beforeFilm != nil { await s.shot("\(shot.id)-start", of: window) }
        try await s.record(shot.id, of: window, seconds: shot.seconds, endsWithActions: shot.endsWithPlay) {
            try await shot.play(site, s)
        }
        if let afterFilm = shot.afterFilm {
            try await afterFilm(site, s)
            if !shot.keepsNotices { try await waitForQuiet(window, s: s) }
            await s.shot(shot.id, of: window)
        }
    }

    // MARK: - The server

    /// The name of the shell workspace on the server.
    static let serverWorkspace = "migrate-sqlite"

    /// Gives bookmarks its place on the server, as Add to leaves it, and makes a shell workspace there.
    private static func addServerPlace(
        _ server: ScenarioServer,
        folder: String,
        repo: URL,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws -> (place: ProjectStore, workspace: WorkspaceModel) {
        let store = s.app.store
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await setUpClaude(on: server, s: s)
        try await s.prepare("bookmarks has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(store.projectId(ofProjectAt: repo), at: folder)
            store.addPlace(
                ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory)),
                toProjectAt: repo
            )
        }
        var place: ProjectStore?
        try await s.step("Look at the place on \(server.name)", within: .seconds(30)) {
        } expect: {
            let found = try s.found(project.placeStores.first, "the place on \(server.name)")
            try s.check(found.main.branch == "main", "main read on \(server.name)", got: found.mainName)
            place = found
        }
        let onServer = try s.found(place, "the place on \(server.name)")
        try await s.prepare("A claude workspace \(serverWorkspace) on \(server.name)") {
            project.showPlace(onServer)
            await onServer.newWorkspace(
                NewWorkspaceRequest(branchType: "feature", branchName: serverWorkspace, agent: .claude)
            )
        }
        var workspace: WorkspaceModel?
        let made = {
            onServer.workspaces.first { !$0.isMain }
        }
        // A project never set up asks first, as for this Mac: nothing to set up for a shell.
        let question = "Set up workspaces for bookmarks?"
        let window = try s.ui.projectWindow(of: repo)
        try await s.step("Wait for the workspace or the setup question", within: .seconds(60)) {
        } expect: {
            try s.check(made() != nil || s.ui.dialog(question, in: window) != nil, "either", got: "neither")
        }
        if made() == nil {
            try await s.step("Click Nothing to set up", within: .seconds(60)) {
                let dialog = try s.ui.requireDialog(question, in: window)
                try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
            } expect: {
                workspace = try s.found(
                    made(),
                    "the workspace on \(server.name)",
                    got: "\(onServer.workspaces.map { "\($0.name) \($0.branch ?? "-")" })"
                )
            }
        }
        try await s.step("Wait for \(serverWorkspace) on \(server.name)", within: .seconds(60)) {
        } expect: {
            workspace = try s.found(
                made(),
                "the workspace on \(server.name)",
                got: "\(onServer.workspaces.map { $0.branch ?? $0.folderName })"
            )
        }
        return (onServer, try s.found(workspace, "the workspace on \(server.name)"))
    }

    /// What the server needs for Claude Code (bash, curl, ripgrep, its libraries) and for the project (python3).
    static let serverPackages = ["bash", "curl", "ripgrep", "libgcc", "libstdc++", "python3"]
    /// The variable of the access token the server's Claude Code signs in with: Scripts/site_shots.sh takes it from
    /// the Keychain for the run only; never shown or written.
    static let serverTokenVariable = "SITE_SHOTS_SERVER_TOKEN"
    /// The task of the claude on the server, small and read-only: the picture wants it at work, not its edits.
    static let serverTask =
        "Read bookmarks/store.py and list, in four short bullets, what moving Store to SQLite would take. "
        + "Do not edit anything."

    /// Gives the server Claude Code, as Set up server does: what it needs, its install and the token sign-in.
    private static func setUpClaude(on server: ScenarioServer, s: ScenarioContext) async throws {
        let client = try s.found(s.app.store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        let claude = HostClaudeSetup(client: client)
        try await s.prepare("The admin of \(server.name) installs \(serverPackages.joined(separator: ", "))") {
            try await server.addPackages(serverPackages)
            // Its user has started Claude Code there before: no theme to pick at the first start, no notice of auto
            // mode as the default, and the announcements seen as often as on this Mac, which shows them no more. The
            // host's agents keep their Claude Code files in its own folder (CLAUDE_CONFIG_DIR).
            var config: [String: Any] = [
                "hasCompletedOnboarding": true,
                "theme": "dark",
                "hasSeenAutoDefaultNotice": true,
            ]
            let ownConfig = realHome.appending(path: ".claude.json", directoryHint: .notDirectory)
            if let data = try? Data(contentsOf: ownConfig),
                let own = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let seen = own["announcementImpressions"]
            {
                config["announcementImpressions"] = seen
            }
            let bytes = try JSONSerialization.data(withJSONObject: config).base64EncodedString()
            _ = try await server.run(
                "mkdir -p ~/.drakkar-host/claude/config"
                    + " && echo '\(bytes)' | base64 -d >~/.drakkar-host/claude/config/.claude.json"
            )
            // A short prompt with the machine's name and the folder's, and no pager to wait in.
            _ = try await server.run(
                #"printf '%s\n' "PS1='\h:\W \$ '" 'export PAGER=cat GIT_PAGER=cat' >~/.profile"#
            )
        }
        // The run's Mac reads a settings file of its own: the server gets the proxy of the user's, as Same as this Mac
        // gives it, before Claude Code's download and sign-in.
        let settings = realHome.appending(path: ".claude/settings.json", directoryHint: .notDirectory)
        if let data = try? Data(contentsOf: settings), let proxy = ClaudeSettingsProxy.proxy(fromSettings: data) {
            try await s.prepare("\(server.name) goes out through this Mac's proxy, as Same as this Mac") {
                try await claude.setProxy(proxy)
            }
        }
        try await s.prepare("Install Claude Code on \(server.name), as Set up server does") {
            var result = "no answer"
            for await line in claude.install(nil) {
                switch line {
                case .downloading: continue
                case .installed(let version): result = "installed \(version)"
                case .failed(let failure): result = failure.words
                }
            }
            try s.check(result.hasPrefix("installed"), "Claude Code installed", got: result)
        }
        try await s.prepare("Sign Claude Code on \(server.name) in with the token in \(serverTokenVariable)") {
            let token = (ProcessInfo.processInfo.environment[serverTokenVariable] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try s.check(
                !token.isEmpty,
                "a token in \(serverTokenVariable) (Scripts/site_shots.sh sets it)",
                got: "none"
            )
            try await claude.setToken(.oauthToken, token)
            // The Mac's settings, as the setup carries them: the agents' model and their English.
            var carried: [String: JSONValue] = ["model": .string(model)]
            carried.merge(englishSettings) { _, setting in setting }
            _ = try await claude.syncSettings(.object(carried))
            let status = try await claude.authStatus()
            try s.check(status.signedIn, "Claude Code signed in", got: "not signed in")
        }
    }

    /// Gives the server's main a shell serving the API, its workspace a shell tab that calls it and a shell below claude
    /// with the copy's git log: its lines are short enough for the site's crops of the shot to hold them whole.
    private static func fillServer(_ site: Site, s: ScenarioContext) async throws {
        let place = site.server.place
        let agentTab = try s.found(place.tab(for: site.server.workspace), "the tab of \(serverWorkspace)")
        let agent = try s.found(agentTab.agentPane, "the claude of \(serverWorkspace)")
        try await trustFolder(of: agent, named: serverWorkspace, in: site.window, s: s) {
            site.project.show(.workspaces)
            site.project.showPlace(place)
            place.activate(agentTab)
        }
        let serving = try await openServerShell("main", site, s: s) { place.newTab(.shell) }
        try await runInServerShell("python3 -m bookmarks.app", in: serving, s: s) { $0.contains("bookmarks.app") }
        let calling = try await openServerShell(serverWorkspace, site, s: s) {
            place.openShell(in: site.server.workspace)
        }
        let post =
            "curl -s localhost:8000/bookmarks -d '{\"url\": \"https://sqlite.org\", \"title\": \"SQLite\"}' -w '\\n'"
        try await runInServerShell(post, in: calling, s: s) { $0.contains("\"title\": \"SQLite\"") }
        let reading = try await splitServerAgent(agentTab, site, s: s)
        // Through cat: no pager, and no branch names that would make the first line long.
        try await runInServerShell("git log --oneline | cat", in: reading, s: s) {
            $0.contains("Initial bookmarks store")
        }
        try await s.step("Look at main's shell on \(site.server.place.mainName)") {
        } expect: {
            let screen = try s.ui.screen(of: serving)
            try s.check(screen.contains("POST /bookmarks"), "the API's log of the POST", got: s.tail(screen))
        }
    }

    /// Splits the claude tab of the server's workspace with a shell below, as the user does with ⇧⌘D.
    private static func splitServerAgent(_ tab: TabModel, _ site: Site, s: ScenarioContext) async throws -> PaneModel {
        let place = site.server.place
        try await s.prepare("The user clicks the claude of \(serverWorkspace)") {
            site.project.show(.workspaces)
            site.project.showPlace(place)
            place.activate(tab)
        }
        try await s.step("Press ⇧⌘D (Split Down…)") {
            try s.user.press("d", [.command, .shift], in: site.window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: site.window)
        }
        var made: PaneModel?
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: site.window))
        } expect: {
            let pane = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "a shell below claude")
            try s.check(pane.serverSession != nil, "a session on the server", got: "none yet")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("$ "), "the shell's prompt", got: s.tail(screen))
            made = pane
        }
        return try s.found(made, "the shell below claude")
    }

    /// Opens a shell tab on the server with `open`, as the user does, and waits for its prompt.
    private static func openServerShell(
        _ name: String,
        _ site: Site,
        s: ScenarioContext,
        open: @escaping @MainActor () -> Void
    ) async throws -> PaneModel {
        let place = site.server.place
        let before = Set(place.tabs.map(\.id))
        try await s.prepare("The user opens a shell tab in \(name) on the server") {
            site.project.showPlace(place)
            open()
        }
        var made: PaneModel?
        try await s.step("Wait for the shell of \(name) on the server", within: .seconds(30)) {
        } expect: {
            let tab = try s.found(place.tabs.first { !before.contains($0.id) }, "a new tab on the server")
            let pane = try s.found(tab.orderedPanes.first, "its shell")
            try s.check(pane.serverSession != nil, "a session on the server", got: "none yet")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("$ "), "the shell's prompt", got: s.tail(screen))
            made = pane
        }
        return try s.found(made, "the shell of \(name)")
    }

    /// Types `line` into the shell `pane` on the server and runs it; `done` tells by its screen, which may wrap the
    /// line, when it did.
    private static func runInServerShell(
        _ line: String,
        in pane: PaneModel,
        s: ScenarioContext,
        done: @escaping (String) -> Bool
    ) async throws {
        try await s.step("Type “\(line)” and press Return", within: .seconds(30)) {
            try s.ui.terminal(of: pane).sendText(line, submit: true)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(done(screen), "“\(line)” run", got: s.tail(screen))
        }
    }

    /// The claude of the server's workspace in front, the Files panel hidden.
    private static func showServerAgent(_ site: Site, s: ScenarioContext) async throws {
        let place = site.server.place
        let tab = try serverAgentTab(site, s: s)
        try await s.prepare("The user clicks \(serverWorkspace) in the sidebar") {
            if site.project.isInboxOpen { site.project.toggleInbox() }
            site.project.show(.workspaces)
            if site.project.isGitLogOpen { site.project.toggleGitLog() }
            site.project.showPlace(place)
            place.show(.workspaces)
            place.activate(tab)
        }
        try await restartForQuietStart(tab, site, s: s)
        try await s.step("Look at \(serverWorkspace)", within: .seconds(30)) {
        } expect: {
            try s.check(site.project.shownStore === place, "the place on the server shown", got: "this Mac's")
            try s.check(!site.project.isInboxOpen, "the Inbox closed", got: "open")
            let pane = try s.found(tab.agentPane, "its claude")
            let screen = try s.ui.screen(of: pane)
            let ready = screen.contains("? for shortcuts") || screen.contains("mode on")
            try s.check(ready, "claude at its prompt", got: s.tail(screen))
        }
        // Files has a shot of its own: the terminals here take the width.
        try await setFilesPanel(shown: false, site, s: s)
    }

    /// Shows or hides the Files panel with ⇧⌘E, as the user does; one for every place of the project's tab.
    static func setFilesPanel(shown: Bool, _ site: Site, s: ScenarioContext) async throws {
        guard site.project.isFilesPanelShown != shown else { return }
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: site.window)
        } expect: {
            try s.check(
                site.project.isFilesPanelShown == shown,
                "the Files panel \(shown ? "shown" : "hidden")",
                got: shown ? "hidden" : "shown"
            )
        }
    }

    /// Restarts the claude of `tab` once, as the user does: `/exit`, then Restart on the pane's strip.
    ///
    /// Its first start told of what is news only once: the flow plugin that came after it ("restart to apply") and
    /// Claude Code's announcement, which it marks as shown. The new start loads the plugin and says neither.
    private static func restartForQuietStart(_ tab: TabModel, _ site: Site, s: ScenarioContext) async throws {
        let pane = try s.found(tab.agentPane, "its claude")
        let view = try s.found(
            sequence(first: try s.ui.terminal(of: pane) as NSView, next: \.superview).first { $0 is PaneView },
            "the pane of its claude"
        )
        try await s.step("Type /exit to the claude on the server", within: .seconds(30)) {
            try s.ui.terminal(of: pane).sendText("/exit", submit: true)
        } expect: {
            _ = try s.ui.button("Restart", in: site.window, inside: view)
        }
        try await s.step("Click Restart", within: .seconds(60)) {
            try s.user.press(try s.ui.button("Restart", in: site.window, inside: view))
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let ready = screen.contains("? for shortcuts") || screen.contains("mode on")
            let quiet = !screen.contains("restart to apply")
            try s.check(ready && quiet, "claude at its prompt again", got: s.tail(screen))
        }
    }

    /// Gives the claude on the server ``serverTask`` and waits for its first output.
    private static func giveServerTask(_ site: Site, s: ScenarioContext) async throws {
        let tab = try serverAgentTab(site, s: s)
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Give the claude on the server its task", within: .seconds(60)) {
            try s.ui.terminal(of: pane).sendText(serverTask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "the claude on the server at work", got: "\(tab.status)")
        }
        try await s.step("Wait for its first output", within: .seconds(90)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            // Its answer comes after the task; the notices of its start above it carry the same dot.
            let after = screen.components(separatedBy: "Do not edit anything.").last ?? ""
            let failed = ["API error", "Failed to authenticate"].first { after.contains($0) }
            try s.check(failed == nil, "claude at work on the server", got: "\(failed ?? ""): \(s.tail(screen))")
            let output = after.contains("⏺") || after.contains("●")
            try s.check(output && tab.status == .working, "its output while it works", got: s.tail(screen))
        }
    }

    /// The claude tab of the server's workspace, beside its shell tab.
    private static func serverAgentTab(_ site: Site, s: ScenarioContext) throws -> TabModel {
        let tabs = site.server.place.tabs(for: site.server.workspace)
        return try s.found(tabs.first { $0.agentPane != nil }, "the claude tab on the server")
    }

    /// `url` with its symbolic links resolved, as a process's working folder reads: `/private/tmp`, not `/tmp`.
    private static func realPath(of url: URL) -> URL {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url }
        defer { free(resolved) }
        return URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
    }

    // MARK: - The project

    /// A task of ``backlog``: its title, its label and its Markdown body.
    struct BacklogTask {
        let title: String
        let label: String
        let body: String

        init(_ title: String, _ label: String, _ body: String) {
            self.title = title
            self.label = label
            self.body = body
        }
    }

    /// The project's tasks; the first three go to ``Agent``s, in order.
    static let backlog: [BacklogTask] = [
        BacklogTask(
            "Health check endpoint for the load balancer",
            "feature",
            """
            The load balancer needs a cheap way to tell whether an instance is alive.

            - `GET /health` answers `200` with `{"status": "ok"}`
            - it adds the uptime in seconds and the number of bookmarks
            - no auth, no writes to the store
            """
        ),
        BacklogTask(
            "Reject bookmarks that are not http or https",
            "bug",
            """
            `Store.add` takes anything as a URL, so `javascript:` links end up in the list.

            - only `http://` and `https://` URLs are accepted
            - anything else raises `ValueError`, and the API answers `400`
            - a test in `tests/test_store.py` covers both
            """
        ),
        BacklogTask(
            "Paginate GET /bookmarks",
            "feature",
            """
            `GET /bookmarks` returns every bookmark at once, which gets slow for a large library.

            - `?limit=` (50 by default, 200 at most) and `?offset=`
            - newest first, as now
            - tests for both parameters and for values that are not numbers
            """
        ),
        BacklogTask(
            "Import a Netscape bookmarks file",
            "idea",
            """
            People keep their bookmarks in a browser; an import lets them start with what they have.

            - `POST /import` takes the HTML file a browser exports
            - folders become tags, a URL already there is skipped
            - the answer says how many were added and skipped
            """
        ),
        BacklogTask(
            "Move the store to SQLite",
            "chore",
            """
            Bookmarks live in memory and are gone when the server restarts.

            - keep them in SQLite at `~/.bookmarks/db.sqlite`, or where `BOOKMARKS_DB` says
            - `Store` keeps its methods, so `app.py` does not change
            - the table is made on the first run
            """
        ),
    ]

    /// The user's own home: the pictures show paths under it as `~/…`, as on any Mac.
    static var realHome: URL {
        URL(filePath: NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory(), directoryHint: .isDirectory)
    }
    /// The project, where a user keeps one: `~/Projects/bookmarks`.
    static var projectFolder: URL { realHome.appending(path: "Projects/bookmarks", directoryHint: .isDirectory) }
    /// The Location setting of the run: its workspaces read `~/Projects/.worktrees/bookmarks-…/ws-1`.
    static var worktreesFolder: URL { realHome.appending(path: "Projects/.worktrees", directoryHint: .isDirectory) }
    /// The Scratch folder of the run, set in Settings › Scratch: its claude reads `~/Projects/scratch`.
    static var scratchFolder: URL { realHome.appending(path: "Projects/scratch", directoryHint: .isDirectory) }
    /// The file that marks the run's folders as its own: only a marked folder is ever removed.
    static let marker = ".drakkar-site-shots"

    /// The marker of `folder`: inside `.git` for a project, where git and the tree never show it.
    static func marker(of folder: URL) -> URL {
        let git = folder.appending(path: ".git", directoryHint: .isDirectory)
        let isProject = FileManager.default.fileExists(atPath: git.path(percentEncoded: false))
        let inside = isProject ? git : folder
        return inside.appending(path: marker, directoryHint: .notDirectory)
    }

    /// Removes what an earlier run left in the user's `~/Projects`; a folder without the marker is the user's own.
    private static func clearDemo(s: ScenarioContext) throws {
        for folder in [projectFolder, worktreesFolder, scratchFolder, extensionFolder]
        where FileManager.default.fileExists(atPath: folder.path) {
            try s.check(
                FileManager.default.fileExists(atPath: marker(of: folder).path),
                "\(folder.path(percentEncoded: false)) free or left by an earlier run",
                got: "a folder of the user's own there"
            )
            try FileManager.default.removeItem(at: folder)
        }
    }

    private static func makeProject(s: ScenarioContext) async throws -> URL {
        try clearDemo(s: s)
        let repo = projectFolder
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try await s.disk.git(["init", "-q", "-b", "main"], in: repo)
        try Data().write(to: marker(of: repo))
        try FileManager.default.createDirectory(at: worktreesFolder, withIntermediateDirectories: true)
        try Data().write(to: marker(of: worktreesFolder))
        try FileManager.default.createDirectory(at: scratchFolder, withIntermediateDirectories: true)
        try Data().write(to: marker(of: scratchFolder))
        // A person's name in the Git log rather than the scenarios' own.
        _ = try await s.disk.git(["config", "user.name", "Sam Rivera"], in: repo)
        _ = try await s.disk.git(["config", "user.email", "sam@example.com"], in: repo)
        try await s.disk.commit(
            "Initial bookmarks store",
            writing: ["bookmarks/__init__.py": "", "bookmarks/store.py": SiteSample.store],
            in: repo
        )
        try await s.disk.commit("Add the JSON API", writing: ["bookmarks/app.py": SiteSample.app], in: repo)
        try await s.disk.commit(
            "Test the store",
            writing: ["tests/__init__.py": "", "tests/test_store.py": SiteSample.tests],
            in: repo
        )
        try await s.disk.commit("README with curl examples", writing: ["README.md": SiteSample.readme], in: repo)
        try await s.disk.commit(
            "Test a large library",
            writing: ["tests/test_large.py": SiteSample.largeTest],
            in: repo
        )
        return repo
    }

    /// The agent of main, the stand-in claude: it talks to Drakkar's MCP server for the shots.
    private static func startMainAgent(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> PaneModel
    {
        let newAgentTab = "New \(AgentKind.defaultAgent.name.capitalized) Tab"
        var agent: PaneModel?
        try await s.step("Choose File › \(newAgentTab)", within: .seconds(30)) {
            try s.user.choose("File", newAgentTab, in: window)
        } expect: {
            agent = try s.runningClaude(in: project)
        }
        return try s.found(agent, "the agent pane in main")
    }

    private static func addBacklog(project: ProjectStore, pane: PaneModel, s: ScenarioContext) async throws {
        let store = try s.found(project.rootBacklog, "the backlog of bookmarks")
        for (index, task) in backlog.enumerated().reversed() {
            try await s.step("The agent of main adds “\(task.title)” with backlog_add", within: .seconds(30)) {
                let task: JSONValue = [
                    "title": .string(task.title), "label": .string(task.label), "body": .string(task.body),
                ]
                let arguments = try JSONEncoder().encode(task).lossyUTF8
                try s.ui.terminal(of: pane).sendText("mcp \(BacklogMCPTools.backlogAdd) \(arguments)", submit: true)
            } expect: {
                try s.check(
                    store.tasks.count == backlog.count - index,
                    "\(backlog.count - index) tasks",
                    got: "\(store.tasks.count)"
                )
            }
        }
    }

    /// The agent of main hands the first three tasks out with `create_workspaces`; each workspace runs the real claude
    /// with its prompt.
    private static func handOut(project: ProjectStore, pane: PaneModel, s: ScenarioContext) async throws
        -> [Agent: WorkspaceModel]
    {
        let store = try s.found(project.rootBacklog, "the backlog of bookmarks")
        var found: [Agent: WorkspaceModel] = [:]
        try await s.step("The agent of main hands three tasks out with create_workspaces", within: .seconds(60)) {
            let tasks: [JSONValue] = Agent.allCases.map { agent in
                let number = try? s.found(store.tasks.first { $0.title == backlog[agent.task - 1].title }, "a task")
                return [
                    "task": .string(agent.prompt), "name": .string(agent.name), "type": .string(agent.type),
                    "backlog_task": .number(Double(number?.number ?? agent.task)),
                ]
            }
            let arguments = try JSONEncoder().encode(JSONValue.object(["tasks": .array(tasks)])).lossyUTF8
            try s.ui.terminal(of: pane).sendText(
                "mcp \(DrakkarMCPTools.createWorkspaces) \(arguments)",
                submit: true
            )
        } expect: {
            for agent in Agent.allCases {
                let workspace = try s.found(
                    project.workspaces.first { $0.branch == agent.branch },
                    "a workspace on \(agent.branch)",
                    got: "workspaces: \(project.workspaces.map { $0.branch ?? $0.folderName })"
                )
                _ = try s.found(project.tab(for: workspace), "a tab of \(agent.branch)")
                found[agent] = workspace
            }
        }
        return found
    }

    /// Answers Claude Code's question whether the user trusts the workspace's folder, as the user does in its terminal.
    ///
    /// A new folder asks once; Claude Code keeps the answer in the user's `~/.claude.json`.
    private static func trustFolder(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tab(for: workspace), "the tab of \(agent.name)")
        let pane = try s.found(tab.agentPane, "the agent pane of \(agent.name)")
        try await trustFolder(of: pane, named: agent.name, in: site.window, s: s) { site.project.activate(tab) }
    }

    /// Answers the trust question of the claude in `pane` in `window`, when it asks, once `show` brought it in front.
    static func trustFolder(
        of pane: PaneModel,
        named name: String,
        in window: NSWindow,
        s: ScenarioContext,
        show: @escaping @MainActor () -> Void = {}
    ) async throws {
        let question = "Yes, I trust this folder"
        try await s.step("Wait for \(name)'s claude to start", within: .seconds(60)) {
            show()
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let started = screen.contains(question) || screen.contains("Claude Code v")
            try s.check(started, "claude asking about the folder or at work", got: s.tail(screen))
        }
        guard try s.ui.screen(of: pane).contains(question) else { return }
        try await s.step("Click \(name)'s terminal") {
            window.makeFirstResponder(try s.ui.terminal(of: pane))
        } expect: {
            try s.requireTyping(into: pane, in: window)
        }
        try await s.step("Press ↓ to “\(question)”") {
            try? await Task.sleep(for: .milliseconds(500))
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("❯ " + question), "“\(question)” picked", got: s.tail(screen))
        }
        try await s.step("Press Return") {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(!screen.contains(question), "the question answered", got: s.tail(screen))
        }
    }

    /// Waits until the health agent is done and the validation agent needs the user.
    private static func waitForAgents(_ site: Site, s: ScenarioContext) async throws {
        try await s.step("Wait for the agents: one done, one needing you", within: .seconds(420)) {
        } expect: {
            let statuses = Agent.allCases.map { agent in
                (agent, site.workspaces[agent].flatMap { site.project.tab(for: $0)?.status })
            }
            // The pagination agent is working by then as a rule: its slow suite runs twice. Done is no failure.
            let wanted: [Agent: AgentStatus] = [.health: .done, .validation: .needsYou]
            for (agent, status) in statuses where wanted[agent] != nil {
                try s.check(
                    status == wanted[agent],
                    "\(agent.name) \(wanted[agent].map { "\($0)" } ?? "")",
                    got: statuses.map { "\($0.0.name): \($0.1.map { "\($0)" } ?? "no tab")" }
                        .joined(separator: ", ") + "; \(agent.name) shows " + screen(of: agent, site, s: s)
                )
            }
        }
    }

    /// The last lines in the terminal of `agent`, for a failure message.
    private static func screen(of agent: Agent, _ site: Site, s: ScenarioContext) -> String {
        guard let workspace = site.workspaces[agent], let pane = site.project.tab(for: workspace)?.agentPane,
            let screen = try? s.ui.screen(of: pane)
        else { return "no terminal" }
        return screen.split(separator: "\n", omittingEmptySubsequences: true).suffix(12).joined(separator: " ⏎ ")
    }

    /// Answers Not now to the question whether to start the project's language servers, when it is asked.
    static func dismissLanguageServers(in window: NSWindow, s: ScenarioContext) async throws {
        guard let notNow = try? s.ui.button("Not now", in: window) else { return }
        try await s.step("Press Not now on the language servers' question") {
            try s.user.press(notNow)
        } expect: {
            try s.check((try? s.ui.button("Not now", in: window)) == nil, "the question gone", got: "still asked")
        }
    }

    /// Waits up to half a minute for the user's pointer to leave the window's buttons.
    ///
    /// Over them it colours the buttons in the picture. The pointer is the user's own and never moved.
    private static func waitForPointerAway(from window: NSWindow, s: ScenarioContext) async throws {
        let buttons = { () -> NSRect in
            let frame = window.frame
            return NSRect(x: frame.minX, y: frame.maxY - 44, width: 100, height: 44)
        }
        guard buttons().contains(NSEvent.mouseLocation) else { return }
        let away = await ScenarioWait.until(within: .seconds(30), every: .milliseconds(200)) {
            try s.check(!buttons().contains(NSEvent.mouseLocation), "the pointer off the buttons", got: "over them")
        }
        if away != nil { s.note("The pointer stayed over the window's buttons: they show its hover in the picture") }
    }

    /// Closes the notices in the window with their ×, as the user does: they would cover the picture's corner.
    static func waitForQuiet(_ window: NSWindow, s: ScenarioContext) async throws {
        let shown = {
            s.ui.views(in: window).compactMap { $0 as? NoticeView }.filter { !$0.isHiddenOrHasHiddenAncestor }
        }
        guard !shown().isEmpty else { return }
        try await s.step("Close the notices with their ×") {
            for notice in shown() { try s.user.press(try s.noticeCloseButton(of: notice)) }
        } expect: {
            try s.check(shown().isEmpty, "no notice in the window", got: "\(shown().count)")
        }
    }

    /// The wrapper new agents run: the real claude with the user's own sign-in, as each agent's role allows.
    private static func writeWrapper(claude: String, s: ScenarioContext) throws -> URL {
        let home = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
        let main = ("main", ["--permission-mode", "acceptEdits", "--allowedTools", "Bash"])
        let pairs = Agent.allCases.map { ($0.branch, $0.options) } + [main]
        let roles = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: pairs)).lossyUTF8
        let handedOut = try JSONEncoder().encode(main.1).lossyUTF8
        let settings = try JSONEncoder().encode(englishSettings).lossyUTF8
        let script = """
            #!/usr/bin/python3 -I
            # The real claude for SiteShotsScenario. Claude Code finds the user's sign-in only in their own home;
            # the pictures want its English, whatever language the user set.
            import json, os, subprocess, sys
            os.environ["HOME"] = \(pythonQuoted(home))
            os.environ.pop("ZDOTDIR", None)
            # The server's sign-in is the server's only.
            os.environ.pop(\(pythonQuoted(serverTokenVariable)), None)
            # The login shell's "Last login" line goes before Claude Code draws; never into a headless run's output.
            if sys.stdout.isatty():
                sys.stdout.write("\\033[2J\\033[3J\\033[H")
                sys.stdout.flush()
            args = sys.argv[1:]
            # Without Drakkar's flow plugin: Claude Code would print its reload notice into the picture.
            while "--plugin-dir" in args:
                at = args.index("--plugin-dir")
                del args[at:at + 2]
            if "--settings" in args:
                at = args.index("--settings") + 1
                given = args[at]
                # A file for a tab's agent, the JSON itself for an automation's run.
                if given.lstrip().startswith("{"):
                    settings = json.loads(given)
                else:
                    with open(given) as file:
                        settings = json.load(file)
                settings.update(json.loads(\(pythonQuoted(settings))))
                if given.lstrip().startswith("{"):
                    args[at] = json.dumps(settings)
                else:
                    merged = given + ".site.json"
                    with open(merged, "w") as file:
                        json.dump(settings, file)
                    args[at] = merged
            asked = ["git", "rev-parse", "--abbrev-ref", "HEAD"]
            branch = subprocess.run(asked, capture_output=True, text=True).stdout.strip()
            top = ["git", "rev-parse", "--show-toplevel"]
            folder = os.path.basename(subprocess.run(top, capture_output=True, text=True).stdout.strip())
            # The workspaces the lead of the delegate shot hands out edit without asking, as main does.
            handed_out = json.loads(\(pythonQuoted(handedOut))) if "/" in branch else []
            known = json.loads(\(pythonQuoted(roles)))
            options = known.get(folder + ":" + branch, known.get(branch, handed_out))
            claude = \(pythonQuoted(claude))
            os.execv(claude, [claude, "--model", \(pythonQuoted(model))] + options + args)

            """
        let file = s.root.url.appending(path: "site-claude", directoryHint: .notDirectory)
        try script.write(to: file, atomically: true, encoding: .utf8)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return file
    }

    /// Settings over the user's own for the agents: English answers and session titles, the plain output style, and
    /// no suggested next prompt, whose grey text in the input reads as typed.
    static let englishSettings: [String: JSONValue] = [
        "language": .string("english"), "outputStyle": .string("default"), "promptSuggestionEnabled": .bool(false),
    ]

    /// `text` as a Python string literal.
    private static func pythonQuoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text))?.lossyUTF8 ?? "\"\""
    }

    // MARK: - Shots

    /// Files beside the editor: the tree with its folders open, store.py open.
    private static func showFiles(_ site: Site, s: ScenarioContext) async throws {
        try await s.step("Press ⌘9 to hide the Git log, then ⇧⌘E (Files)") {
            try s.user.press("9", .command, in: site.window)
            try s.user.press("E", .command, in: site.window)
        } expect: {
            try s.check(!site.project.isGitLogOpen, "the Git log hidden", got: "open")
            _ = try s.ui.treeRow("bookmarks/", in: site.window)
        }
        for (folder, file) in [("bookmarks/", "bookmarks/store.py"), ("tests/", "tests/test_app.py")] {
            guard !s.ui.treeRowNames(in: site.window).contains(where: { $0.hasPrefix(file) }) else { continue }
            try await s.step("Click \(folder) in the tree") {
                try s.user.press(try s.ui.treeRow(folder, in: site.window))
            } expect: {
                let names = s.ui.treeRowNames(in: site.window)
                try s.check(
                    names.contains { $0.hasPrefix(file) },
                    "\(file) in the tree",
                    got: names.joined(separator: " | ")
                )
            }
        }
        try await s.step("Click store.py in the tree") {
            // An agent may have changed it too: its row then reads `bookmarks/store.py · modified`.
            try s.user.press(try s.ui.treeRow(startingWith: "bookmarks/store.py", in: site.window))
        } expect: {
            let text = try s.ui.editorText(in: site.window)
            try s.check(text.string.contains("class Store"), "store.py in the editor", got: s.tail(text.string))
        }
        try await dismissLanguageServers(in: site.window, s: s)
    }

    /// The automations of the run: each reads the project and reports to the Inbox.
    static let automations: [(name: String, prompt: String)] = [
        (
            "Nightly code review",
            "Read bookmarks/ and tests/ and report up to three risks you see in the code, most important first, "
                + "each with the file it is in. Keep it short."
        ),
        (
            "README check",
            "Compare README.md with bookmarks/app.py and list what the README misses or gets wrong about the API, "
                + "in at most three bullets."
        ),
    ]

    /// Makes ``automations`` as the form does and runs each now; their reports come to the Inbox.
    private static func startAutomations(s: ScenarioContext) async throws {
        let store = s.app.store.automations
        try await s.prepare("Two automations of bookmarks, run now") {
            for automation in automations {
                let made = Automation(
                    id: UUID(),
                    name: automation.name,
                    projectPath: projectFolder.path(percentEncoded: false),
                    showInInbox: .always,
                    model: model
                )
                _ = try await store.create(made, prompt: automation.prompt)
                await store.refresh()
                try await store.runNow(made.id)
            }
        }
    }

    /// A real claude in a second tab of main, with a small task of its own: main works too.
    private static func startMainClaude(_ site: Site, s: ScenarioContext) async throws {
        let tab = try await openClaudeTabInMain(site, s: s)
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Give main's claude its task", within: .seconds(60)) {
            try s.ui.terminal(of: pane).sendText(mainTask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "main's claude at work", got: "\(tab.status)")
        }
    }

    /// Opens a new tab of the real claude in main, as the user does, and waits for its prompt.
    static func openClaudeTabInMain(_ site: Site, s: ScenarioContext) async throws -> TabModel {
        let project = site.project
        let main = try s.found(project.mainTabs.first, "the tab of main")
        try await s.prepare("The user clicks main in the sidebar") {
            project.showPlace(project)
            project.show(.workspaces)
            project.activate(main)
        }
        var made: TabModel?
        try await s.step("Choose File › New Claude Tab in main", within: .seconds(30)) {
            try s.user.choose("File", "New \(AgentKind.defaultAgent.name.capitalized) Tab", in: site.window)
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(tab !== main && tab.agentPane != nil, "a new claude tab in main", got: "the same tab")
            made = tab
        }
        let tab = try s.found(made, "the new tab")
        let pane = try s.found(tab.agentPane, "its claude")
        try await trustFolder(of: pane, named: "main", in: site.window, s: s) { project.activate(tab) }
        try await s.step("Wait for claude's prompt in main", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let ready = screen.contains("? for shortcuts") || screen.contains("⏵")
            try s.check(ready, "claude at its prompt", got: s.tail(screen))
        }
        return tab
    }

    /// The task of main's claude.
    static let mainTask =
        "Add a CHANGELOG.md with an Unreleased section: the GET /health endpoint and the check that bookmark URLs "
        + "are http or https. Keep it short."

    // MARK: - Scratch

    /// What the user asks the real claude in Scratch: one for the picture, one in the film.
    static let scratchQuestions = [
        "What does HTTP 422 mean, in one sentence?",
        "Give me a one-line jq filter that prints the url of each object in a JSON array.",
    ]

    /// Opens Scratch with ⌘J, as the user does, at the size of every picture, its claude at its prompt.
    private static func openScratch(_ site: Site, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        try await s.step("Press ⌘J (Scratch)", within: .seconds(30)) {
            try s.user.press("j", .command, in: site.window)
        } expect: {
            try s.check(scratch.isShown && site.scratch.isVisible, "the Scratch window on screen", got: "hidden")
            _ = try s.found(scratch.pane, "the Scratch agent")
        }
        try await s.prepare("The user makes Scratch \(Int(size.width))×\(Int(size.height))") {
            site.scratch.setFrame(NSRect(origin: site.scratch.frame.origin, size: size), display: true)
            site.scratch.contentView?.layoutSubtreeIfNeeded()
        }
        let pane = try s.found(scratch.pane, "the Scratch agent")
        try await trustFolder(of: pane, named: "Scratch", in: site.scratch, s: s)
        try await s.step("Wait for claude's prompt in Scratch", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            // Its bar says the mode the Scratch settings give, manual by default, in place of the shortcuts.
            let ready = screen.contains("? for shortcuts") || screen.contains("mode on")
            try s.check(ready, "claude at its prompt", got: s.tail(screen))
        }
    }

    /// Types `question` to the claude in Scratch, as the user does, and waits for its answer.
    private static func askInScratch(_ question: String, _ site: Site, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        let pane = try s.found(scratch.pane, "the Scratch agent")
        try await s.step("Type “\(question)” in Scratch and press Return", within: .seconds(30)) {
            let terminal = try s.ui.terminal(of: pane)
            for character in question {
                terminal.sendText(String(character))
                try? await Task.sleep(for: .milliseconds(35))
            }
            terminal.sendText("", submit: true)
        } expect: {
            try s.check(scratch.status == .working, "Scratch's claude at work", got: "\(scratch.status)")
        }
        try await s.step("Wait for the answer in Scratch", within: .seconds(120)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(
                scratch.status == .done || scratch.status == .idle,
                "Scratch's claude answered",
                got: "\(scratch.status): \(s.tail(screen))"
            )
        }
    }

    /// Splits the tab of `agent` with a shell on the right, as the user does with ⌘D, or below it with ⇧⌘D.
    static func splitWithShell(of agent: Agent, below: Bool = false, _ site: Site, s: ScenarioContext) async throws {
        try await showTab(of: agent, site, s: s)
        let tab = try s.found(site.project.activeTab, "the tab of \(agent.name)")
        try await s.step(below ? "Press ⇧⌘D (Split Down…)" : "Press ⌘D (Split Right…)") {
            try s.user.press("d", below ? [.command, .shift] : .command, in: site.window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: site.window)
        }
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: site.window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(tab.orderedPanes.count, 2, "the panes of the tab")
            let shell = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "the shell")
            // The pool says .prompt for a pane with no terminal yet: the shell's prompt on its screen says it started.
            let screen = try s.ui.screen(of: shell)
            try s.check(screen.contains("%"), "the shell at its prompt", got: "still starting: \(s.tail(screen))")
            try s.check(
                s.app.pool.foregroundOfFocusedPane(in: site.project) == .prompt,
                "the shell at its prompt",
                got: "a program in front"
            )
        }
    }

    /// The tests of the store, one line each: what the shell beside an agent runs.
    static let testCommand = "python3 -m unittest tests.test_store -v"

    /// Runs ``testCommand`` in the shell beside `agent` and waits for its verdict, so the picture shows the run.
    private static func runTests(beside agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tab(for: workspace), "the tab of \(agent.name)")
        let shell = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "the shell of \(agent.name)")
        try await typeInShell(of: agent, testCommand, site, s: s)
        try await s.step("Wait for the tests in the shell of \(agent.name)", within: .seconds(30)) {
        } expect: {
            let screen = try s.ui.screen(of: shell)
            let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let verdict = lines.contains("OK") || lines.contains { $0.hasPrefix("FAILED (") }
            try s.check(screen.contains("Ran ") && verdict, "the tests run", got: s.tail(screen))
        }
    }

    /// Types `line` into the shell beside `agent`, as the user does, and runs it.
    private static func typeInShell(of agent: Agent, _ line: String, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tab(for: workspace), "the tab of \(agent.name)")
        let shell = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "the shell of \(agent.name)")
        let terminal = try s.ui.terminal(of: shell)
        for character in line {
            terminal.sendText(String(character))
            try await pause(0.03)
        }
        terminal.sendText("", submit: true)
    }

    /// Answers Yes to the edit `agent` asks for, with Return in its terminal, as the user does.
    static func allowEdit(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let pane = try s.found(site.project.tab(for: workspace)?.agentPane, "the agent pane of \(agent.name)")
        try await s.step("Press Return in \(agent.name)'s terminal: Yes") {
            site.window.makeFirstResponder(try s.ui.terminal(of: pane))
            try? await Task.sleep(for: .milliseconds(200))
            s.user.pressInFocus("\r", [], in: site.window)
        } expect: {
            // It may ask about its next edit at once: the film shows that.
            _ = try s.ui.screen(of: pane)
        }
    }

    /// The ✎ of the task's card beside the Backlog list: an icon, named only for VoiceOver.
    private static func cardEditButton(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { $0.accessibilityLabel() == "Edit" && !$0.isHiddenOrHasHiddenAncestor },
            "the ✎ of the task's card"
        )
    }

    /// The editor of the task's description, once ✎ is pressed: the text with the task's bullets.
    private static func descriptionEditor(in window: NSWindow, s: ScenarioContext) throws -> NSTextView {
        let editors = s.ui.views(in: window).compactMap { $0 as? NSTextView }
            .filter { $0.isEditable && !$0.isFieldEditor && !$0.isHiddenOrHasHiddenAncestor }
        return try s.found(
            editors.first { $0.string.contains("- ") },
            "the description in the card's editor",
            got: editors.map(\.string).joined(separator: " | ")
        )
    }

    /// Shows the Workspaces mode with the tab of the workspace of `agent` in front.
    static func showTab(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tab(for: workspace), "the tab of \(agent.name)")
        try await s.prepare("The user clicks \(agent.name) in the sidebar") {
            site.project.showPlace(site.project)
            site.project.show(.workspaces)
            site.project.activate(tab)
        }
        try await s.step("Look at \(agent.name)") {
        } expect: {
            try s.check(site.project.activeTab === tab, "\(agent.name) in front", got: "another tab")
        }
    }

    /// Review of the health agent's change in app.py.
    static func showReview(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await showTab(of: .health, site, s: s)
        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(site.project.mode == .review, "the Review mode", got: "\(site.project.mode)")
            _ = try s.ui.changedFileRow("bookmarks/app.py", in: window)
        }
        try await dismissLanguageServers(in: window, s: s)
        try await s.step("Click bookmarks/app.py in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow("bookmarks/app.py", in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.kind == .added }, "added lines in the diff", got: "none")
        }
        // The question about the language servers comes once the file shows.
        try await Task.sleep(for: .seconds(2))
        try await dismissLanguageServers(in: window, s: s)
    }

    /// Writes ``note`` on the line of the health answer's status, as a user types it.
    private static func writeNote(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Click the line number of the first added line") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try ReviewWideLineScenario.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try firstAdded(in: diff)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            try s.check(
                window.firstResponder is NSTextView,
                "the note editor taking the keyboard",
                got: s.ui.focus(in: window)
            )
        }
        try await s.step("Type the note and press Save") {
            for character in note {
                s.user.type(String(character), in: window)
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .milliseconds(400))
            try s.user.press(try s.ui.button("Save", in: window))
        } expect: {
            let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
            try s.check(
                review.notes.contains { $0.note.text.hasPrefix("Return the app") },
                "the note saved",
                got: review.notes.map(\.note.text).joined(separator: " | ")
            )
        }
    }

    /// The middle of the first added row, in the diff's document.
    private static func firstAdded(in diff: DiffView) throws(ScenarioCheckFailure) -> CGFloat {
        let added = diff.rows.indices.filter { diff.rows[$0].line?.kind == .added }
        let status = added.first { diff.rows[$0].line?.text.contains("\"status\"") == true }
        guard let index = status ?? added.first else {
            throw ScenarioCheckFailure(expected: "an added row", actual: "none")
        }
        let metrics = DiffMetrics()
        let above = diff.rows[..<index].reduce(metrics.topPadding) { y, row in
            if case .fold = row { return y + metrics.foldHeight }
            return y + metrics.rowHeight
        }
        return above + metrics.rowHeight / 2
    }

    // MARK: - Sessions

    /// The agents' session folders in the user's `~/.claude/projects`.
    ///
    /// The real claude writes there, under the user's own home. Only folders whose sessions ran in the demo's folders.
    private static func ownSessionFolders(s: ScenarioContext, also more: [URL] = []) throws -> [URL] {
        let home = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
        let projects = URL(filePath: home).appending(path: ".claude/projects", directoryHint: .isDirectory)
        let roots = ([projectFolder, worktreesFolder, scratchFolder] + more).map { folder in
            let path = folder.path(percentEncoded: false)
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { folder in
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.contains { file in
                guard file.pathExtension == "jsonl", let handle = try? FileHandle(forReadingFrom: file) else {
                    return false
                }
                defer { try? handle.close() }
                let head = ((try? handle.read(upToCount: 16384)) ?? Data()).lossyUTF8
                return roots.contains { head.contains("\"cwd\":\"\($0)/") || head.contains("\"cwd\":\"\($0)\"") }
            }
        }
    }

    /// From the Sessions list, selects the session of `agent` with ↓, opens its transcript and scrolls down it.
    ///
    /// The session still runs in its tab, where ↵ would go: → opens the transcript of any session.
    private static func readSession(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let title = try sessionTitle(of: agent, site, s: s)
        let selected = {
            (try? s.ui.drawnRow(title, inListLabeled: "Sessions", in: site.window))?.object
                .isAccessibilitySelected?() == true
        }
        try await pause(1.2)
        // The list redraws its selection a moment after the key: read only after the pause, or one ↓ too many.
        for _ in 0..<8 where !selected() {
            s.user.pressInFocus(String(Arrow.down), [], in: site.window)
            try await pause(1.2)
        }
        try s.check(selected(), "the row “\(title)” selected", got: "\(s.ui.focus(in: site.window))")
        try await s.step("Press → to read “\(title)”") {
            s.user.pressInFocus(String(Arrow.right), [], in: site.window)
        } expect: {
            _ = try s.ui.label(title, in: site.window)
            try s.check(s.ui.transcript(in: site.window) != nil, "the transcript", got: s.ui.summary(of: site.window))
        }
        try await pause(1.5)
        let transcript = try s.found(s.ui.transcript(in: site.window), "the transcript")
        for _ in 0..<scrollTicks {
            try s.user.scrollWheel(over: transcript, lines: -1)
            try await pause(0.1)
        }
        try await pause(1.5)
    }

    /// Wheel ticks down the transcript in the film of the sessions.
    private static let scrollTicks = 12

    /// Scrolls the open transcript back up to its prompt with the wheel.
    private static func scrollTranscriptToTop(_ site: Site, s: ScenarioContext) async throws {
        let transcript = try s.found(s.ui.transcript(in: site.window), "the transcript")
        let scroll = UIProbe.subtree(transcript).compactMap { $0 as? NSScrollView }.first
        let clip = try s.found(scroll?.contentView, "the transcript's scroll view")
        try await s.step("Scroll the transcript up to its prompt") {
            try s.user.scrollWheel(over: transcript, lines: Int32(scrollTicks * 4))
        } expect: {
            try s.check(clip.bounds.minY <= 0, "the transcript at its top", got: "at \(clip.bounds.minY)")
        }
        try await pause(1)
    }

    /// The title the Sessions list gives the session in the tab of `agent`, read as Drakkar reads it.
    private static func sessionTitle(of agent: Agent, _ site: Site, s: ScenarioContext) throws -> String {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let id = try s.found(site.project.tab(for: workspace)?.agentPane?.sessionID, "the session of \(agent.name)")
        let projects = s.root.home.appending(path: "claude/projects", directoryHint: .isDirectory)
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        let file = try s.found(
            folders.map { $0.appending(path: "\(id).jsonl") }
                .first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) },
            "the transcript of \(agent.name) in the scenario's home"
        )
        let summary = SessionSummaryReader.summary(
            head: try Data(contentsOf: file),
            tail: nil,
            messageCount: 0,
            transcript: file,
            modifiedAt: .now
        )
        return try s.found(summary?.title, "the title of \(agent.name)'s session")
    }

    /// Copies the agents' sessions to the scenario's `~/.claude`, where Drakkar reads them.
    static func copySessions(s: ScenarioContext) async throws {
        try await s.prepare("Drakkar reads the agents' sessions from the scenario's home") {
            let target = s.root.home.appending(path: "claude/projects", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let folders = try ownSessionFolders(s: s)
            try s.check(!folders.isEmpty, "the agents' sessions in ~/.claude/projects", got: "none")
            for folder in folders {
                let copy = target.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: folder, to: copy)
            }
        }
    }
}

/// The files of the demo project bookmarks; the promo film's (``PromoScenario``) too.
enum SiteSample {
    static let store = """
        \"\"\"Bookmarks kept in memory, newest first.\"\"\"
        from dataclasses import dataclass, field
        from datetime import datetime, timezone
        from itertools import count

        _ids = count(1)


        @dataclass
        class Bookmark:
            url: str
            title: str = ""
            id: int = field(default_factory=lambda: next(_ids))
            created: datetime = field(default_factory=lambda: datetime.now(timezone.utc))

            def to_dict(self) -> dict:
                return {
                    "id": self.id,
                    "url": self.url,
                    "title": self.title,
                    "created": self.created.isoformat(),
                }


        class Store:
            def __init__(self) -> None:
                self._items: list[Bookmark] = []

            def add(self, url: str, title: str = "") -> Bookmark:
                bookmark = Bookmark(url=url, title=title)
                self._items.insert(0, bookmark)
                return bookmark

            def all(self) -> list[Bookmark]:
                return list(self._items)

            def remove(self, bookmark_id: int) -> bool:
                before = len(self._items)
                self._items = [b for b in self._items if b.id != bookmark_id]
                return len(self._items) != before

        """

    static let app = """
        \"\"\"A small JSON API for bookmarks, on the standard library only.\"\"\"
        import json
        from http.server import BaseHTTPRequestHandler, HTTPServer

        from bookmarks.store import Store

        store = Store()


        class Handler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                if self.path == "/bookmarks":
                    self.reply(200, [b.to_dict() for b in store.all()])
                else:
                    self.reply(404, {"error": "not found"})

            def do_POST(self) -> None:
                if self.path != "/bookmarks":
                    self.reply(404, {"error": "not found"})
                    return
                length = int(self.headers.get("Content-Length", 0))
                data = json.loads(self.rfile.read(length) or b"{}")
                try:
                    bookmark = store.add(data["url"], data.get("title", ""))
                except (KeyError, ValueError) as error:
                    self.reply(400, {"error": str(error)})
                    return
                self.reply(201, bookmark.to_dict())

            def reply(self, status: int, body: object) -> None:
                payload = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)


        def main(port: int = 8000) -> None:
            HTTPServer(("127.0.0.1", port), Handler).serve_forever()


        if __name__ == "__main__":
            main()

        """

    static let tests = """
        import unittest

        from bookmarks.store import Store


        class StoreTest(unittest.TestCase):
            def test_newest_first(self) -> None:
                store = Store()
                store.add("https://example.com/a")
                store.add("https://example.com/b")
                self.assertEqual([b.url for b in store.all()], ["https://example.com/b", "https://example.com/a"])

            def test_remove(self) -> None:
                store = Store()
                bookmark = store.add("https://example.com")
                self.assertTrue(store.remove(bookmark.id))
                self.assertFalse(store.remove(bookmark.id))


        if __name__ == "__main__":
            unittest.main()

        """

    static let largeTest = """
        import unittest

        from bookmarks.store import Store


        class LargeLibraryTest(unittest.TestCase):
            def test_a_large_library(self) -> None:
                store = Store()
                for n in range(800_000):
                    store.add(f"https://example.com/{n}", f"Page {n}")
                self.assertEqual(len(store.all()), 800_000)


        if __name__ == "__main__":
            unittest.main()

        """

    static let readme = """
        # bookmarks

        A small JSON API for bookmarks, on the Python standard library only.

        ```sh
        python3 -m bookmarks.app
        curl -X POST localhost:8000/bookmarks -d '{"url": "https://example.com", "title": "Example"}'
        curl localhost:8000/bookmarks
        ```

        Tests: `python3 -m unittest`.

        """
}
#endif
