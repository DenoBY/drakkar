#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The promo film of Drakkar, and the README's cut from it: one take of a working session in the real app.
///
/// A tool, not a check (``Scenarios/tools``): `Scripts/promo.sh <folder>` runs it and writes `promo.mp4` with
/// `promo.timeline.json`, which the post-processing turns into the finished films. Every claude is
/// `Scripts/promo-claude.py`, which replays a short Claude Code session and sends the hooks a real one sends, so each
/// take is the same and takes a few minutes. The projects live in `~/Projects` (``SiteShotsScenario/realHome``) for
/// paths that read as on any Mac, marked as the run's own as the site's shots mark theirs.
enum PromoScenario {
    /// The workspaces of bookmarks as the film opens, and what each claude was asked.
    enum Agent: CaseIterable {
        /// Its change made and committed: done, waiting in Review.
        case health
        /// Makes its edit as the film opens and ends its turn: done.
        case validation
        /// Runs the test suite: working.
        case pagination

        var name: String {
            switch self {
            case .health: "health-endpoint"
            case .validation: "validate-urls"
            case .pagination: "pagination"
            }
        }

        var type: String { self == .validation ? "fix" : "feature" }

        var task: String {
            switch self {
            case .health: "Add GET /health with the uptime and the number of bookmarks, with a test"
            case .validation: "Reject bookmark URLs that are not http or https"
            case .pagination: "Add ?limit= and ?offset= to GET /bookmarks, with tests"
            }
        }
    }

    /// What the film works on.
    struct Site {
        let project: ProjectStore
        let window: NSWindow
        let scratch: NSWindow
        let workspaces: [Agent: WorkspaceModel]
        let api: ProjectStore
        let apiTab: TabModel
        /// api's automation, whose run reports to the Inbox as the film ends.
        let automation: Automation
        /// Where the film's cues go, `PROMO_CLAUDE_CUES` of every claude.
        let cues: URL
    }

    /// The window of the film, in points: the whole interface fits it at Interface font size 15.
    static let size = NSSize(width: 1440, height: 900)
    static let terminalFontSize = 16.0
    static var apiFolder: URL {
        SiteShotsScenario.realHome.appending(path: "Projects/api", directoryHint: .isDirectory)
    }
    static let apiTask = "Add a GET /version route that answers 1.2.0"
    static let newTask = "Add a search box to the bookmarks list"
    static let backlogAsk = "Add a backlog task to rate-limit the API, with a short plan"
    /// The title Scratch's claude gives the task it adds to api's backlog.
    static let backlogTitle = "Rate-limit the API"
    /// The command the shell beside the new workspace's claude runs.
    static let testCommand = "python3 -m unittest"
    /// What the film types into the page's search box.
    static let placeholder = #" placeholder="Search bookmarks""#
    /// The tasks already on api's backlog, oldest first.
    static let apiBacklog: [(title: String, label: BacklogLabel)] = [
        ("Version the API under /v1", .idea),
        ("Document the routes in the README", .chore),
        ("Answer 405 for methods a route does not take", .bug),
    ]
    /// api's automation, and the report its run leaves in the Inbox.
    static let automationName = "Nightly dependency check"
    static let report = (
        title: "2 dependencies have updates",
        body: """
        **2 updates**, tests pass on both.

        | Package | Now | Latest | Note |
        |---|---|---|---|
        | requests | 2.32 | 2.33 | security fix |
        | pytest | 8.3 | 8.4 | minor |

        Checked: ✓ tests on both · ✓ lockfile in sync
        """,
        tasks: [
            InboxPlanPoint(
                title: "Update requests and pytest",
                detail: "Bump both in requirements.txt and run the tests."
            ),
            InboxPlanPoint(
                title: "Pin requests below 3.0",
                detail: "A 3.0 pre-release is out; keep 2.x until it ships."
            ),
        ]
    )
    /// The shells look like a zsh many have: robbyrussell's prompt, the folder and its git branch, ✗ when dirty.
    ///
    /// Written here, nothing of the user's own zsh is read; the login line of login(1) is cleared away.
    static let shellStartup = #"""
        autoload -U colors && colors
        export CLICOLOR=1
        setopt PROMPT_SUBST
        git_prompt() {
          local branch
          branch=$(git symbolic-ref --short HEAD 2>/dev/null) || return
          local dirty=""
          [ -n "$(git status --porcelain 2>/dev/null | head -n 1)" ] && dirty=" %{$fg[yellow]%}✗"
          print -n "%{$fg_bold[blue]%}git:(%{$fg[red]%}$branch%{$fg_bold[blue]%})$dirty%{$reset_color%} "
        }
        PROMPT='%(?:%{$fg_bold[green]%}➜ :%{$fg_bold[red]%}➜ ) %{$fg[cyan]%}%c%{$reset_color%} $(git_prompt)'
        printf '\033[2J\033[3J\033[H'

        """#

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths("Scripts/promo.sh", "Scripts/promo-claude.py"),
        summary: "The promo film: bookmarks with three agents, a new workspace and its task, Review, Merge, the Git "
            + "log, api's claude asking and answered from its notice, Scratch, an automation's report opened from its "
            + "notice in the Inbox; replayed claudes (Scripts/promo.sh)",
        interfaceFontSize: 15,
        looksOfficial: true,
        timeLimit: .seconds(900)
    ) { s in
        let site = try await prepare(s: s)
        try await s.record("promo", of: site.window, alsoShowing: [site.scratch], seconds: 120, endsWithActions: true) {
            try await film(site, s: s)
        }
        noticeHold?.cancel()
    }

    // MARK: - Before the film

    private static func prepare(s: ScenarioContext) async throws -> Site {
        s.ui.exposeSwiftUIAccessibility()
        let repo = try await s.prepare("Make bookmarks and api, two small projects of Sam's") {
            try clearDemo(s: s)
            try await makeApi(s: s)
            return try await makeBookmarks(s: s)
        }
        let cues = s.root.url.appending(path: "cues", directoryHint: .isDirectory)
        try await s.prepare("Settings: larger terminal text, workspaces in ~/Projects/.worktrees, agents' notices") {
            try FileManager.default.createDirectory(at: cues, withIntermediateDirectories: true)
            try shellStartup.write(to: s.root.home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
            var settings = s.app.store.settings
            settings.terminalFontSize = terminalFontSize
            settings.worktreesFolder = SiteShotsScenario.worktreesFolder.path(percentEncoded: false)
            settings.scratch.folder = SiteShotsScenario.scratchFolder.path(percentEncoded: false)
            settings.statusBarParts.limits = false
            // The agents that ask while the film opens show it in the sidebar; api's question later has its notice.
            for category in NoticeCategory.allCases { settings.notifications[category].inWindow = false }
            settings.notifications[.gitReview].inWindow = true
            settings.agentPaths[.claude] = try replay(cues: cues, s: s)
            await s.app.store.saveSettings(settings)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("The user makes the window \(Int(size.width))×\(Int(size.height))") {
            let screen = window.screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
            let origin = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            project.markWorkspaceSetupAnswered()
        }
        let workspaces = try await startAgents(project, s: s)
        let (api, apiTab) = try await openApi(window, s: s)
        try await fillApiBacklog(api, s: s)
        let automation = try await makeAutomation(s: s)
        try await selectProject("bookmarks", in: window, s: s, timeline: nil)
        let scratch = try await readyScratch(window, s: s)
        let site = Site(
            project: project,
            window: window,
            scratch: scratch,
            workspaces: workspaces,
            api: api,
            apiTab: apiTab,
            automation: automation,
            cues: cues
        )
        try await visitReview(site, s: s)
        try await s.prepare("The user hid the Git log's branches some time ago: the log has the width") {
            s.app.store.hideGitTree(true)
        }
        try await s.prepare("The user clicks pagination in the sidebar") {
            project.showPlace(project)
            project.show(.workspaces)
            if let workspace = workspaces[.pagination], let tab = project.tab(for: workspace) { project.activate(tab) }
        }
        try await SiteShotsScenario.waitForQuiet(window, s: s)
        try await holdNotices(in: window, s: s)
        return site
    }

    /// Removes what an earlier run left in `~/Projects`; a folder without the run's marker is the user's own.
    private static func clearDemo(s: ScenarioContext) throws {
        let folders = [
            SiteShotsScenario.projectFolder, SiteShotsScenario.worktreesFolder, SiteShotsScenario.scratchFolder,
            apiFolder,
        ]
        for folder in folders where FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
            let marker = SiteShotsScenario.marker(of: folder).path(percentEncoded: false)
            try s.check(
                FileManager.default.fileExists(atPath: marker),
                "\(folder.path(percentEncoded: false)) free or left by an earlier run",
                got: "a folder of the user's own there"
            )
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// A repository at `folder` with Sam's name on its commits, marked as the run's.
    private static func makeRepository(_ folder: URL, s: ScenarioContext) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await s.disk.git(["init", "-q", "-b", "main"], in: folder)
        try Data().write(to: SiteShotsScenario.marker(of: folder))
        _ = try await s.disk.git(["config", "user.name", "Sam Rivera"], in: folder)
        _ = try await s.disk.git(["config", "user.email", "sam@example.com"], in: folder)
    }

    private static func makeBookmarks(s: ScenarioContext) async throws -> URL {
        let repo = SiteShotsScenario.projectFolder
        try await makeRepository(repo, s: s)
        for folder in [SiteShotsScenario.worktreesFolder, SiteShotsScenario.scratchFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: SiteShotsScenario.marker(of: folder))
        }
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
        try await s.disk.commit("List the bookmarks on a page", writing: ["web/index.html": PromoSample.page], in: repo)
        try await s.disk.commit("README with curl examples", writing: ["README.md": SiteSample.readme], in: repo)
        return repo
    }

    private static func makeApi(s: ScenarioContext) async throws {
        try await makeRepository(apiFolder, s: s)
        try await s.disk.commit(
            "Health check for the mobile client",
            writing: ["api/__init__.py": "", "api/app.py": PromoSample.api],
            in: apiFolder
        )
        try await s.disk.commit("README", writing: ["README.md": PromoSample.apiReadme], in: apiFolder)
    }

    /// The program every claude of the run is: `Scripts/promo-claude.py` beside the scenarios' fake claude.
    private static func replay(cues: URL, s: ScenarioContext) throws -> String {
        let fakeClaude = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"] ?? ""
        let script = URL(filePath: fakeClaude).deletingLastPathComponent().appending(path: "promo-claude.py")
        try s.check(
            FileManager.default.fileExists(atPath: script.path(percentEncoded: false)),
            "Scripts/promo-claude.py beside \(fakeClaude)",
            got: "no file"
        )
        let quoted = { (word: String) in "'" + word.replacing("'", with: "'\\''") + "'" }
        let home = SiteShotsScenario.realHome.path(percentEncoded: false)
        let program = """
            #!/bin/sh
            export PROMO_CLAUDE_CUES=\(quoted(cues.path(percentEncoded: false)))
            export PROMO_CLAUDE_HOME=\(quoted(home.hasSuffix("/") ? String(home.dropLast()) : home))
            export PROMO_CLAUDE_FALLBACK=\(quoted(fakeClaude))
            # login(1)'s "Last login" line goes before claude draws.
            [ -t 1 ] && printf '\\033[2J\\033[3J\\033[H'
            exec /usr/bin/python3 -I \(quoted(script.path(percentEncoded: false))) "$@"

            """
        let file = s.root.url.appending(path: "promo-claude", directoryHint: .notDirectory)
        try Data(program.utf8).write(to: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// Starts each workspace with its task, as an agent's `create_workspaces` does; health-endpoint's change committed.
    private static func startAgents(_ project: ProjectStore, s: ScenarioContext) async throws -> [Agent: WorkspaceModel]
    {
        var found: [Agent: WorkspaceModel] = [:]
        for agent in Agent.allCases {
            try await s.step("Start \(agent.name) with its task", within: .seconds(60)) {
                await project.newWorkspace(
                    NewWorkspaceRequest(
                        branchType: agent.type,
                        branchName: agent.name,
                        agent: .claude,
                        task: agent.task,
                        startsWithTask: true
                    )
                )
            } expect: {
                let workspace = try s.found(
                    project.workspaces.first { $0.branch == "\(agent.type)/\(agent.name)" },
                    "the workspace \(agent.name)",
                    got: "\(project.workspaces.map { $0.branch ?? $0.folderName })"
                )
                let tab = try s.found(project.tab(for: workspace), "a tab of \(agent.name)")
                try s.check(tab.status == .working, "\(agent.name) at work", got: "\(tab.status)")
                found[agent] = workspace
            }
        }
        let health = try s.found(found[.health], "health-endpoint")
        try await s.prepare("health-endpoint's claude commits its work") {
            try await s.disk.commit(
                "Add GET /health with uptime and bookmark count",
                writing: ["bookmarks/app.py": PromoSample.healthApp, "tests/test_app.py": PromoSample.healthTest],
                in: health.path
            )
        }
        // health-endpoint ends and validate-urls asks in the film, at their cues.
        try await s.step("Wait for the agents to come to their cues, all at work", within: .seconds(60)) {
        } expect: {
            let tab = { (agent: Agent) in found[agent].flatMap { project.tab(for: $0) } }
            let reached = [(Agent.health, "Wrote 27 lines"), (.validation, "Read 36 lines"), (.pagination, "Running")]
            for (agent, words) in reached {
                let pane = try s.found(tab(agent)?.agentPane, "the claude of \(agent.name)")
                try s.check(try s.ui.screen(of: pane).contains(words), "\(agent.name) at “\(words)”", got: "not yet")
                let status = String(describing: tab(agent)?.status)
                try s.check(tab(agent)?.status == .working, "\(agent.name) at work", got: status)
            }
        }
        return found
    }

    /// Opens api in the window of bookmarks with a claude tab in its main, given its task; it works until the film
    /// lets it ask.
    private static func openApi(_ window: NSWindow, s: ScenarioContext) async throws -> (ProjectStore, TabModel) {
        let opened = try await s.openProject(apiFolder)
        try s.check(opened === window, "api opened in the window of bookmarks", got: opened.title)
        let api = try s.ui.project(at: apiFolder)
        var made: TabModel?
        try await s.step("Choose File › New Claude Tab in api", within: .seconds(30)) {
            try s.user.choose("File", "New \(AgentKind.defaultAgent.name.capitalized) Tab", in: window)
        } expect: {
            made = try s.found(api.activeTab.flatMap { $0.agentPane != nil ? $0 : nil }, "a claude tab")
        }
        let tab = try s.found(made, "the claude tab of api")
        let pane = try s.found(tab.agentPane, "its claude")
        try await s.step("Wait for claude's prompt in api", within: .seconds(30)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("? for shortcuts"), "claude at its prompt", got: s.tail(screen))
        }
        try await s.step("Give api's claude its task", within: .seconds(30)) {
            try s.ui.terminal(of: pane).sendText(apiTask, submit: true)
        } expect: {
            try s.check(tab.status == .working, "api's claude at work", got: "\(tab.status)")
        }
        return (api, tab)
    }

    /// Puts a few tasks on api's backlog, as its user did before.
    private static func fillApiBacklog(_ api: ProjectStore, s: ScenarioContext) async throws {
        var backlog: BacklogStore?
        try await s.step("Wait for api's backlog", within: .seconds(30)) {
        } expect: {
            let store = try s.found(api.rootBacklog, "the backlog of api")
            try s.check(store.isLoaded, "the backlog read", got: "not yet")
            backlog = store
        }
        let store = try s.found(backlog, "the backlog of api")
        try await s.prepare("api's backlog has a few tasks from before") {
            for task in apiBacklog { try store.add(title: task.title, label: task.label) }
        }
    }

    /// Makes api's automation as its form does, and waits for the Inbox to have read its folder: an item that comes
    /// after that has its notice.
    private static func makeAutomation(s: ScenarioContext) async throws -> Automation {
        let automation = Automation(
            id: UUID(),
            name: automationName,
            projectPath: FilePaths.plainPath(of: apiFolder)
        )
        try await s.prepare("api has the automation \(automationName)") {
            _ = try await s.app.store.automations.create(automation, prompt: "Check the dependencies for updates.")
        }
        try await s.step("Wait for the Inbox to read its folder", within: .seconds(30)) {
        } expect: {
            try s.check(s.app.store.inbox.isLoaded, "the Inbox read", got: "not yet")
        }
        return automation
    }

    /// Leaves in the Inbox the report of a run of api's automation, as the background program does when it ends.
    static func reportRun(of automation: Automation, s: ScenarioContext) async throws -> InboxItem {
        let inbox = s.app.store.inbox
        let item = InboxItem(
            id: UUID(),
            automationID: automation.id,
            automationName: automation.name,
            projectPath: automation.projectPath,
            runID: UUID(),
            sessionID: UUID().uuidString.lowercased(),
            createdAt: Date(),
            title: report.title,
            body: report.body,
            kind: .report(plan: report.tasks, startedTasks: []),
            durationSeconds: 48,
            tokens: AutomationTokens(input: 9_200, output: 1_100)
        )
        try await s.prepare("A run of \(automation.name) ends and leaves its report") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            try folder.write(item)
            await inbox.reload()
        }
        return item
    }

    /// Opens Scratch with ⌘J over the middle of the window, waits for its claude and hides it again from the rail.
    private static func readyScratch(_ window: NSWindow, s: ScenarioContext) async throws -> NSWindow {
        let scratch = s.app.store.scratch
        let panel = try s.found(
            NSApp.windows.first { $0.windowController is ScratchWindowController },
            "the Scratch window"
        )
        try await s.step("Press ⌘J (Scratch)", within: .seconds(30)) {
            try s.user.press("j", .command, in: window)
        } expect: {
            try s.check(scratch.isShown && panel.isVisible, "the Scratch window on screen", got: "hidden")
            _ = try s.found(scratch.pane, "the Scratch agent")
        }
        try await s.prepare("The user makes Scratch smaller, over the middle of the window") {
            let main = window.frame
            let frame = NSSize(width: 900, height: 520)
            let origin = NSPoint(x: main.midX - frame.width / 2, y: main.midY - frame.height / 2 + 30)
            panel.setFrame(NSRect(origin: origin, size: frame), display: true)
            // Kept as where the user left it: shown again, it opens there, not on whichever screen is in front.
            let kept = ScratchWindowSavedFrame(x: origin.x, y: origin.y, width: frame.width, height: frame.height)
            s.app.store.moveScratchWindow(to: kept)
        }
        let pane = try s.found(scratch.pane, "the Scratch agent")
        try await s.step("Wait for claude's prompt in Scratch", within: .seconds(30)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("mode on"), "claude at its prompt", got: s.tail(screen))
        }
        // ⌘J hides Scratch only while it has the keyboard, which a scenario's window never gets: its rail icon does.
        try await s.step("Click Scratch in the rail to hide it") {
            try s.user.press(try s.ui.railButton("Scratch", in: window))
        } expect: {
            try s.check(!scratch.isShown, "Scratch hidden", got: "shown")
        }
        return panel
    }

    /// Opens Review of health-endpoint once, so what it asks the first time is answered before the film.
    private static func visitReview(_ site: Site, s: ScenarioContext) async throws {
        let health = try s.found(site.workspaces[.health], "health-endpoint")
        let tab = try s.found(site.project.tab(for: health), "the tab of health-endpoint")
        try await s.prepare("The user clicks health-endpoint in the sidebar") {
            site.project.activate(tab)
        }
        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: site.window)
        } expect: {
            try s.check(site.project.mode == .review, "the Review mode", got: "\(site.project.mode)")
            _ = try s.ui.changedFileRow("bookmarks/app.py", in: site.window)
        }
        try await Task.sleep(for: .seconds(2))
        try await SiteShotsScenario.dismissLanguageServers(in: site.window, s: s)
    }

    /// Holds the window's notices from now to the end of the film, as a pointer resting on them does.
    private static var noticeHold: Task<Void, Never>?

    private static func holdNotices(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("The pointer rests on the notices: one that comes stays until it is answered") {
            let place = try s.found(NoticeStack.of(window)?.place, "the notice stack of the window")
            let center = s.app.store.noticeCenter
            // The stack lets go of the hold whenever it lays out without the real pointer over it: held again and
            // again.
            noticeHold?.cancel()
            noticeHold = Task { @MainActor in
                while !Task.isCancelled {
                    center.hold(place)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    /// Clicks the project tab `name` in the title bar, as the user does.
    static func selectProject(_ name: String, in window: NSWindow, s: ScenarioContext, timeline: FilmTimeline?)
        async throws
    {
        try await s.step("Click the project tab \(name) in the title bar") {
            let point = try ProjectSwitchFocusScenario.tabSpot(name, in: window, s: s)
            timeline?.click(at: point)
            try s.user.click(at: point, in: window)
        } expect: {
            let shown = (window.windowController as? ProjectWindowController)?.project
            try s.check(shown?.project.name == name, "\(name) shown in the window", got: window.title)
        }
    }
}

/// The files of the film's projects beside ``SiteSample``.
enum PromoSample {
    static let page = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Bookmarks</title>
        </head>
        <body>
          <h1>Bookmarks</h1>
          <ul id="list"></ul>
          <form id="add">
            <input name="url" type="url" placeholder="https://" required>
            <input name="title" placeholder="Title">
            <button>Add</button>
          </form>
          <script>
            const list = document.getElementById("list");
            const form = document.getElementById("add");

            function show(bookmarks) {
              list.replaceChildren(...bookmarks.map((bookmark) => {
                const item = document.createElement("li");
                const link = document.createElement("a");
                link.href = bookmark.url;
                link.textContent = bookmark.title || bookmark.url;
                item.append(link);
                return item;
              }));
            }

            async function load() {
              const response = await fetch("/bookmarks");
              show(await response.json());
            }

            form.addEventListener("submit", async (event) => {
              event.preventDefault();
              const body = JSON.stringify(Object.fromEntries(new FormData(form)));
              await fetch("/bookmarks", { method: "POST", body });
              form.reset();
              load();
            });

            load();
          </script>
        </body>
        </html>

        """

    static let healthApp = SiteSample.app
        .replacing("import json\n", with: "import json\nimport time\n")
        .replacing("store = Store()\n", with: "store = Store()\nstarted = time.monotonic()\n")
        .replacing(
            "        if self.path == \"/bookmarks\":\n",
            with: """
                        if self.path == "/health":
                            self.reply(200, {
                                "status": "ok",
                                "uptime_seconds": int(time.monotonic() - started),
                                "bookmarks": len(store.all()),
                            })
                        elif self.path == "/bookmarks":

                """
        )

    static let healthTest = """
        import json
        import threading
        import unittest
        from http.server import HTTPServer
        from urllib.request import urlopen

        from bookmarks.app import Handler


        class HealthTest(unittest.TestCase):
            def setUp(self) -> None:
                self.server = HTTPServer(("127.0.0.1", 0), Handler)
                threading.Thread(target=self.server.serve_forever, daemon=True).start()

            def tearDown(self) -> None:
                self.server.shutdown()

            def test_health_reports_ok(self) -> None:
                port = self.server.server_address[1]
                with urlopen(f"http://127.0.0.1:{port}/health") as response:
                    body = json.load(response)
                self.assertEqual(body["status"], "ok")
                self.assertIn("uptime_seconds", body)


        if __name__ == "__main__":
            unittest.main()

        """

    static let api = """
        \"\"\"The JSON API the bookmarks mobile client talks to.\"\"\"
        import json
        from http.server import BaseHTTPRequestHandler, HTTPServer


        def health() -> dict:
            return {"status": "ok"}


        ROUTES = {"/health": health}


        class Handler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                route = ROUTES.get(self.path)
                if route is None:
                    self.reply(404, {"error": "not found"})
                else:
                    self.reply(200, route())

            def reply(self, status: int, body: object) -> None:
                payload = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(payload)


        if __name__ == "__main__":
            HTTPServer(("127.0.0.1", 8100), Handler).serve_forever()

        """

    static let apiReadme = "# api\n\nThe JSON API the bookmarks mobile client talks to.\n"
}
#endif
