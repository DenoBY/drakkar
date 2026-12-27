#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Pictures of the live app for the website and the docs, with Claude Code at work.
///
/// A tool, not a check (``Scenarios/tools``): `Scripts/site_shots.sh <folder>` runs it before a release and writes
/// each picture as `<id>.png` there. The project is ``project``, a small JSON API in Python; the agent of main is the
/// stand-in claude, which adds ``backlog`` with `backlog_add` and hands three of the tasks to workspaces of their own
/// with `create_workspaces`. Every claude after it is ``ReplayClaude`` with `Scripts/replay/site.py`, a scripted session
/// as clean and as short in every take: one may only edit and ends done, one asks before each edit and waits for the
/// user, one runs a slow test suite and is still working. The one that asks is a Codex, `Scripts/replay-codex.py`, so
/// the pictures show both agents. Every picture is of the window at ``size``.
///
/// After them, the user's connections in Settings, a claude in main that hands two tasks out with `create_workspaces`
/// and is woken with their reports, and the notices of agents that need the user or finished.
///
/// The project also has a place on the run's Docker server (``ScenarioServer``, `dev-1`): the first launch connects
/// the server, the second gives it the replayed claude in place of Claude Code's install and makes everything else.
/// There main serves the API in a shell, and the workspace ``serverWorkspace`` has a claude that commits its work in the
/// film of the workspaces.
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
        /// True when the window must be uncovered for its picture and its film: a Markdown text draws nothing covered.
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
        /// The steps once the shot is taken that take away what it left and later shots must not show, such as an
        /// Inbox item its film brought; `nil` for none.
        private(set) var tidyUp: (@MainActor (Site, ScenarioContext) async throws -> Void)?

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
            tidyUp = nil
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

        /// This shot, `steps` run once its picture and its film are taken.
        func tidyingUp(_ steps: @escaping @MainActor (Site, ScenarioContext) async throws -> Void) -> Shot {
            var shot = self
            shot.tidyUp = steps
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

    /// The three agents and what each is made to do.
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

        var kind: AgentKind { self == .validation ? .codex : .claude }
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
    }

    /// The commit of pagination's claude, on a branch beside main in the Git log.
    static let paginationCommit = "Paginate GET /bookmarks"

    /// The button of the Git log's toolbar that shows or hides the branches, by what a press does.
    static func gitTreeToggle(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let button = s.ui.views(in: window).first { $0.accessibilityLabel() == name && UIProbe.isOnScreen($0) }
        return try s.found(button, "the button \(name)")
    }

    /// Clicks the commit `subject` in the Git log and waits for its file `path` on the right.
    static func selectCommit(_ subject: String, showing path: String, _ site: Site, s: ScenarioContext) async throws {
        try await s.step("Click the commit “\(subject)”") {
            try s.user.press(try s.ui.drawnRow(subject, inListLabeled: "Commits", in: site.window))
        } expect: {
            _ = try commitFileRow(path, site, s: s)
        }
    }

    /// The row of `path` in the files of the commit selected in the Git log.
    static func commitFileRow(_ path: String, _ site: Site, s: ScenarioContext) throws -> AccessibleElement {
        try GitLogDetailsScenario.logFileRow(path, in: site.window, s: s)
    }

    /// The window of every picture, in points.
    static let size = NSSize(width: 1320, height: 860)
    /// The model the automations name.
    static let model = "sonnet"
    /// The notes in Review before its film, each on the line with its words: questions, which the agent answers
    /// without changing the code later pictures show.
    static let savedNotes: [ReviewLineNote] = [
        ReviewLineNote(
            file: "bookmarks/app.py",
            line: 9,
            on: "started = time.monotonic()",
            text: "Why monotonic() and not time.time()?"
        ),
        ReviewLineNote(
            file: "bookmarks/app.py",
            line: 18,
            on: "\"status\": \"ok\"",
            text: "Should this return the app's version too, for the deploy check?"
        ),
        ReviewLineNote(
            file: "bookmarks/store.py",
            line: 38,
            on: "return len(self._items)",
            text: "Can this race with add() when two requests come at once?"
        ),
    ]
    /// The file the film of Review goes to from the one in its picture, the third of the agent's, to write ``note``.
    static let reviewedFile = "tests/test_store.py"
    /// The note the film of Review writes and sends with ``savedNotes``.
    static let note = ReviewLineNote(
        file: reviewedFile,
        line: 23,
        on: "self.assertEqual(store.count(), 2)",
        text: "Does an empty Store() count 0? No test checks it."
    )

    /// A note of Review: the agent's file, the number of its line there, a piece of that line and the note.
    struct ReviewLineNote {
        let file: String
        let line: Int
        let on: String
        let text: String
    }

    /// The pictures, in the order they are taken.
    static let shots: [Shot] = [
        Shot(id: "workspaces", seconds: 5) { site, s in
            try await showTab(of: .validation, site, s: s)
            try await waitForMainTitle(s: s)
            try await waitForQuestion(of: .validation, site, s: s)
        } play: { _, _ in
            try await pause(4.5)
        },
        // The workspaces on the left, app.py's diff with its notes in the preview tab, Changes on the right.
        Shot(id: "review", seconds: 18) { site, s in
            try await showReview(site, s: s)
            try await openUnversioned(site, s: s)
            for saved in savedNotes { try await writeNote(saved, site, s: s) }
            try await showChangedFile("bookmarks/app.py", site, s: s)
        } play: { site, s in
            try await pause(1)
            try await showChangedFile(reviewedFile, site, s: s)
            try await pause(0.8)
            try await writeNote(note, site, s: s)
            try await pause(1)
            try await sendNotes(site, s: s)
            try await pause(3)
        }
        .filmUntilPlayEnds(),
        // Here rather than in the docs' stills: the shots after it change what the agent's terminal shows. The Changes
        // panel stands beside the terminal, as Send leaves it.
        Shot.still("review-sent") { site, s in
            try await waitForNotesAnswered(site, s: s)
        },
        Shot(id: "sessions", seconds: 14) { site, s in
            try await s.prepare("The user clicks bookmarks of this Mac in the sidebar") {
                site.project.showPlace(site.project)
            }
            try await s.step("Press ⌘2 (Sessions)", within: .seconds(30)) {
                try s.user.press("2", .command, in: site.window)
            } expect: {
                try s.check(
                    site.project.viewState.mode == .sessions,
                    "the Sessions mode",
                    got: "\(site.project.viewState.mode)"
                )
                let count = s.ui.views(in: site.window).compactMap { ($0 as? NSTextField)?.stringValue }
                    .first { $0.hasSuffix(" live") && $0.contains(" sessions · ") }
                try s.check(count != nil, "the sessions listed", got: "no count under the list")
            }
            // Another session selected: the film's click on health-endpoint's moves the selection.
            try await selectSession(of: .pagination, site, s: s)
        } play: { site, s in
            try await readSession(of: .health, site, s: s)
        }
        .filmUntilPlayEnds()
        .pictureAfterFilm { _, _ in },
        Shot(id: "git-log", seconds: 11) { site, s in
            // The log has the width, and the commit's file opens in a new preview tab.
            try await closeReview(site.project, in: site.window, s: s)
            try await showTab(of: .health, site, s: s)
            try await s.prepare("The Git log shows its branches, as it does at first") {
                s.app.store.panels.hideGitTree(false)
            }
            // As Review's shot leaves it: the question would come in the film once a file shows.
            try await s.prepare("The user answered Not now to the language servers' question") {
                site.project.postponeLanguageServers()
            }
            try await s.step("Press ⌘9 (Git Log)") {
                try s.user.press("9", .command, in: site.window)
            } expect: {
                _ = try s.ui.drawnRow(paginationCommit, inListLabeled: "Commits", in: site.window)
                _ = try gitTreeToggle("Hide branches", in: site.window, s: s)
            }
            // The status bar shows the terminal's new size for a second after the log takes its room.
            try await pause(2)
        } play: { site, s in
            // The log opens on HEAD, Add a CHANGELOG: a click there would change nothing.
            try await pause(0.4)
            try await selectCommit(paginationCommit, showing: "bookmarks/app.py", site, s: s)
            try await pause(1.5)
            try await selectCommit("README with curl examples", showing: "README.md", site, s: s)
            try await pause(1.5)
            try await s.step("Click Hide branches") {
                try s.user.press(try gitTreeToggle("Hide branches", in: site.window, s: s))
            } expect: {
                _ = try gitTreeToggle("Show branches", in: site.window, s: s)
            }
            try await pause(1.5)
            try await selectCommit(paginationCommit, showing: "bookmarks/app.py", site, s: s)
            try await pause(1.3)
            try await s.step("Click bookmarks/app.py in the commit's files", within: .seconds(30)) {
                try s.user.press(try commitFileRow("bookmarks/app.py", site, s: s))
            } expect: {
                try ScenarioCheckFailure.requireEqual(site.project.viewState.mode, .workspaces, "the mode")
                let file = try s.found(site.project.activeTab?.commitFile, "the tab of the commit's file")
                try ScenarioCheckFailure.requireEqual(file.subject, paginationCommit, "the commit")
                try ScenarioCheckFailure.requireEqual(file.path, "bookmarks/app.py", "the file shown")
                let diff = try s.found(
                    s.ui.views(in: site.window).compactMap { $0 as? DiffView }.first(where: UIProbe.isOnScreen),
                    "the diff on screen"
                )
                try s.check(diff.rows.contains { $0.line?.kind == .added }, "added lines in the diff", got: "none")
            }
            try await pause(2.5)
        }
        .filmUntilPlayEnds()
        .pictureAfterFilm { _, _ in },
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
        Shot(id: "backlog", seconds: 15) { site, s in
            try await s.prepare("The user clicks bookmarks of this Mac in the sidebar") {
                site.project.showPlace(site.project)
            }
            try await s.step("Press ⌘3 (Backlog)") {
                try s.user.press("3", .command, in: site.window)
            } expect: {
                try s.check(
                    site.project.viewState.mode == .backlog,
                    "the Backlog mode",
                    got: "\(site.project.viewState.mode)"
                )
                _ = try s.ui.label(backlog[0].title, in: site.window)
                try s.check(
                    (try? s.ui.label("Add a description", in: site.window)) == nil,
                    "the selected task's description in its card",
                    got: "Add a description"
                )
                _ = try cardEditButton(in: site.window, s: s)
            }
            try await waitForPointerAway(from: site.window, s: s)
            try await pause(1.5)
            await s.shot("backlog-card", of: site.window)
        } play: { site, s in
            try await pause(1)
            try await addToDescription(newBullet, site, s: s)
            try await pause(1)
            try await addTask(newTask, site, s: s)
            try await pause(1.5)
        }
        .filmUntilPlayEnds()
        .pictureAfterFilm { _, _ in }
        .uncoveredForPicture(),
        Shot(id: "inbox", seconds: 7) { site, s in
            try await showMorningInbox(site, s: s)
        } play: { site, s in
            try await readTestFlakes(site, s: s)
            try await answerReadmeQuestion(site, s: s)
            try await pause(1.4)
            try await waitForReadmeAgent(s: s)
        }
        // The poster, `inbox-start.png`, is the window as the film starts.
        .filmFrom { _, _ in }
        .uncoveredForPicture()
        .tidyingUp { site, s in
            try await archiveReadmeResult(site, s: s)
        },
        Shot(id: "servers", seconds: 20) { site, s in
            try await giveServerTask(site, s: s)
            try await serveAPIInMain(site, s: s)
            try await showInWindow([.needsYou], s: s)
        } play: { site, s in
            try await pause(3)
            try await showWorkspace(of: .validation, site, s: s)
            try await pause(2)
            try await allowEdit(of: .validation, site, s: s)
            try await pause(3.5)
            try await letServerAgentGoOn(s: s)
            try await showServerWorkspace(site, s: s)
            try await waitForAskNotice(of: .validation, site, s: s)
            try await waitForServerCommit(site, s: s)
            try await pause(2.5)
        }
        .filmUntilPlayEnds()
        .pictureAfterFilm { _, s in
            stopClient()
            try await showInWindow([], s: s)
        },
        Shot(id: "scratch", seconds: 14, in: \.scratch) { site, s in
            try await openScratch(site, s: s)
            try await openShellBesideScratchAgent(site, s: s)
            try await askInScratch(scratchHistory, site, s: s)
        } play: { site, s in
            try await pause(1)
            try await askInScratch(scratchQuestion, site, s: s)
            try await pause(2)
        }
        .filmUntilPlayEnds(),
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
    /// The picture of the setup's Requirements as the server is connected, cut to its card: the first launch's too.
    static let requirementsId = "server-requirements"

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
        covers: ScenarioPaths(
            "Scripts/site_shots.sh",
            "Scripts/replay-claude.py",
            "Scripts/replay-codex.py",
            "Scripts/replay/site.py",
            "Sources/Drakkar/Debug/Scenarios/DemoFolders.swift",
            "Sources/Drakkar/Debug/Scenarios/ReplayClaude.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+Ask.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+Docs.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+DocsPages.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+Features.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+Inbox.swift",
            "Sources/Drakkar/Debug/Scenarios/SiteShotsScenario+Welcome.swift",
        ),
        summary: "Pictures and films for the website and the docs: two Claude Code agents and a Codex in workspaces, "
            + "Review with notes sent to the agent, Sessions, the Git log, Files, the Backlog, the Inbox, a server, "
            + "Scratch, Settings › Connections, a claude handing work out with create_workspaces and the notices of "
            + "agents, each as "
            + "<id>.png and <id>.mp4; then stills for the docs: Welcome's first run and list, the history under the "
            + "bell, the Sessions list, Find in files, Commit, Merge, a report in the Inbox, pages of Settings, Workspace "
            + "settings, agents' copies, find in a terminal, the status bar, a connection's sign-in, and a film and a still of Ask about "
            + "code beside a diff, under Changes "
            + "(Scripts/site_shots.sh)",
        launches: 2,
        needsServer: true,
        looksOfficial: true,
        usesStandInBrowser: true,
        otherAgents: [.codex],
        timeLimit: .seconds(1800)
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        try await s.prepare("Every shot in SITE_SHOTS_ONLY is one of the run's") {
            let known = Set(allShots.map(\.id)).union(welcomeIds).union([requirementsId])
            let unknown = only.subtracting(known).sorted()
            try s.check(unknown.isEmpty, "known shots", got: unknown.joined(separator: ", "))
        }
        guard s.launch > 1 else {
            // With both agents Welcome and the server's setup speak of two; their pictures are of Claude Code alone.
            try await s.prepare("Codex is not on this Mac yet") {
                var settings = s.app.store.settings
                settings.agentPaths[.codex] = s.root.url.appending(path: "no-codex").path(percentEncoded: false)
                await s.app.store.appSettings.save(settings)
                await s.app.store.agentPrograms.refresh(.start)
            }
            if !welcomeIds.filter(takes).isEmpty { try await welcomeShots(s: s) }
            // Before its host starts: the host tells the shell of its user once, as it starts.
            try await s.prepare("The admin of \(server.name) installs zsh and makes it the user's shell") {
                try await server.addPackages(["zsh"])
                try await server.useLoginShell("/bin/zsh")
            }
            try await ServerConnectScenario.connect(server, s: s) { welcome in
                guard takes(requirementsId) else { return }
                let card = s.ui.views(in: welcome).first { $0.accessibilityIdentifier() == MachineCard.identifier }
                let found = try s.found(card, "the card of the setup")
                await cutPicture(requirementsId, of: welcome, to: found.convert(found.bounds, to: nil), s: s)
            }
            return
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
        // Else the tab in front counts as unseen: a turn that ends there rings, as for a user away from Drakkar.
        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            AgentStatusScenario.look(at: project, s: s)
        }
        let onServer = try await addServerPlace(server, folder: serverFolder, repo: repo, project: project, s: s)
        // After the server's workspace: the Location is one for every machine, and the server has no ~/Projects.
        try await s.prepare("The shells of the run: the promo's zsh prompt, no login line") {
            try PromoScenario.shellStartup.write(
                to: s.root.home.appending(path: ".zshrc"),
                atomically: true,
                encoding: .utf8
            )
        }
        try await s.prepare(
            "Settings: workspaces in ~/Projects/.worktrees, Scratch in ~/Projects/scratch, no notices in the window"
        ) {
            project.showPlace(project)
            var settings = s.app.store.settings
            settings.worktreesFolder = worktreesFolder.path(percentEncoded: false)
            settings.scratch.folder = scratchFolder.path(percentEncoded: false)
            // Notices go to the history: a stack in the corner would cover the pictures.
            for category in NoticeCategory.allCases { settings.notifications[category].inWindow = false }
            await s.app.store.appSettings.save(settings)
        }
        let main = try await startMainAgent(project: project, window: window, s: s)
        try await addBacklog(project: project, pane: main, s: s)
        try await s.prepare("New agents run the replayed claude and Codex") {
            let config = s.root.home.appending(path: "claude", directoryHint: .isDirectory).path(percentEncoded: false)
            let replay = try ReplayClaude.program(turns: "site", variables: ["CLAUDE_CONFIG_DIR": config], s: s)
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = replay
            settings.agentPaths[.codex] = try ReplayClaude.codexProgram(turns: "site", s: s)
            await s.app.store.appSettings.save(settings)
            await s.app.store.agentPrograms.refresh(.start)
        }
        try await s.step("Wait for the look at the programs", within: .seconds(30)) {
        } expect: {
            for kind in Set(Agent.allCases.map(\.kind)) {
                try s.check(s.app.store.agentPrograms.isInstalled(kind), "\(kind.displayName) found", got: "not found")
            }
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
        try await fillServer(site, s: s)
        for shot in allShots where takes(shot.id) {
            if shot.uncovered {
                try await ScenarioWindowLevels.uncovered(window) { try await take(shot, site, s: s) }
            } else {
                try await take(shot, site, s: s)
            }
            try await shot.tidyUp?(site, s)
        }
        try await stopProxy(s: s)
        stopClient()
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
        if shot.uncovered { try await waitForWindowOnScreen(window, s: s) }
        try await s.record(shot.id, of: window, seconds: shot.seconds, endsWithActions: shot.endsWithPlay) {
            try await shot.play(site, s)
        }
        if let afterFilm = shot.afterFilm {
            try await afterFilm(site, s)
            if !shot.keepsNotices { try await waitForQuiet(window, s: s) }
            await s.shot(shot.id, of: window)
        }
    }

    /// Waits until macOS counts `window` as on screen: while it is covered, WebKit takes its pages for hidden and
    /// drops what they drew, and a film shows a Markdown text as a dark band.
    private static func waitForWindowOnScreen(_ window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Wait for the window on screen, uncovered", within: .seconds(30)) {
        } expect: {
            let why = window.isOnActiveSpace ? "covered" : "on another Space: an app is in full screen"
            try s.check(window.occlusionState.contains(.visible), "the window on screen", got: why)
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
            _ = try await HostPlaces(client: client).open(store.knownProjects.projectId(ofProjectAt: repo), at: folder)
            store.knownProjects.addPlace(
                ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory)),
                toProjectAt: repo
            )
        }
        var place: ProjectStore?
        try await s.step("Look at the place on \(server.name)", within: .seconds(30)) {
        } expect: {
            let found = try s.found(project.places.stores.first, "the place on \(server.name)")
            try s.check(found.main.branch == "main", "main read on \(server.name)", got: found.mainName)
            place = found
        }
        let onServer = try s.found(place, "the place on \(server.name)")
        try await s.prepare("A claude workspace \(serverWorkspace) on \(server.name)") {
            project.showPlace(onServer)
            await onServer.creations.newWorkspace(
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

    /// What the server needs for the hooks of its claude (curl) and for the claude and the project (python3).
    static let serverPackages = ["curl", "python3"]
    /// The task the user gives the claude on the server: small, ending in a commit.
    static let serverTask =
        "Add a SQLite store in bookmarks/sqlite_store.py with the methods of Store and a test, and commit it."

    /// Gives the server what Set up server gives it, with the replayed claude in place of Claude Code's install, and its
    /// user's zsh the prompt of the Mac's shells.
    private static func setUpClaude(on server: ScenarioServer, s: ScenarioContext) async throws {
        let client = try s.found(s.app.store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        let claude = HostAgentSetupClient(client: client, kind: .claude)
        try await s.prepare("The admin of \(server.name) installs \(serverPackages.joined(separator: " and "))") {
            try await server.addPackages(serverPackages)
            let startup = Data((PromoScenario.shellStartup + "export PAGER=cat GIT_PAGER=cat\n").utf8)
            _ = try await server.run("echo '\(startup.base64EncodedString())' | base64 -d >~/.zshrc")
        }
        try await s.prepare("\(server.name)'s claude is the replayed one, where Set up server installs Claude Code") {
            let scripts = try ReplayClaude.scripts(s: s)
            let engine = try Data(contentsOf: scripts.appending(path: "replay-claude.py")).base64EncodedString()
            let turns = try Data(contentsOf: scripts.appending(path: "replay/site.py")).base64EncodedString()
            let arch = try await server.run("uname -m")
            let platform = try s.found(
                ClaudeReleaseManifest.linuxPlatform(arch: arch, musl: true),
                "a build of Claude Code for \(arch)"
            )
            let folder = ".drakkar-host/claude/versions/\(ReplayClaude.version)/\(platform)"
            let program = Data(
                """
                #!/bin/sh
                export REPLAY_CLAUDE_TURNS="$HOME/.drakkar-host/replay/site.py" REPLAY_CLAUDE_HOME="$HOME"
                export REPLAY_CLAUDE_CUES="$HOME/.drakkar-host/replay/cues"
                exec python3 -I "$HOME/.drakkar-host/replay/replay-claude.py" "$@"

                """.utf8
            ).base64EncodedString()
            _ = try await server.run(
                "mkdir -p ~/.drakkar-host/replay/cues ~/\(folder)"
                    + " && echo '\(engine)' | base64 -d >~/.drakkar-host/replay/replay-claude.py"
                    + " && echo '\(turns)' | base64 -d >~/.drakkar-host/replay/site.py"
                    + " && echo '\(program)' | base64 -d >~/\(folder)/claude && chmod 755 ~/\(folder)/claude"
            )
        }
        try await s.prepare("Sign the claude on \(server.name) in with a token, as Set up server does") {
            try await claude.setToken(.oauthToken, "sk-ant-oat01-site-shots")
            let status = try await claude.authStatus()
            try s.check(status.signedIn, "Claude Code signed in", got: "not signed in")
        }
    }

    /// Gives the server's main a shell serving the API, which a client there calls.
    private static func fillServer(_ site: Site, s: ScenarioContext) async throws {
        let place = site.server.place
        let agentTab = try s.found(place.tabState.tab(for: site.server.workspace), "the tab of \(serverWorkspace)")
        let agent = try s.found(agentTab.agentPane, "the claude of \(serverWorkspace)")
        try await trustFolder(of: agent, named: serverWorkspace, in: site.window, s: s) {
            site.project.viewState.show(.workspaces)
            site.project.showPlace(place)
            place.tabState.activate(agentTab)
        }
        let serving = try await openServerShell("main", site, s: s) { place.tabState.newTab(.shell) }
        try await runInServerShell("python3 -m bookmarks.app", in: serving, s: s) { $0.contains("bookmarks.app") }
        try await s.prepare("A client on \(site.server.place.mainName) adds a bookmark") {
            _ = try await ScenarioServer.ofThisRun().run(
                "curl -s -o /dev/null localhost:8000/bookmarks -d '{\"url\": \"https://sqlite.org\", \"title\": \"SQLite\"}'"
            )
        }
        try await s.step("Look at main's shell on \(site.server.place.mainName)") {
        } expect: {
            let screen = try s.ui.screen(of: serving)
            try s.check(screen.contains("POST /bookmarks"), "the API's log of the POST", got: s.tail(screen))
        }
        try await s.prepare("The user clicks the claude of \(serverWorkspace)") {
            place.tabState.activate(agentTab)
        }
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
            try s.check(screen.contains("➜"), "the shell's prompt", got: s.tail(screen))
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

    /// Waits until the claude of `agent` shows its question on the screen, drawn a moment after its tab comes in front.
    private static func waitForQuestion(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let pane = try s.found(site.project.tabState.tab(for: workspace)?.agentPane, "the claude of \(agent.name)")
        try await s.step("Look at \(agent.name)'s question") {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(editQuestion(of: agent)), "its question", got: s.tail(screen))
        }
        try await pause(1.5)
    }

    private static func editQuestion(of agent: Agent) -> String {
        agent.kind == .codex ? "Would you like to make the following edits?" : "Do you want to make this edit"
    }

    /// Clicks the workspace of `agent` in the sidebar, as the user does.
    private static func showWorkspace(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        try await s.step("Click \(agent.name) in the sidebar") {
            try s.user.press(try s.ui.workspaceRow(agent.name, in: site.window))
        } expect: {
            let tab = try s.found(site.project.activeTab, "an active tab")
            try s.check(tab === site.project.tabState.tab(for: workspace), "\(agent.name) in front", got: "another tab")
        }
    }

    /// Clicks the workspace on the server in the sidebar, as the user does.
    private static func showServerWorkspace(_ site: Site, s: ScenarioContext) async throws {
        let place = site.server.place
        try await s.step("Click \(serverWorkspace) on \(place.mainName) in the sidebar") {
            try s.user.press(try s.ui.workspaceRow(serverWorkspace, in: site.window))
        } expect: {
            try s.check(site.project.shownStore === place, "the place on the server shown", got: "this Mac's")
            let tab = try s.found(place.activeTab, "an active tab on the server")
            let agent = place.tabState.tab(for: site.server.workspace)
            try s.check(tab === agent, "the claude of \(serverWorkspace) in front", got: "another tab")
        }
    }

    /// Shows or hides the Files panel with ⇧⌘E, as the user does; one for every place of the project's tab.
    static func setFilesPanel(shown: Bool, _ site: Site, s: ScenarioContext) async throws {
        guard site.project.viewState.isFilesPanelShown != shown else { return }
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: site.window)
        } expect: {
            try s.check(
                site.project.viewState.isFilesPanelShown == shown,
                "the Files panel \(shown ? "shown" : "hidden")",
                got: shown ? "hidden" : "shown"
            )
        }
    }

    /// Closes what Review leaves in the window for the shots without it: the diffs in tabs with ⌘W, the Changes panel
    /// from the right rail.
    ///
    /// ⌘W brings a neighbour of the tab forward, whichever workspace that is: the caller shows the tab it wants after.
    static func closeReview(_ project: ProjectStore, in window: NSWindow, s: ScenarioContext) async throws {
        guard project.viewState.isChangesPanelShown || project.tabs.contains(where: \.isDiff) else { return }
        try await s.prepare("The user goes to Workspaces of this Mac") {
            project.showPlace(project)
            project.viewState.show(.workspaces)
        }
        while let tab = project.tabs.first(where: \.isDiff) {
            try await s.prepare("The user clicks the tab of the diff") { project.tabState.activate(tab) }
            try await s.step("Press ⌘W to close the diff") {
                try s.user.press("w", .command, in: window)
            } expect: {
                try s.check(!project.tabs.contains { $0 === tab }, "the diff's tab closed", got: "still open")
            }
        }
        guard project.viewState.isChangesPanelShown else { return }
        try await s.step("Look at the right rail") {
        } expect: {
            _ = try s.ui.railButton("Changes", in: window)
        }
        try await s.step("Click Changes on the right rail") {
            try s.user.press(try s.ui.railButton("Changes", in: window))
        } expect: {
            try s.check(!project.viewState.isChangesPanelShown, "the Changes panel hidden", got: "shown")
        }
    }

    /// Gives the claude on the server ``serverTask``; it thinks until ``letServerAgentGoOn(s:)``.
    private static func giveServerTask(_ site: Site, s: ScenarioContext) async throws {
        let tab = try serverAgentTab(site, s: s)
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.prepare("The user clicks the claude of \(serverWorkspace)") {
            site.project.showPlace(site.server.place)
            site.project.viewState.show(.workspaces)
            site.server.place.tabState.activate(tab)
        }
        try await s.step("Give the claude on the server its task", within: .seconds(60)) {
            try s.ui.terminal(of: pane).sendText(serverTask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "the claude on the server at work", got: "\(tab.status)")
            // The window shows its screen as it last saw it when it comes back to the tab.
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Simmering"), "the claude thinking on its screen", got: s.tail(screen))
        }
    }

    /// Lets the claude on the server go on past its cue: it writes the store, runs its test and commits.
    private static func letServerAgentGoOn(s: ScenarioContext) async throws {
        try await s.prepare("The claude on the server goes on with its task") {
            _ = try await ScenarioServer.ofThisRun().run("touch ~/.drakkar-host/replay/cues/sqlite")
        }
    }

    /// Waits until the claude on the server committed its work and ended its turn, seen in front.
    private static func waitForServerCommit(_ site: Site, s: ScenarioContext) async throws {
        let tab = try serverAgentTab(site, s: s)
        try await s.step("Wait for the claude on the server to commit", within: .seconds(20)) {
        } expect: {
            try s.check(tab.status == .done, "the claude on the server done", got: "\(tab.status)")
            let unseen = site.server.place.unseenEvent(of: tab)
            try ScenarioCheckFailure.requireEqual(unseen, nil, "the unseen event of its tab in front")
        }
    }

    /// Waits for the notice in the window of `agent`, which asks the user again out of sight; it lasts eight seconds.
    private static func waitForAskNotice(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let center = s.app.store.noticeCenter
        let place = try s.found(NoticeStack.of(site.window)?.place, "the notice stack of the window")
        try await s.step("Wait for the notice of \(agent.name) asking", within: .seconds(20)) {
        } expect: {
            let asks = center.stack(in: place).filter {
                if case .agent(let notice) = $0.content {
                    notice.kind == .needsYou && notice.place.contains(agent.name)
                } else {
                    false
                }
            }
            try s.check(!asks.isEmpty, "a notice of \(agent.name) that needs you", got: "none")
        }
    }

    /// The claude tab of the server's workspace, beside its shell tab.
    private static func serverAgentTab(_ site: Site, s: ScenarioContext) throws -> TabModel {
        let tabs = site.server.place.tabs(for: site.server.workspace)
        return try s.found(tabs.first { $0.agentPane != nil }, "the claude tab on the server")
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

    /// The task the user adds in the Backlog's film.
    static let newTask = BacklogTask(
        "Export bookmarks as a Netscape file",
        "feature",
        "`GET /export` answers the HTML file browsers import."
    )
    /// The line the user adds to the selected task's description in the Backlog's film.
    static let newBullet = "- a file over 5 MB is refused"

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

    /// Removes what an earlier run left in the user's `~/Projects`, then fails when a folder the run makes is the
    /// user's own.
    static func clearDemo(making folders: [URL], s: ScenarioContext) throws {
        let usersOwn = try DemoFolders.clear().filter(folders.contains)
        try s.check(
            usersOwn.isEmpty,
            "the run's folders in ~/Projects free or left by an earlier run",
            got: "folders of the user's own there: "
                + usersOwn.map { $0.path(percentEncoded: false) }.joined(separator: ", ")
        )
    }

    private static func makeProject(s: ScenarioContext) async throws -> URL {
        try clearDemo(making: [projectFolder, worktreesFolder, scratchFolder, extensionFolder], s: s)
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
        let newAgentTab = "New \(AgentKind.claude.displayName) Tab"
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

    /// The agent of main hands the first three tasks out with `create_workspaces`; each workspace runs its claude with
    /// its prompt.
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
                    "agent": .string(agent.kind.rawValue),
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
                _ = try s.found(project.tabState.tab(for: workspace), "a tab of \(agent.branch)")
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
        let tab = try s.found(site.project.tabState.tab(for: workspace), "the tab of \(agent.name)")
        let pane = try s.found(tab.agentPane, "the agent pane of \(agent.name)")
        try await trustFolder(of: pane, named: agent.name, in: site.window, s: s) {
            site.project.tabState.activate(tab)
        }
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
        try await s.step("Wait for \(name)'s agent to start", within: .seconds(60)) {
            show()
        } expect: {
            let screen = try s.ui.screen(of: pane)
            // A session far into its turn has its welcome lines above the screen; its prompt line stays.
            let started = [question, "Claude Code v", "❯", "OpenAI Codex"].contains { screen.contains($0) }
            try s.check(started, "the agent asking about the folder or at work", got: s.tail(screen))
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
                (agent, site.workspaces[agent].flatMap { site.project.tabState.tab(for: $0)?.status })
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
        guard let workspace = site.workspaces[agent], let pane = site.project.tabState.tab(for: workspace)?.agentPane,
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

    // MARK: - Shots

    /// Files beside the editor: the tree with its folders open, store.py open.
    private static func showFiles(_ site: Site, s: ScenarioContext) async throws {
        // The Git log's film left the commit's file in the preview tab; the shots after it are of health's tab.
        try await closeReview(site.project, in: site.window, s: s)
        try await showTab(of: .health, site, s: s)
        try await s.step("Press ⌘9 to hide the Git log, then ⇧⌘E (Files)") {
            try s.user.press("9", .command, in: site.window)
            try s.user.press("E", .command, in: site.window)
        } expect: {
            try s.check(!site.project.viewState.isGitLogOpen, "the Git log hidden", got: "open")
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
        try await s.prepare("Two automations of bookmarks") {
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
            }
        }
    }

    /// A claude in a second tab of main, with a small task of its own: main works too.
    private static func startMainClaude(_ site: Site, s: ScenarioContext) async throws {
        let tab = try await openClaudeTabInMain(site, s: s)
        mainClaude = tab
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Give main's claude its task", within: .seconds(60)) {
            try s.ui.terminal(of: pane).sendText(mainTask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "main's claude at work", got: "\(tab.status)")
        }
    }

    /// The tab of main's claude once it is opened.
    @MainActor private static var mainClaude: TabModel?

    /// Opens a new claude tab in main, as the user does, and waits for its prompt.
    static func openClaudeTabInMain(_ site: Site, s: ScenarioContext) async throws -> TabModel {
        let project = site.project
        let main = try s.found(project.mainTabs.first, "the tab of main")
        try await s.prepare("The user clicks main in the sidebar") {
            project.showPlace(project)
            project.viewState.show(.workspaces)
            project.tabState.activate(main)
        }
        var made: TabModel?
        try await s.step("Choose File › New Claude Tab in main", within: .seconds(30)) {
            try s.user.choose("File", "New \(AgentKind.claude.displayName) Tab", in: site.window)
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(tab !== main && tab.agentPane != nil, "a new claude tab in main", got: "the same tab")
            made = tab
        }
        let tab = try s.found(made, "the new tab")
        let pane = try s.found(tab.agentPane, "its claude")
        try await trustFolder(of: pane, named: "main", in: site.window, s: s) { project.tabState.activate(tab) }
        try await s.step("Wait for claude's prompt in main", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let ready = screen.contains("? for shortcuts") || screen.contains("⏵")
            try s.check(ready, "claude at its prompt", got: s.tail(screen))
        }
        return tab
    }

    /// Drakkar reads the title a moment after the turn ends, sooner or later than the first picture.
    private static func waitForMainTitle(s: ScenarioContext) async throws {
        let pane = try s.found(mainClaude?.agentPane, "main's claude")
        try await s.step("Wait for the title of main's claude", within: .seconds(60)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(pane.names.shown, mainTitle, "its title")
        }
    }

    private static let mainTitle = "Add CHANGELOG with Unreleased section"

    /// The task of main's claude.
    static let mainTask =
        "Add a CHANGELOG.md with an Unreleased section: the GET /health endpoint and the check that bookmark URLs "
        + "are http or https. Keep it short."

    // MARK: - Scratch

    /// What the user asked the claude in Scratch before the film: on screen as the film starts.
    static let scratchHistory = "Give me a one-line jq filter that prints the url of each object in a JSON array."
    /// What the user asks the claude in Scratch in the film.
    static let scratchQuestion = "What does HTTP 422 mean, in one sentence?"

    /// Opens Scratch with ⌘J, as the user does, at the size of every picture, its claude at its prompt.
    private static func openScratch(_ site: Site, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        try await s.step("Press ⌘J (Scratch)", within: .seconds(30)) {
            try s.user.press("j", .command, in: site.window)
        } expect: {
            try s.check(scratch.isShown && site.scratch.isVisible, "the Scratch window on screen", got: "hidden")
            _ = try s.found(scratch.activeTab?.pane, "the Scratch agent")
        }
        try await s.prepare("The user makes Scratch \(Int(size.width))×\(Int(size.height))") {
            site.scratch.setFrame(NSRect(origin: site.scratch.frame.origin, size: size), display: true)
            site.scratch.contentView?.layoutSubtreeIfNeeded()
        }
        let pane = try s.found(scratch.activeTab?.pane, "the Scratch agent")
        try await trustFolder(of: pane, named: "Scratch", in: site.scratch, s: s)
        try await s.step("Wait for claude's prompt in Scratch", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            // Its bar says the mode the Scratch settings give, manual by default, in place of the shortcuts.
            let ready = screen.contains("? for shortcuts") || screen.contains("mode on")
            try s.check(ready, "claude at its prompt", got: s.tail(screen))
        }
    }

    private static func openShellBesideScratchAgent(_ site: Site, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        try await s.step("Press ⌘T in Scratch") {
            try s.user.press("t", .command, in: site.scratch)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: site.scratch)
        }
        try await s.step("Click Shell in Scratch", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: site.scratch))
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.tabs.map(\.kind), [.agent, .shell], "the tabs of Scratch")
            try s.check(scratch.activeTab?.pane?.command != nil, "the shell running", got: "nothing")
        }
        try await s.step("Press ⇧⌘[: back on claude") {
            try s.user.press("{", .command, in: site.scratch)
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.activeTab?.kind, .agent, "the tab in front")
        }
    }

    /// Types `question` to the claude in Scratch, as the user does, and waits for its answer.
    private static func askInScratch(_ question: String, _ site: Site, s: ScenarioContext) async throws {
        let scratch = s.app.store.scratch
        let pane = try s.found(scratch.activeTab?.pane, "the Scratch agent")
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
        try await splitWithShell(tab, below: below, site, s: s)
    }

    /// Splits `tab`, the tab in front, with a shell on the right, or below it.
    private static func splitWithShell(_ tab: TabModel, below: Bool, _ site: Site, s: ScenarioContext) async throws {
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
            try s.check(screen.contains("➜"), "the shell at its prompt", got: "still starting: \(s.tail(screen))")
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: site.project) == .prompt,
                "the shell at its prompt",
                got: "a program in front"
            )
        }
    }

    /// The command that serves the API, as the README gives it.
    static let serveCommand = "python3 -m bookmarks.app"
    /// A client of the API now and then, the requests the log beside main's claude shows: it lists the bookmarks and
    /// adds one, for about a quarter of an hour at most.
    static let client = #"""
        for n in $(seq 1 400); do
          curl -s -o /dev/null localhost:8000/bookmarks
          sleep 1.2
          [ $((n % 3)) = 0 ] && curl -s -o /dev/null localhost:8000/bookmarks \
            -d "{\"url\": \"https://example.com/$n\", \"title\": \"Page $n\"}"
          sleep 1
        done
        """#
    /// The client while it runs.
    @MainActor private static var clientProcess: Process?

    /// main's claude in front, split with a shell on the right that serves the API, as a developer keeps it there, and
    /// a client sending it requests; the Inbox, the Git log and the panels on the right closed.
    private static func serveAPIInMain(_ site: Site, s: ScenarioContext) async throws {
        let tab = try s.found(mainClaude, "main's claude")
        try await closeReview(site.project, in: site.window, s: s)
        try await s.prepare("The user closes the Inbox and the Git log and clicks main's claude") {
            if site.project.viewState.isInboxOpen { site.project.viewState.toggleInbox() }
            if site.project.viewState.isGitLogOpen { site.project.viewState.toggleGitLog() }
            site.project.showPlace(site.project)
            site.project.viewState.show(.workspaces)
            site.project.tabState.activate(tab)
        }
        // Files has a shot of its own: the terminals here take the width.
        try await setFilesPanel(shown: false, site, s: s)
        try await splitWithShell(tab, below: false, site, s: s)
        let shell = try s.found(tab.orderedPanes.first { $0.kind == .shell }, "the shell beside main's claude")
        let terminal = try s.ui.terminal(of: shell)
        for character in serveCommand {
            terminal.sendText(String(character))
            try await pause(0.03)
        }
        terminal.sendText("", submit: true)
        try await s.prepare("A client of the API lists and adds bookmarks now and then") {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", client]
            try process.run()
            clientProcess = process
        }
        try await s.step("Wait for the requests in the log beside main's claude", within: .seconds(30)) {
        } expect: {
            let screen = try s.ui.screen(of: shell)
            let requests = screen.components(separatedBy: "GET /bookmarks").count - 1
            try s.check(requests >= 3 && screen.contains("POST /bookmarks"), "a few requests", got: s.tail(screen))
        }
    }

    /// Stops the client of the API.
    static func stopClient() {
        clientProcess?.terminate()
        clientProcess = nil
    }

    /// Types `line` into the shell beside `agent`, as the user does, and runs it.
    private static func typeInShell(of agent: Agent, _ line: String, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tabState.tab(for: workspace), "the tab of \(agent.name)")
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
        let pane = try s.found(site.project.tabState.tab(for: workspace)?.agentPane, "the agent pane of \(agent.name)")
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

    /// Adds `line` at the end of the selected task's description in its card, as the user does: ✎, a click after
    /// the last line, the line, then ⌘↵.
    private static func addToDescription(_ line: String, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let store = try s.found(site.project.rootBacklog, "the backlog of bookmarks")
        let title = backlog[3].title
        let number = try s.found(store.tasks.first { $0.title == title }, "the task “\(title)”").number
        let before = try s.found(store.task(number), "the task “\(title)”").body
        try await s.step("Press ✎ on the card") {
            try s.user.press(try cardEditButton(in: window, s: s))
        } expect: {
            _ = try descriptionEditor(in: window, s: s)
        }
        try await pause(0.5)
        // A click into the text would wait in its tracking loop for a mouse-up a posted click never brings: the
        // description takes the keys as VoiceOver gives them, the caret where the click would put it, at its end.
        try await s.step("Click after the description's last line") {
            let editor = try descriptionEditor(in: window, s: s)
            try s.user.focus(editor)
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        } expect: {
            let editor = try descriptionEditor(in: window, s: s)
            try s.check(
                window.firstResponder === editor
                    && editor.selectedRange().location == (editor.string as NSString).length,
                "the caret at the end of the description",
                got: "\(s.ui.focus(in: window)) at \(editor.selectedRange()) of \(editor.string.utf16.count)"
            )
        }
        try await pause(0.3)
        try await s.step("Type “\(line)”") {
            for character in "\n" + line {
                s.user.type(String(character), in: window)
                try? await Task.sleep(for: .milliseconds(40))
            }
        } expect: {
            let editor = try descriptionEditor(in: window, s: s)
            try s.check(editor.string.hasSuffix(line), "the line typed", got: s.tail(editor.string))
        }
        try await pause(0.6)
        try await s.step("Press ⌘↵ to save") {
            try s.user.press("\r", .command, in: window)
        } expect: {
            let task = try s.found(store.task(number), "the task “\(title)”")
            try ScenarioCheckFailure.requireEqual(task.body, before + "\n" + line, "the saved description")
            try s.check(
                (try? descriptionEditor(in: window, s: s)) == nil,
                "the card out of its editor",
                got: "still editing"
            )
        }
    }

    /// Adds `task` with New task, as the user does: its title, ↵ to the description, its label, then ⌘↵.
    private static func addTask(_ task: BacklogTask, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let store = try s.found(site.project.rootBacklog, "the backlog of bookmarks")
        let title = "Add to Backlog"
        let typed = { (text: String) in
            for character in text {
                s.user.type(String(character), in: window)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        try await s.step("Click New task") {
            try s.user.press(try s.ui.button("New task", in: window))
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
            try s.check(window.firstResponder is NSTextView, "the title focused", got: s.ui.focus(in: window))
        }
        try await pause(0.5)
        try await s.step("Type the title and press ↵") {
            await typed(task.title)
            try? await Task.sleep(for: .milliseconds(300))
            s.user.type("\n", in: window)
        } expect: {
            let editor = try s.found(window.firstResponder as? NSTextView, "a text view focused")
            try s.check(
                editor.accessibilityLabel() == "Description",
                "the description focused",
                got: s.ui.focus(in: window)
            )
        }
        try await s.step("Type the description") {
            await typed(task.body)
        } expect: {
            let editor = try s.found(window.firstResponder as? NSTextView, "a text view focused")
            try ScenarioCheckFailure.requireEqual(editor.string, task.body, "the description")
        }
        try await pause(0.4)
        try await s.step("Click the label \(task.label)") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try BacklogScenario.labelSegment(task.label, in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let segment = try BacklogScenario.labelSegment(task.label, in: dialog, s: s)
            try s.check(segment.accessibilityValue() as? Bool == true, "\(task.label) picked", got: "not picked")
        }
        try await pause(0.5)
        try await s.step("Press ⌘↵ to add") {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            let added = try s.found(store.tasks.first { $0.title == task.title }, "the new task")
            try ScenarioCheckFailure.requireEqual(added.status, .todo, "the status of the new task")
            try ScenarioCheckFailure.requireEqual(added.label?.rawValue, task.label, "the label of the new task")
            _ = try s.ui.label(task.title, in: window)
        }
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
        let tab = try s.found(site.project.tabState.tab(for: workspace), "the tab of \(agent.name)")
        try await s.prepare("The user clicks \(agent.name) in the sidebar") {
            site.project.showPlace(site.project)
            site.project.viewState.show(.workspaces)
            site.project.tabState.activate(tab)
        }
        try await s.step("Look at \(agent.name)") {
        } expect: {
            try s.check(site.project.activeTab === tab, "\(agent.name) in front", got: "another tab")
        }
    }

    /// The Changes panel on the health agent's work, the diff of its app.py in the preview tab.
    static func showReview(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await showTab(of: .health, site, s: s)
        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.openReview(in: window)
        } expect: {
            try s.check(
                site.project.viewState.isChangesPanelShown,
                "the Changes panel shown",
                got: "hidden"
            )
            let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
            try s.check(review.target === site.workspaces[.health], "health-endpoint in the panel", got: "another copy")
            _ = try s.ui.changedFileRow("bookmarks/app.py", in: window)
        }
        try await showChangedFile("bookmarks/app.py", site, s: s)
        // The question about the language servers comes once the file shows.
        try await Task.sleep(for: .seconds(2))
        try await dismissLanguageServers(in: window, s: s)
    }

    /// Clicks UNVERSIONED in CHANGED FILES: the agent's new test shows under it.
    private static func openUnversioned(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Click UNVERSIONED") {
            let row = try s.found(
                s.ui.changedFileRows(in: window).first { $0.name == "Unversioned files" },
                "the UNVERSIONED row"
            )
            try s.user.click(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            _ = try s.ui.changedFileRow("tests/test_app.py", in: window)
        }
    }

    /// Clicks `path` in CHANGED FILES and waits for its diff in the preview tab.
    static func showChangedFile(_ path: String, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
        guard review.selection?.file.path != path else { return }
        try await s.step("Click \(path) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(path, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(review.selection?.file.path, path, "the file shown")
            let diff = try s.ui.diffView(in: window)
            // The preview tab goes from file to file: the diff follows its tab a moment later.
            try ScenarioCheckFailure.requireEqual(diff.document?.diff.change.path, path, "the file of the diff")
            try s.check(diff.rows.contains { $0.line?.kind == .added }, "added lines in the diff", got: "none")
        }
    }

    /// Writes `note` on its line of its file, as a user types it, and saves it with Return.
    private static func writeNote(_ note: ReviewLineNote, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
        try await showChangedFile(note.file, site, s: s)
        let count = review.notebook.notes.count
        try await s.step("Click the line number of \(note.on)") {
            let diff = try s.ui.diffView(in: window)
            let line = try s.found(
                diff.rows.lazy.compactMap { $0.line?.text }.first { $0.contains(note.on) },
                "the line \(note.on)"
            )
            let document = try s.found(try ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
            let y = try middle(of: line, in: diff, document: document)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            try s.check(
                window.firstResponder is NSTextView,
                "the note editor taking the keyboard",
                got: s.ui.focus(in: window)
            )
        }
        try await s.step("Type “\(note.text)” and press Return") {
            for character in note.text {
                s.user.type(String(character), in: window)
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .milliseconds(400))
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try s.check(
                // The editor types an apostrophe as ’, as macOS's smart quotes do.
                review.notebook.notes.count == count + 1
                    && review.notebook.notes.contains {
                        $0.note.text.replacing("’", with: "'") == note.text && $0.note.line == note.line
                    },
                "the note saved on line \(note.line)",
                got: review.notebook.notes.map { "\($0.note.line): \($0.note.text)" }.joined(separator: " | ")
            )
        }
    }

    /// The middle of the row of `line` in the diff's document, below the notes and note editors over the rows above.
    private static func middle(of line: String, in diff: DiffView, document: NSView) throws(ScenarioCheckFailure)
        -> CGFloat
    {
        var y = try ReviewWideLineScenario.middle(of: line, in: diff)
        let notes = document.subviews.filter { view in
            !view.isHidden && UIProbe.subtree(view).contains { $0 is SavedNoteView || $0 is NoteEditorView }
        }
        for frame in notes.map(\.frame).sorted(by: { $0.minY < $1.minY }) where frame.minY < y {
            y += frame.height
        }
        return y
    }

    /// Clicks Send at the bottom of the Changes panel: the notes go to health-endpoint's claude as one message, its tab
    /// in front, the panel still open beside it.
    private static func sendNotes(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let project = site.project
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        let tab = try s.found(project.tabState.tab(for: health), "the tab of health-endpoint")
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Click Send to ✻ Claude", within: .seconds(20)) {
            let send = try s.ui.finishButton(in: window).main
            try s.check(send.title.hasPrefix("Send to"), "Send in the Changes panel", got: send.title)
            try s.user.press(send)
        } expect: {
            let inFront = project.viewState.mode == .workspaces && project.activeTab === tab
            try s.check(inFront, "its claude in front", got: "another tab")
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel still open", got: "hidden")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("# Review comments"), "the notes at its claude", got: s.tail(screen))
        }
        try await waitForNotesAnswered(site, s: s)
    }

    /// Waits for health-endpoint's claude to answer the notes Send gave it.
    private static func waitForNotesAnswered(_ site: Site, s: ScenarioContext) async throws {
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        let tab = try s.found(site.project.tabState.tab(for: health), "the tab of health-endpoint")
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Wait for its claude to answer the notes", within: .seconds(20)) {
        } expect: {
            try s.check(site.project.activeTab === tab, "health-endpoint in front", got: "another tab")
            try s.check(tab.status == .done, "health-endpoint's claude done", got: "\(tab.status)")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(notesAnswered), "the notes answered", got: s.tail(screen))
        }
    }

    /// The words health-endpoint's claude ends its answer to the notes with, in `Scripts/replay/site.py`.
    private static let notesAnswered = "Brewed for 7s"

    // MARK: - Sessions

    /// Clicks the session of `agent` in the Sessions list.
    private static func selectSession(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let title = try sessionTitle(of: agent, site, s: s)
        try await s.step("Click the session “\(title)”") {
            try s.user.press(try s.ui.drawnRow(title, inListLabeled: "Sessions", in: site.window))
        } expect: {
            let row = try s.ui.drawnRow(title, inListLabeled: "Sessions", in: site.window)
            try s.check(row.isSelected, "the row “\(title)” selected", got: "not selected")
        }
    }

    /// Reads the session of `agent` in its transcript, opened from the Sessions list.
    ///
    /// Goes up to its first prompt and scrolls down the agent's work, finds ``foundWord`` and goes to its next match,
    /// then jumps to the second prompt, the notes Review sent.
    ///
    /// The session still runs in its tab, where ↵ would go: → opens the transcript of any session. A transcript opens
    /// at its last prompt: the first one in PROMPTS brings its start.
    private static func readSession(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let title = try sessionTitle(of: agent, site, s: s)
        try await pause(1)
        try await selectSession(of: agent, site, s: s)
        try await pause(0.6)
        try await s.step("Press → to read “\(title)”") {
            s.user.pressInFocus(String(Arrow.right), [], in: window)
        } expect: {
            _ = try s.ui.label(title, in: window)
            try s.check(s.ui.transcript(in: window) != nil, "the transcript", got: s.ui.summary(of: window))
        }
        try await pause(0.8)
        let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
        try await clickPrompt(0, startingWith: "Add a GET /health endpoint", of: transcript, in: window, s: s)
        try await pause(0.8)
        let clip = try s.found(
            UIProbe.subtree(transcript).compactMap { $0 as? NSScrollView }.first?.contentView,
            "the transcript's scroll view"
        )
        try await s.step("Scroll down the agent's work with two fingers") {
            let over = transcript.convert(NSPoint(x: transcript.bounds.midX, y: transcript.bounds.midY), to: nil)
            for step in 0...scrollSteps {
                let phase: CGScrollPhase = step == 0 ? .began : step == scrollSteps ? .ended : .changed
                let pace = sin(Double(step) / Double(scrollSteps) * .pi)
                let pixels = step == scrollSteps ? 0 : Int32((Double(scrollStep) * (0.3 + 1.4 * pace)).rounded())
                try s.user.sendScroll(at: over, by: pixels, phase: phase, in: window)
                try await pause(1.0 / 60)
            }
        } expect: {
            try s.check(clip.bounds.minY > 200, "the transcript scrolled down", got: "at \(clip.bounds.minY)")
        }
        try await pause(0.8)
        try await s.step("Press ⌘F and type “\(foundWord)”") {
            try s.user.press("f", .command, in: window)
            try await pause(0.4)
            for character in foundWord {
                s.user.type(String(character), in: window)
                try await pause(0.08)
            }
        } expect: {
            try s.check(!transcript.isSearching, "the search done", got: "under way")
            try s.check(transcript.matchCount > 1, "matches of “\(foundWord)”", got: "\(transcript.matchCount)")
        }
        try await pause(1.2)
        let first = transcript.currentMatch
        try await s.step("Press Return for the next match") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(transcript.currentMatch != first, "the next match current", got: "\(String(describing: first))")
        }
        try await pause(1.3)
        try await clickPrompt(1, startingWith: "# Review comments", of: transcript, in: window, s: s)
        try await pause(2)
    }

    /// Clicks prompt `index` in PROMPTS, the one whose text starts with `start`, and waits for the transcript there.
    private static func clickPrompt(
        _ index: Int,
        startingWith start: String,
        of transcript: TranscriptView,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click prompt \(index + 1), “\(start)…”, in PROMPTS") {
            let rows = s.ui.drawnRows(inListLabeled: "Prompts", in: window) ?? []
            let row = try s.found(
                rows.first { $0.name.hasPrefix(start) },
                "the prompt “\(start)…”",
                got: rows.map(\.name).joined(separator: " | ")
            )
            try s.user.press(row)
        } expect: {
            try ScenarioCheckFailure.requireEqual(transcript.currentPrompt, index, "the prompt at the top")
        }
    }

    /// The word the film of the sessions finds in the transcript: in the agent's edit and in the notes of Review.
    private static let foundWord = "monotonic"
    /// Steps of the scroll down the transcript, one a frame, and the points each step's pace is scaled by.
    private static let scrollSteps = 75
    private static let scrollStep = 4

    /// The title the Sessions list gives the session in the tab of `agent`, read as Drakkar reads it.
    private static func sessionTitle(of agent: Agent, _ site: Site, s: ScenarioContext) throws -> String {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let id = try s.found(
            site.project.tabState.tab(for: workspace)?.agentPane?.sessionID,
            "the session of \(agent.name)"
        )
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

            def log_date_time_string(self) -> str:
                return super().log_date_time_string().split()[-1]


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
