import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarState

private let now = Date(timeIntervalSince1970: 1_791_900_000)

extension DiskWorkspaces {
    /// Leaves a transcript as Claude Code writes it for a session that ran in `folder`.
    fileprivate func transcript(
        _ id: String,
        in folder: URL,
        branch: String?,
        hoursAgo: Double,
        entrypoint: String = "cli"
    ) throws {
        let cwd = PathKey.real(folder)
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
}

/// The row menu of a sidebar row without tabs on real repositories and Claude Code's real session
/// files: what its items open, and that nothing opens a tab by itself.
@Suite("Row menu end to end", .serialized)
@MainActor
struct RowMenuEndToEndTests {
    private func disk(repositories: [String] = ["repo"]) async throws -> DiskWorkspaces {
        let disk = try await DiskWorkspaces(repositories: repositories) {
            ClaudeSessions(home: ClaudeFolders(root: $0.root), watcher: FakeWatcher(), follower: FakeWatcher())
        }
        await disk.app.start(launchDirectory: nil)
        return disk
    }

    /// A workspace `feature/login` whose shell tab is closed again.
    private func workspaceWithoutTabs(in project: ProjectStore, disk: DiskWorkspaces) async throws -> WorkspaceModel {
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        for tab in project.tabs(for: workspace) { project.tabState.close(tab, answer: .stop) }
        #expect(project.tabState.tab(for: workspace) == nil)
        return workspace
    }

    @Test("A workspace row without tabs gets its menu and opens nothing by itself; with a tab, brings it forward")
    func workspaceRow() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        let branch = try #require(workspace.branch)
        try disk.transcript("w1", in: workspace.path, branch: branch, hoursAgo: 1)

        let tabs = project.tabs.count
        #expect(project.tabState.clickRow(workspace) == .opensMenu)
        #expect(project.tabs.count == tabs)
        #expect(project.tabState.tab(for: workspace) == nil)

        // A row with a tab: the click brings it forward and shows no menu.
        let tab = try #require(project.openNewTabForTest(.shell, in: workspace))
        project.tabState.newTab(.shell)
        #expect(project.activeTab !== tab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === tab)
        #expect(project.tabs(for: workspace).count == 1)
    }

    @Test("The main row brings its last tab forward; without tabs its menu's New items open tabs in the checkout")
    func mainRow() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("root", in: repo, branch: "main", hoursAgo: 2)
        try disk.transcript("newer", in: repo, branch: "main", hoursAgo: 1)
        try disk.transcript("ws", in: workspace.path, branch: workspace.branch, hoursAgo: 0.5)

        let first = project.tabState.newTab(.shell)
        let second = project.tabState.newTab(.shell)
        project.tabState.activate(first)
        let wsTab = project.openNewTabForTest(.shell, in: workspace)
        #expect(project.activeTab === wsTab)
        #expect(project.tabState.clickRow(project.main) == .showedTab)
        #expect(project.activeTab === first)

        for tab in project.mainTabs { project.tabState.close(tab, answer: .stop) }
        #expect(second.workspacePath == project.main.path)
        #expect(project.tabState.clickRow(project.main) == .opensMenu)
        #expect(project.mainTabs.isEmpty)

        // 1 is New claude tab, 2 New shell tab; each opens a tab of its own in the checkout.
        project.tabState.openNewTab(.claude, in: project.main)
        #expect(project.mainTabs.count == 1)
        #expect(project.activeTab?.agentPane?.kind == .claude)
        let claude = try #require(project.activeTab?.agentPane)
        #expect(await eventually { claude.command != nil })
        #expect(claude.command?.command?.contains("--resume") == false)
        project.tabState.openNewTab(.shell, in: project.main)
        #expect(project.mainTabs.map { $0.orderedPanes.map(\.kind) } == [[.claude], [.shell]])
        #expect(project.mainTabs.allSatisfy { $0.orderedPanes.first?.directory == project.main.path })
    }

    @Test("A row with several tabs brings forward the one shown last, a background one back to the strip")
    func rowWithTabs() async throws {
        let disk = try await disk()
        let project = await disk.open(disk.repo())
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "login")
        let original = try #require(project.tabState.tab(for: workspace))
        let claude = try #require(project.tabState.split(.sideBySide, kind: .claude, in: original))
        let moved = try #require(project.tabState.move(claude, to: .newTabAfter(original.id)))
        #expect(project.tabs(for: workspace).count == 2)
        let mainTab = project.tabState.newTab(.shell)

        project.tabState.activate(original)
        project.tabState.activate(mainTab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === original)

        project.tabState.activate(moved)
        project.tabState.activate(mainTab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === moved)

        project.tabState.close(moved, answer: .keepRunning)
        #expect(!moved.isOpen)
        project.tabState.activate(mainTab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === moved && moved.isOpen)

        project.tabState.close(moved, answer: .stop)
        project.tabState.activate(mainTab)
        #expect(project.tabState.clickRow(workspace) == .showedTab)
        #expect(project.activeTab === original)
        #expect(project.tabs(for: workspace).count == 1)

        // The main row: its last shown tab, also from the background.
        let second = project.tabState.newTab(.shell)
        project.tabState.activate(mainTab)
        project.tabState.close(mainTab, answer: .keepRunning)
        project.tabState.activate(original)
        #expect(project.tabState.clickRow(project.main) == .showedTab)
        #expect(project.activeTab === mainTab && mainTab.isOpen)
        #expect(project.mainTabs.count == 2 && second.isOpen)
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
        project = try #require(disk.app.appWindows.project(at: repo))
        #expect(project.tabs.isEmpty)
        #expect(project.activeTab == nil)
        let restored = try #require(
            project.workspaces.first { $0.path.standardizedFileURL == workspace.path.standardizedFileURL }
        )
        #expect(project.tabState.tab(for: restored) == nil)

        disk.app.appWindows.closeProject(project)
        project = await disk.open(repo)
        #expect(project.tabs.isEmpty)

        // A saved tab comes back alone: other rows stay without tabs.
        project.tabState.newTab(.shell)
        await disk.relaunch()
        project = try #require(disk.app.appWindows.project(at: repo))
        #expect(project.tabs.map { $0.orderedPanes.map(\.kind) } == [[.shell]])
        #expect(project.tabs.first?.workspacePath == project.main.path)
        let again = try #require(
            project.workspaces.first { $0.path.standardizedFileURL == workspace.path.standardizedFileURL }
        )
        #expect(project.tabState.tab(for: again) == nil)
        #expect(project.tabState.clickRow(again) == .opensMenu)
    }

    @Test("Resume offers the session the workspace's last tab ran, over a newer one of its folder")
    func resumeLastSession() async throws {
        let disk = try await disk()
        let project = await disk.open(disk.repo())
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("last", in: workspace.path, branch: workspace.branch, hoursAgo: 3)
        try disk.transcript("newer", in: workspace.path, branch: workspace.branch, hoursAgo: 1)
        workspace.lastSession = AgentSession(agent: .claude, id: "last")

        let session = try #require(await project.tabState.sessionToResume(in: workspace))
        #expect(session == AgentSession(agent: .claude, id: "last"))
        project.tabState.resume(session, in: workspace)
        let claude = try #require(project.tabState.tab(for: workspace)?.agentPane)
        #expect(project.activeTab === project.tabState.tab(for: workspace))
        #expect(await eventually { claude.command != nil })
        #expect(claude.command?.command?.contains("--resume last") == true)
    }

    @Test("Without a session of its last tab, Resume offers the newest one of the folder that runs nowhere")
    func resumeNewestSession() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        let (older, newest) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        try disk.transcript(older, in: workspace.path, branch: workspace.branch, hoursAgo: 3)
        try disk.transcript(newest, in: workspace.path, branch: workspace.branch, hoursAgo: 1)
        try disk.transcript("--continue", in: workspace.path, branch: workspace.branch, hoursAgo: 0.5)
        try disk.transcript("elsewhere", in: repo, branch: "main", hoursAgo: 0.5)
        #expect(workspace.lastSession == nil)

        #expect(await project.tabState.sessionToResume(in: workspace)?.id == newest)
    }

    @Test("A workspace without past sessions, and the main checkout, offer no Resume")
    func nothingToResume() async throws {
        let disk = try await disk()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        try disk.transcript("root", in: repo, branch: "main", hoursAgo: 1)

        #expect(await project.tabState.sessionToResume(in: workspace) == nil)
        #expect(await project.tabState.sessionToResume(in: project.main) == nil)
    }

    @Test("New claude tab picked from the menu of a workspace that went meanwhile opens nothing")
    func workspaceGone() async throws {
        let disk = try await disk()
        let project = await disk.open(disk.repo())
        let workspace = try await workspaceWithoutTabs(in: project, disk: disk)
        #expect(project.tabState.clickRow(workspace) == .opensMenu)
        project.workspaces.removeAll { $0 === workspace }
        let tabs = project.tabs.count
        project.tabState.openNewTab(.claude, in: workspace)
        #expect(project.tabs.count == tabs)
    }
}

extension ProjectStore {
    /// A tab of `workspace` with one pane, as the row menu's New items open it.
    fileprivate func openNewTabForTest(_ kind: AgentKind, in workspace: WorkspaceModel) -> TabModel? {
        tabState.openNewTab(kind, in: workspace)
        return tabState.tab(for: workspace)
    }
}
