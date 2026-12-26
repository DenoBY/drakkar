import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

struct FakeFinder: AgentProjectFinder {
    var found: [AgentProject] = []
    func projects() async -> [AgentProject] { found }
}

@MainActor
@Suite("Welcome")
struct WelcomeStoreTests {
    private func project(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    @Test("Groups come first in their order, then ungrouped projects; a folded group hides its projects")
    func groupedRows() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [
            Project(root: project("/p/a")), Project(root: project("/p/b"), group: "Clients"),
            Project(root: project("/p/c"), group: "Work"),
        ]
        store.knownProjects.groups = [ProjectGroup(name: "Work"), ProjectGroup(name: "Clients")]
        let welcome = WelcomeStore(app: store, finder: FakeFinder(), home: project("/Users/me"))
        #expect(names(welcome.rows) == ["[Work]", "c", "[Clients]", "b", "a"])
        welcome.toggleGroup("Work")
        #expect(names(welcome.rows) == ["[Work]", "[Clients]", "b", "a"])
        welcome.query = "c"
        #expect(names(welcome.rows) == ["[Work]", "c"])
        store.knownProjects.all.append(Project(root: project("/p/d"), group: "Work"))
        #expect(welcome.projectCount(inGroup: "Work") == 2)
    }

    @Test("In a group and among the ungrouped, the last opened come first; the never opened keep their order, last")
    func rowsByLastOpened() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        let earlier = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        store.knownProjects.all = [
            Project(root: project("/p/old-1"), group: "Work"),
            Project(root: project("/p/earlier"), group: "Work", lastOpened: earlier),
            Project(root: project("/p/old-2"), group: "Work"),
            Project(root: project("/p/later"), group: "Work", lastOpened: later),
            Project(root: project("/p/free-earlier"), lastOpened: earlier),
            Project(root: project("/p/free-later"), lastOpened: later),
        ]
        store.knownProjects.groups = [ProjectGroup(name: "Work")]
        let welcome = WelcomeStore(app: store, finder: FakeFinder(), home: project("/Users/me"))
        #expect(
            names(welcome.rows) == [
                "[Work]", "later", "earlier", "old-1", "old-2", "free-later", "free-earlier",
            ]
        )
        welcome.query = "earlier"
        #expect(names(welcome.rows) == ["[Work]", "earlier", "free-earlier"])
    }

    @Test("Opening a project notes when, also one already open; name and group stay")
    func openingNotesTheTime() async {
        let harness = Harness()
        let store = harness.store
        await store.start(launchDirectory: nil)
        store.knownProjects.all = [Project(root: harness.root, name: "renamed", group: "Work")]
        let first = Date(timeIntervalSince1970: 1_000)
        store.now = { first }
        await store.open(harness.root)
        #expect(store.knownProjects.knownProject(at: harness.root)?.lastOpened == first)
        let second = Date(timeIntervalSince1970: 2_000)
        store.now = { second }
        await store.open(harness.root)
        let known = store.knownProjects.knownProject(at: harness.root)
        #expect(known?.lastOpened == second)
        #expect(known?.name == "renamed")
        #expect(known?.group == "Work")
        #expect(store.stateKeeper.snapshot().projects.first?.lastOpened == second)
    }

    @Test("Deleting a group moves its projects to the top level; renaming refuses a taken name")
    func groupEdits() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: project("/p/a")), Project(root: project("/p/b"))]
        let name = store.knownProjects.addGroup("  ", moving: project("/p/a"))
        #expect(name == "New group")
        #expect(store.knownProjects.addGroup("New group") == "New group 2")
        #expect(!store.knownProjects.renameGroup("New group", to: "New group 2"))
        #expect(store.knownProjects.renameGroup("New group", to: "Clients"))
        #expect(store.knownProjects.knownProject(at: project("/p/a"))?.group == "Clients")
        store.knownProjects.deleteGroup("Clients")
        #expect(store.knownProjects.knownProject(at: project("/p/a"))?.group == nil)
        #expect(store.knownProjects.groupNames == ["New group 2"])
    }

    @Test("New group… from a project shows the name field with the project inside, then files it there")
    func newGroupFromProject() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: project("/p/a")), Project(root: project("/p/b"))]
        let welcome = WelcomeStore(app: store, finder: FakeFinder(), home: project("/Users/me"))
        welcome.beginNewGroup(.project(project("/p/b")))
        #expect(names(welcome.rows) == ["+1", "b", "a"])
        welcome.commitNewGroup("Side")
        #expect(names(welcome.rows) == ["[Side]", "b", "a"])
    }

    @Test("Opening a project keeps the name and group it has on Welcome")
    func openKeepsWelcomeEntry() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let store = harness.store
        store.knownProjects.all = [Project(root: harness.root, name: "renamed", group: "Work")]
        await store.open(harness.root)
        #expect(store.knownProjects.all.count == 1)
        #expect(store.knownProjects.all.first?.name == "renamed")
        #expect(store.knownProjects.all.first?.group == "Work")
    }

    @Test("Closing a window keeps its tabs for Welcome; opening the project brings them back")
    func closedTabsComeBack() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let window = try #require(harness.store.appWindows.windows.first)
        harness.store.appWindows.closeWindow(window)
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(), home: project.project.root)
        guard case .project(let row) = welcome.rows.first else {
            Issue.record("expected a project row")
            return
        }
        #expect(row.tabs.count == 1)
        #expect(row.restoreNote == "Opens with the tabs it had when you closed it")
        let reopened = await harness.store.opened(harness.root)
        #expect(reopened.tabs.count == 1)
        #expect(harness.store.knownProjects.savedLayout(for: harness.root) == nil)
    }

    @Test("Workspace settings from Welcome open a project only when its folder is on disk; a gone one says so")
    func workspaceSettingsOfGoneFolder() async throws {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(), home: project("/Users/me"))

        #expect(await welcome.projectForSettings(project("/p/gone")) == nil)
        let told = harness.store.noticeCenter.stack(in: .welcome).map(\.content)
        #expect(told == [.welcome("gone is not on disk any more")])
        #expect(harness.store.appWindows.projects.isEmpty)

        let opened = try #require(await welcome.projectForSettings(harness.root))
        #expect(await welcome.projectForSettings(harness.root) === opened)
    }

    @Test("A tab's age is its panes' last activity, not their start, and it stays once the project closes")
    func tabAge() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.orderedPanes.first)
        pane.terminalTitle = "~/Projects/app"
        pane.terminalTitle = "~/Projects/app/Sources"
        #expect(pane.lastActivity == nil)
        let started = try #require(pane.shell.firstTitle)
        pane.shell.firstTitle = (started.generation, started.date.addingTimeInterval(-10))
        pane.terminalTitle = "swift build"
        let worked = try #require(pane.lastActivity)
        let window = try #require(harness.store.appWindows.windows.first)
        harness.store.appWindows.closeWindow(window)
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(), home: project.project.root)
        guard case .project(let row) = welcome.rows.first else {
            Issue.record("expected a project row")
            return
        }
        #expect(row.tabs.map(\.lastActivity) == [worked])
        let reopened = await harness.store.opened(harness.root)
        #expect(reopened.tabs.flatMap(\.orderedPanes).map(\.lastActivity) == [worked])
    }

    @Test("A restored claude that retitles itself as its session loads keeps the tab's saved age")
    func resumedClaudeTitleKeepsAge() {
        let saved = Date(timeIntervalSinceNow: -3600)
        let pane = PaneModel(kind: .claude, directory: URL(filePath: "/tmp/app", directoryHint: .isDirectory))
        pane.lastActivity = saved
        pane.isQuietAfterRestore = true
        pane.terminalTitle = "✳ Claude Code"
        pane.shell.firstTitle = (pane.generation, Date(timeIntervalSinceNow: -10))
        pane.terminalTitle = "✳ Fix the reattach test"
        #expect(pane.lastActivity == saved)
    }

    @Test("A project whose tabs were all closed opens with none from Welcome Open and from the picker")
    func allTabsClosedStayClosed() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        project.tabState.requestClose(project.tabState.newTab(.shell))
        #expect(project.tabs.isEmpty)
        harness.store.appWindows.closeWindow(try #require(harness.store.appWindows.windows.first))
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(), home: project.project.root)

        await welcome.open(harness.root)
        let opened = try #require(harness.store.appWindows.project(at: harness.root))
        #expect(opened.tabs.isEmpty)
        #expect(opened.activeTabID == nil)
        #expect(opened.viewState.mode == .workspaces)
        harness.store.appWindows.select(opened)
        opened.viewState.show(.workspaces)
        #expect(opened.tabs.isEmpty)

        let window = try #require(harness.store.appWindows.window(of: opened))
        let other = await harness.store.opened(self.project("/p/other"), in: window)
        harness.store.appWindows.closeProject(opened)
        #expect(await welcome.openRecent(harness.root, in: try #require(harness.store.appWindows.window(of: other))))
        let reopened = try #require(harness.store.appWindows.project(at: harness.root))
        #expect(reopened.tabs.isEmpty)
        #expect(reopened.activeTabID == nil)
    }

    @Test("Closing a project tab keeps its tabs for Welcome and shows the project next to it")
    func closeProjectTab() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let first = await harness.open()
        first.tabState.newTab(.shell)
        let window = try #require(harness.store.appWindows.window(of: first))
        let second = await harness.store.opened(project("/p/second"), in: window)
        second.tabState.newTab(.shell)
        let third = await harness.store.opened(project("/p/third"), in: window)
        harness.store.appWindows.select(second)
        harness.store.appWindows.closeProject(second)
        #expect(window.projects.map(\.id) == [first.id, third.id])
        #expect(window.selectedProject === third)
        #expect(second.tabs.isEmpty)
        #expect(harness.store.knownProjects.savedLayout(for: second.project.root) != nil)
        harness.store.appWindows.closeProject(third)
        #expect(window.selectedProject === first)
        #expect(harness.store.appWindows.windows.count == 1)
    }

    @Test("Closing a project tab asks while one of its agents is busy and closes at once when they are idle")
    func closeProjectWithBusyAgent() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        let window = try #require(harness.store.appWindows.window(of: project))
        let other = await harness.store.opened(self.project("/p/other"), in: window)
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let pane = try #require(tab.agentPane)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        let places = harness.store.busyPlaces(in: project)
        let place = BusyPlace(
            project: project.project.name,
            name: project.mainName,
            kind: .yourFolder,
            agent: .claude,
            agents: 1,
            status: .working
        )
        #expect(places == [place])
        #expect(harness.store.busyPlaces(in: other).isEmpty)
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        #expect(harness.store.busyPlaces(in: project).isEmpty)
    }

    @Test("Busy agents in two tabs of one place are one place, counted, with the most important status")
    func busyAgentsOfOnePlace() async throws {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        let tabs = [project.tabState.newTab(.claude), project.tabState.newTab(.claude)]
        #expect(await eventually { tabs.allSatisfy { $0.agentPane?.command != nil } })
        let panes = try tabs.map { try #require($0.agentPane) }
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: panes[0].hookSession, agentID: panes[0].agentID)
        )
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: panes[1].hookSession, agentID: panes[1].agentID)
        )
        let places = harness.store.busyPlaces(in: project)
        #expect(places.map(\.agents) == [2])
        #expect(places.map(\.status) == [.needsYou])
    }

    @Test("Closing the last project tab of a window closes the window; its tabs come back on open")
    func closeLastProjectTab() async {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let project = await harness.open()
        project.tabState.newTab(.shell)
        harness.store.appWindows.closeProject(project)
        #expect(harness.store.appWindows.windows.isEmpty)
        #expect(project.tabs.isEmpty)
        let reopened = await harness.store.opened(harness.root)
        #expect(reopened.tabs.count == 1)
    }

    @Test("Tabs of a closed project are saved and listed again on the next launch, also with Show Welcome")
    func closedTabsSurviveRelaunch() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let window = try #require(harness.store.appWindows.windows.first)
        harness.store.appWindows.closeWindow(window)
        // Quits as the app does: a save of this run still under way would land after the state the relaunch reads.
        await harness.store.shutdown()
        let saved = try #require(harness.appState.saved.withLock { $0 })
        #expect(saved.closedProjects.count == 1)
        harness.settings.current.withLock { $0.onStart = .welcome }
        let relaunched = AppStore(
            services: harness.store.services,
            thisMac: .inProcess(),
            commandShortcut: { _, _ in nil }
        )
        await relaunched.start(launchDirectory: nil)
        #expect(relaunched.appWindows.windows.isEmpty)
        let layout = try #require(relaunched.knownProjects.savedLayout(for: harness.root))
        #expect(layout.workspaces.flatMap(\.tabs).count == 1)
        let reopened = await relaunched.opened(harness.root)
        #expect(reopened.tabs.count == 1)
    }

    @Test("Found folders skip Scratch's default folder, but not a folder the user chose for it")
    func foundSkipsScratchFolder() async {
        let support = project("/Users/me/support")
        let harness = Harness(supportFolder: support)
        await harness.store.start(launchDirectory: nil)
        var settings = harness.store.settings
        settings.scratch.folder = "/Users/me/notes"
        await harness.store.appSettings.save(settings)
        let found = [harness.store.scratch.defaultFolder, project("/Users/me/notes")].map {
            AgentProject(folder: $0, agent: .claude, sessions: 1, lastActivity: Date())
        }
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(found: found), home: project("/Users/me"))
        await welcome.refresh()
        #expect(welcome.found.map(\.folder.lastPathComponent) == ["notes"])
    }

    @Test("Found folders skip home and listed projects; paths show ~ for home")
    func foundFolders() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let home = project("/Users/me")
        harness.store.knownProjects.all = [Project(root: project("/Users/me/known"))]
        let found = ["/Users/me", "/Users/me/known", "/Users/me/new"].map {
            AgentProject(folder: project($0), agent: .claude, sessions: 1, lastActivity: Date())
        }
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(found: found), home: home)
        await welcome.refresh()
        #expect(welcome.found.map(\.folder.lastPathComponent) == ["new"])
        #expect(welcome.displayPath("/Users/me/new") == "~/new")
    }

    @Test("Without an agent the first run asks to install one; a wrong path is told, and one installed later is found")
    func firstRunWithoutAgents() async {
        let harness = Harness()
        harness.locator.missing.withLock { $0 = true }
        await harness.store.start(launchDirectory: nil)
        let found = [AgentProject(folder: project("/p/a"), agent: .claude, sessions: 1, lastActivity: Date())]
        let welcome = WelcomeStore(app: harness.store, finder: FakeFinder(found: found), home: project("/Users/me"))
        await welcome.refresh()
        #expect(welcome.firstRunAgents == .missing)
        #expect(welcome.firstRunFound.isEmpty)
        #expect(welcome.wrongPath(of: .claude) == nil)
        await welcome.useAgent(.claude, at: "/Users/me/notes.txt")
        #expect(welcome.firstRunAgents == .missing)
        #expect(welcome.wrongPath(of: .claude) == "/Users/me/notes.txt")
        harness.locator.missing.withLock { $0 = false }
        await welcome.lookForMissingAgents()
        #expect(welcome.firstRunAgents == .installed([.claude]))
        #expect(welcome.firstRunFound.map(\.folder.lastPathComponent) == ["a"])
        #expect(welcome.wrongPath(of: .claude) == nil)
    }

    @Test("With one agent installed the first run counts only its sessions, and lists only its folders")
    func firstRunOfOneAgent() async {
        let harness = Harness()
        await harness.store.start(launchDirectory: nil)
        let now = Date()
        var both = AgentProject(
            folder: project("/p/both"),
            agent: .claude,
            sessions: 2,
            lastActivity: now.addingTimeInterval(-600)
        )
        both.add(AgentProject(folder: both.folder, agent: .codex, sessions: 5, lastActivity: now))
        let own = AgentProject(
            folder: project("/p/own"),
            agent: .claude,
            sessions: 1,
            lastActivity: now.addingTimeInterval(-60)
        )
        let other = AgentProject(folder: project("/p/other"), agent: .codex, sessions: 9, lastActivity: now)
        let finder = FakeFinder(found: [both, other, own])
        let welcome = WelcomeStore(app: harness.store, finder: finder, home: project("/Users/me"))
        #expect(welcome.firstRunFound.isEmpty)
        await welcome.refresh()
        #expect(welcome.firstRunFound.map(\.folder.lastPathComponent) == ["own", "both"])
        #expect(welcome.firstRunFound.map(\.sessions) == [1, 2])
    }

    @Test("Initials take the first letters of up to two words")
    func initials() {
        #expect(WelcomeStore.initials(of: "kitty-config") == "KC")
        #expect(WelcomeStore.initials(of: "drakkar") == "D")
        #expect(WelcomeStore.initials(of: "shop_api_v2") == "SA")
    }

    @Test("Quitting asks only while a claude agent works or waits, and only when the setting is on")
    func quitConfirmation() async throws {
        let harness = Harness()
        let project = await harness.open()
        #expect(!harness.store.shouldConfirmQuit)
        project.tabState.newTab(.claude)
        let pane = try #require(project.tabs.last?.agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(harness.store.busyPlaces.map(\.status) == [.working])
        #expect(harness.store.shouldConfirmQuit)
        await harness.store.appSettings.stopAskingBeforeQuit()
        #expect(!harness.store.shouldConfirmQuit)
    }

    private func names(_ rows: [WelcomeRow]) -> [String] {
        rows.map { row in
            switch row {
            case .group(let group): "[\(group.name)]"
            case .newGroup(let count): "+\(count)"
            case .project(let project): project.name
            }
        }
    }
}
