import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

private let now = Date(timeIntervalSince1970: 1_791_900_000)

/// Claude Code's real session store whose next listing first runs a step of the test, as other work
/// would on the main actor while the transcripts are read.
private final class GatedSessions: SessionStore, Sendable {
    let inner: ClaudeSessionStore
    let duringListing = Mutex<(@MainActor @Sendable () async -> Void)?>(nil)

    init(home: ClaudeHome) {
        inner = ClaudeSessionStore(home: home, watcher: FakeWatcher())
    }

    func sessions(in scope: SessionScope) async -> [SessionSummary] {
        let step = duringListing.withLock { step in
            defer { step = nil }
            return step
        }
        if let step { await step() }
        return await inner.sessions(in: scope)
    }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> { inner.sessionUpdates(in: scope) }
    func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] {
        try await inner.transcript(at: file)
    }
    func followTranscript(at file: URL) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        inner.followTranscript(at: file)
    }
    func liveSessions() async -> [LiveSession] { await inner.liveSessions() }
    func liveSessionUpdates() -> AsyncStream<[LiveSession]> { inner.liveSessionUpdates() }
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        try await inner.rename(session, to: title)
    }
    func moveTranscript(of sessionID: String, from source: URL, to destination: URL) async throws(SessionStoreError) {
        try await inner.moveTranscript(of: sessionID, from: source, to: destination)
    }
}

extension DiskWorkspaces {
    /// Leaves a transcript as Claude Code writes it for a session that ran in `folder`.
    fileprivate func transcript(
        _ id: String,
        in folder: URL,
        branch: String?,
        hoursAgo: Double,
        entrypoint: String = "cli"
    ) throws {
        let cwd = Self.realPath(folder)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let time = formatter.string(from: now.addingTimeInterval(-hoursAgo * 3600))
        var record: [String: Any] = [
            "type": "user", "uuid": "u-\(id)", "timestamp": time, "cwd": cwd, "entrypoint": entrypoint,
            "sessionId": id, "message": ["role": "user", "content": "Task \(id)"],
        ]
        if let branch { record["gitBranch"] = branch }
        let line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        let file = claudeHome.projects
            .appending(path: ProjectFolderName.encode(cwd), directoryHint: .isDirectory)
            .appending(path: "\(id).jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (line + Data("\n".utf8)).write(to: file)
    }

    /// Registers `session` as run by a live Claude Code, this test process standing in for it.
    fileprivate func liveSession(_ session: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: claudeHome.sessions, withIntermediateDirectories: true)
        let pid = getpid()
        let json =
            #"{"pid":\#(pid),"sessionId":"\#(session)","cwd":"\#(Self.realPath(folder))","status":"busy","kind":"interactive"}"#
        try Data(json.utf8).write(to: claudeHome.sessions.appending(path: "\(pid).json"))
    }
}

/// The row menu of a sidebar row without tabs on real repositories and Claude Code's real session
/// files: what it lists, what its items open, and that nothing opens a tab by itself.
@Suite("Row menu end to end", .serialized)
@MainActor
struct RowMenuEndToEndTests {
    private func disk(repositories: [String] = ["repo"]) async throws -> DiskWorkspaces {
        let disk = try await DiskWorkspaces(repositories: repositories) {
            ClaudeSessionStore(home: $0, watcher: FakeWatcher())
        }
        await disk.app.start(launchDirectory: nil)
        return disk
    }

    /// A workspace `feature/login` whose shell tab is closed again.
    private func workspaceWithoutTabs(in project: ProjectStore, disk: DiskWorkspaces) async throws -> WorkspaceModel {
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        for tab in project.tabs(for: workspace) { project.close(tab, answer: .stop) }
        #expect(project.tab(for: workspace) == nil)
        return workspace
    }

    @Test("A workspace row without tabs lists its five newest resumable sessions and opens nothing by itself")
    func workspaceRow() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        let branch = try #require(workspace.branch)
        for index in 1...7 {
            try disk.transcript("w\(index)", in: workspace.path, branch: branch, hoursAgo: Double(index))
        }
        try disk.transcript("deeper", in: workspace.path.appending(path: "src"), branch: branch, hoursAgo: 3.5)
        try disk.transcript("sdk", in: workspace.path, branch: branch, hoursAgo: 0.1, entrypoint: "sdk-cli")
        try disk.transcript("live", in: workspace.path, branch: branch, hoursAgo: 0.2)
        try disk.liveSession("live", in: workspace.path)
        try disk.transcript("main", in: repo, branch: "main", hoursAgo: 0.3)
        // The main checkout was on the workspace's branch once: All N sessions… counts it, CONTINUE does not.
        try disk.transcript("main-on-branch", in: repo, branch: branch, hoursAgo: 0.4)

        let tabs = project.tabs.count
        let menu = try #require(await project.clickRow(workspace, now: now))
        #expect(project.tabs.count == tabs)
        #expect(project.tab(for: workspace) == nil)
        #expect(menu.workspacePath == workspace.path)
        // Newest first: the menu preselects the first one, which Enter continues.
        #expect(menu.sessions.map(\.id) == ["w1", "w2", "w3", "deeper", "w4"])
        #expect(menu.sessions.first?.note == "1h · 1 msg")
        #expect(menu.sessionsFilter == .branch(branch))
        #expect(menu.total == 10)

        let first = try #require(menu.sessions.first)
        project.continueSession(first)
        let tab = try #require(project.tab(for: workspace))
        #expect(project.activeTab === tab)
        let pane = try #require(tab.agentPane)
        #expect(pane.directory.standardizedFileURL == workspace.path.standardizedFileURL)
        #expect(await eventuallyOnDisk { pane.command != nil })
        #expect(pane.command?.command?.contains("--resume w1") == true)

        // A row with a tab: the click brings it forward and shows no menu.
        project.newTab(.shell)
        #expect(project.activeTab !== tab)
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.activeTab === tab)
        #expect(project.tabs(for: workspace).count == 1)

        // The resumed session runs in a pane now: the menu of another click leaves it out.
        project.close(tab, answer: .stop)
        let again = try #require(await project.clickRow(workspace, now: now))
        #expect(!again.sessions.map(\.id).contains("live"))
        #expect(again.sessions.count == 5)
    }

    @Test("The main row brings its last tab forward; without tabs its menu lists the checkout's sessions only")
    func mainRow() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("root", in: repo, branch: "main", hoursAgo: 2)
        try disk.transcript("newer", in: repo, branch: "main", hoursAgo: 1)
        try disk.transcript("ws", in: workspace.path, branch: workspace.branch, hoursAgo: 0.5)

        let first = project.newTab(.shell)
        let second = project.newTab(.shell)
        project.activate(first)
        let wsTab = project.openNewTabForTest(.shell, in: workspace)
        #expect(project.activeTab === wsTab)
        #expect(await project.clickRow(project.main, now: now) == nil)
        #expect(project.activeTab === first)

        for tab in project.mainTabs { project.close(tab, answer: .stop) }
        #expect(second.workspacePath == project.main.path)
        let menu = try #require(await project.clickRow(project.main, now: now))
        #expect(project.mainTabs.isEmpty)
        #expect(menu.sessions.map(\.id) == ["newer", "root"])
        #expect(menu.sessionsFilter == .branch("main"))
        #expect(menu.total == 2)

        // 1 is New claude tab, 2 New shell tab; each opens a tab of its own in the checkout.
        project.openNewTab(.claude, in: project.main)
        #expect(project.mainTabs.count == 1)
        #expect(project.activeTab?.agentPane?.kind == .claude)
        let claude = try #require(project.activeTab?.agentPane)
        #expect(await eventuallyOnDisk { claude.command != nil })
        #expect(claude.command?.command?.contains("--resume") == false)
        project.openNewTab(.shell, in: project.main)
        #expect(project.mainTabs.map { $0.orderedPanes.map(\.kind) } == [[.claude], [.shell]])
        #expect(project.mainTabs.allSatisfy { $0.orderedPanes.first?.directory == project.main.path })
    }

    @Test("A row with several tabs brings forward the one shown last, a background one back to the strip")
    func rowWithTabs() async throws {
        let disk = try await disk()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let original = try #require(project.tab(for: workspace))
        let claude = try #require(project.split(.sideBySide, kind: .claude, in: original))
        let moved = try #require(project.move(claude, to: .newTabAfter(original.id)))
        #expect(project.tabs(for: workspace).count == 2)
        let mainTab = project.newTab(.shell)

        project.activate(original)
        project.activate(mainTab)
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.activeTab === original)

        project.activate(moved)
        project.activate(mainTab)
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.activeTab === moved)

        project.close(moved, answer: .keepRunning)
        #expect(!moved.isOpen)
        project.activate(mainTab)
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.activeTab === moved && moved.isOpen)

        project.close(moved, answer: .stop)
        project.activate(mainTab)
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.activeTab === original)
        #expect(project.tabs(for: workspace).count == 1)

        // The main row: its last shown tab, also from the background.
        let second = project.newTab(.shell)
        project.activate(mainTab)
        project.close(mainTab, answer: .keepRunning)
        project.activate(original)
        #expect(await project.clickRow(project.main, now: now) == nil)
        #expect(project.activeTab === mainTab && mainTab.isOpen)
        #expect(project.mainTabs.count == 2 && second.isOpen)
    }

    @Test("All N sessions… lists exactly the N sessions of the row's branch in the Sessions mode")
    func allSessions() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        let branch = try #require(workspace.branch)
        for index in 1...6 {
            try disk.transcript("w\(index)", in: workspace.path, branch: branch, hoursAgo: Double(index))
        }
        try disk.transcript("sdk", in: workspace.path, branch: branch, hoursAgo: 0.1, entrypoint: "sdk-cli")
        try disk.transcript("main", in: repo, branch: "main", hoursAgo: 0.3)
        try disk.transcript("main-on-branch", in: repo, branch: branch, hoursAgo: 0.4)

        let store = SessionsStore(project: project)
        // Every filter the user left on, the sdk toggle too: the list must hold the menu's N.
        store.filter = SessionFilter(text: "nothing matches", liveOnly: true, favouritesOnly: true, showsSDK: true)
        let menu = try #require(await project.clickRow(workspace, now: now))
        #expect(menu.total == 7)
        project.showSessions(of: menu)
        #expect(project.mode == .sessions)
        store.resume()
        defer { store.pause() }
        #expect(store.filter.branch == .branch(branch))
        #expect(await eventuallyOnDisk { store.listed?.rows.count == menu.total })
        #expect(Set(store.listed?.rows.map(\.summary.id) ?? []) == Set((1...6).map { "w\($0)" } + ["main-on-branch"]))
    }

    @Test("A child workspace's row lists the child's sessions, not its parent's; the parent's not the child's")
    func childRow() async throws {
        let disk = try await disk()
        let project = await disk.open(disk.repo())
        let parent = try await disk.newWorkspace(in: project, type: "feature", name: "login-redirect")
        let results = await project.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "Build the form", name: "form", type: "feature")]
        )
        let child = try #require(try? results.first?.get()).workspace
        #expect(project.children(of: parent).contains { $0 === child })
        for workspace in [parent, child] {
            for tab in project.tabs(for: workspace) { project.close(tab, answer: .stop) }
        }
        try disk.transcript("parent", in: parent.path, branch: parent.branch, hoursAgo: 2)
        try disk.transcript("child", in: child.path, branch: child.branch, hoursAgo: 1)

        let childMenu = try #require(await project.clickRow(child, now: now))
        #expect(childMenu.sessions.map(\.id) == ["child"])
        #expect(childMenu.sessionsFilter == .branch("feature/form"))
        let parentMenu = try #require(await project.clickRow(parent, now: now))
        #expect(parentMenu.sessions.map(\.id) == ["parent"])
        #expect(project.tab(for: child) == nil && project.tab(for: parent) == nil)

        project.continueSession(try #require(childMenu.sessions.first))
        let tab = try #require(project.tab(for: child))
        #expect(project.tab(for: parent) == nil)
        let pane = try #require(tab.agentPane)
        #expect(await eventuallyOnDisk { pane.command != nil })
        #expect(pane.command?.command?.contains("--resume child") == true)
    }

    @Test("A child living in another project: its row switches to that project, whose row click shows the menu")
    func childElsewhere() async throws {
        let disk = try await disk(repositories: ["backend", "frontend"])
        let backend = await disk.open(disk.repo("backend"))
        let frontend = await disk.open(disk.repo("frontend"))
        await backend.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                alsoIn: [AlsoIn(projectRoot: disk.repo("frontend"))]
            )
        )
        await backend.refreshGit()
        await frontend.refreshGit()
        let parent = try #require(backend.workspaces.first)
        let results = await backend.newChildWorkspaces(
            parent: parent,
            requests: [ChildWorkspaceRequest(task: "UI", name: "ui", type: "feature", repos: ["frontend"])]
        )
        let ui = try #require(try? results.first?.get()).workspace
        for tab in frontend.tabs(for: ui) { frontend.close(tab, answer: .stop) }
        try disk.transcript("ui-1", in: ui.path, branch: "feature/ui", hoursAgo: 1)
        try disk.transcript("backend-1", in: parent.path, branch: "feature/login", hoursAgo: 0.5)

        disk.app.select(backend)
        frontend.show(.review)
        let row = try #require(disk.app.childRows(of: parent, in: backend).first { $0.workspace === ui })
        #expect(row.isElsewhere && row.project === frontend)
        disk.app.handRowClick(row.workspace, to: row.project)
        #expect(disk.app.windows.first?.selectedProject === frontend)
        #expect(frontend.mode == .workspaces)
        #expect(disk.app.takeRowClick(in: backend) == nil)
        let handed = try #require(disk.app.takeRowClick(in: frontend))
        #expect(handed === ui)
        #expect(disk.app.takeRowClick(in: frontend) == nil)

        let tabs = frontend.tabs.count
        let menu = try #require(await frontend.clickRow(handed, now: now))
        #expect(frontend.tabs.count == tabs)
        #expect(menu.sessions.map(\.id) == ["ui-1"])
        #expect(menu.sessionsFilter == .branch("feature/ui"))
        frontend.continueSession(try #require(menu.sessions.first))
        let tab = try #require(frontend.tab(for: ui))
        #expect(frontend.activeTab === tab)
        let pane = try #require(tab.agentPane)
        #expect(await eventuallyOnDisk { pane.command != nil })
        #expect(pane.command?.command?.contains("--resume ui-1") == true)
    }

    @Test("Opening, closing and relaunching start no shell and resume no session by themselves")
    func noTabByItself() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        var project = await disk.open(repo)
        #expect(project.tabs.isEmpty)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("ws", in: workspace.path, branch: workspace.branch, hoursAgo: 1)
        try disk.transcript("root", in: repo, branch: "main", hoursAgo: 1)
        #expect(project.tabs.isEmpty)

        await disk.relaunch()
        project = try #require(disk.app.project(at: repo))
        #expect(project.tabs.isEmpty)
        #expect(project.activeTab == nil)
        let restored = try #require(project.listedWorkspace(at: workspace.path))
        #expect(project.tab(for: restored) == nil)

        disk.app.closeProject(project)
        project = await disk.open(repo)
        #expect(project.tabs.isEmpty)

        // A saved tab comes back alone: other rows stay without tabs.
        project.newTab(.shell)
        await disk.relaunch()
        project = try #require(disk.app.project(at: repo))
        #expect(project.tabs.map { $0.orderedPanes.map(\.kind) } == [[.shell]])
        #expect(project.tabs.first?.workspacePath == project.main.path)
        let again = try #require(project.listedWorkspace(at: workspace.path))
        #expect(project.tab(for: again) == nil)
        let menu = try #require(await project.clickRow(again, now: now))
        #expect(menu.sessions.map(\.id) == ["ws"])
    }

    @Test("A tab that appears or a workspace that goes while the sessions are read leaves no menu")
    func racesWhileReading() async throws {
        let gated = Mutex<GatedSessions?>(nil)
        let disk = try await DiskWorkspaces { home in
            let store = GatedSessions(home: home)
            gated.withLock { $0 = store }
            return store
        }
        await disk.app.start(launchDirectory: nil)
        let sessions = try #require(gated.withLock { $0 })
        let project = await disk.open(disk.repo())
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("ws", in: workspace.path, branch: workspace.branch, hoursAgo: 1)

        sessions.duringListing.withLock { $0 = { [weak project] in project?.openNewTab(.shell, in: workspace) } }
        #expect(await project.clickRow(workspace, now: now) == nil)
        #expect(project.tabs(for: workspace).count == 1)
        for tab in project.tabs(for: workspace) { project.close(tab, answer: .stop) }

        sessions.duringListing.withLock {
            $0 = { [weak project] in
                guard let project else { return }
                project.workspaces.removeAll { $0 === workspace }
            }
        }
        #expect(await project.clickRow(workspace, now: now) == nil)
        // New claude tab picked from a menu whose workspace is gone opens nothing.
        let tabs = project.tabs.count
        project.openNewTab(.claude, in: workspace)
        #expect(project.tabs.count == tabs)
    }
}

extension ProjectStore {
    /// A tab of `workspace` with one pane, as the row menu's New items open it.
    fileprivate func openNewTabForTest(_ kind: AgentKind, in workspace: WorkspaceModel) -> TabModel? {
        openNewTab(kind, in: workspace)
        return tab(for: workspace)
    }
}
