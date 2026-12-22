import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// `workspace.create` and `workspace.addGroupProject` with their setup: the window's creation is one call, and the host
/// runs the setup the window used to ask for after it.
@Suite(
    "Creation with its setup over the host",
    .enabled(if: TempRepository.gitAvailable, "git is not installed"),
    .hangGuard
)
struct CreationOverHostTests {
    /// The engine, which the test keeps while it calls, a manager whose machine it is and the client both reach it by.
    private struct Connection {
        let engine: HostEngine
        let manager: GitWorktreeManager
        let client: HostClient
    }

    /// A new engine of this process, whose watches tell what `watcher` does, with a manager connected to it.
    private static func connected(
        home: URL,
        watcher: any FolderWatcher = FSEventsWatcher()
    ) async throws -> Connection {
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: DarwinPlatform(processes: TempRepository.appRunner, watcher: watcher, shell: "/bin/sh"),
            storage: .inMemory,
            adapters: HostAgentAdapters([
                ClaudeHostAdapter(
                    folders: ClaudeFolders(
                        root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID())")
                    )
                )
            ]),
            home: home
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        let maker = HostWorkspaceMaker(client: client)
        let manager = GitWorktreeManager(
            git: HostGitClient(client: client),
            workspaceSettings: HostWorkspaceSettings(client: client),
            maker: maker,
            scripts: maker,
            remover: maker,
            home: home
        )
        return Connection(engine: engine, manager: manager, client: client)
    }

    private static func repository() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        return repo
    }

    @Test("The host runs a new workspace's setup once, and the window hears when it starts")
    func setupRunsOnTheHostOnce() async throws {
        let repo = try await Self.repository()
        let connection = try await Self.connected(home: repo.sibling("home"))
        let manager = connection.manager
        defer { withExtendedLifetime(connection.engine) {} }
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("location").path(percentEncoded: false)
        let layout = try await manager.layout(for: repo.url, settings: settings)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.setupCommand = #"echo "$DRAKKAR_WORKSPACE" >> runs.txt"#
        let started = Mutex<[String]>([])

        let created = try await manager.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: preferences,
            reports: CreationReports(setupStarted: { command in started.withLock { $0.append(command) } })
        )
        #expect(created.setup?.succeeded == true)
        #expect(created.setupRun?.result == .succeeded)
        #expect(started.withLock { $0 } == [preferences.setupCommand])
        #expect(repo.read("runs.txt", in: created.workspace.path) == "ws-1\n")
    }

    @Test("Stop setup stops the host's run of it; the workspace stays")
    func stopSetupOnTheHost() async throws {
        let repo = try await Self.repository()
        let connection = try await Self.connected(home: repo.sibling("home"))
        let manager = connection.manager
        defer { withExtendedLifetime(connection.engine) {} }
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("location").path(percentEncoded: false)
        let layout = try await manager.layout(for: repo.url, settings: settings)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.setupCommand = "exec sleep 3600"
        let started = Latch()

        let creating = Task {
            try await manager.create(
                WorkspaceOptions(base: "main"),
                in: repo.url,
                layout: layout,
                preferences: preferences,
                reports: CreationReports(setupStarted: { _ in started.open() })
            )
        }
        await started.wait()
        creating.cancel()
        let created = try await creating.value
        guard case .cancelled = created.setup else {
            Issue.record("expected a stopped setup, got \(String(describing: created.setup))")
            return
        }
        #expect(created.setupRun?.result == .cancelled)
        #expect(FileManager.default.fileExists(atPath: created.workspace.path.path(percentEncoded: false)))
    }

    @Test("A child the window made is in the host's list with its marker once made, however late the watches tell")
    func childListedWithItsMarker() async throws {
        let repo = try await Self.repository()
        let connection = try await Self.connected(home: repo.sibling("home"), watcher: UntellingWatcher())
        let (manager, client) = (connection.manager, connection.client)
        defer { withExtendedLifetime(connection.engine) {} }
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("location").path(percentEncoded: false)
        let layout = try await manager.layout(for: repo.url, settings: settings)
        let preferences = ProjectPreferences(root: repo.url)
        let parent = try await manager.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: preferences,
            reports: CreationReports()
        ).workspace
        let branch = try #require(parent.branch)
        let lists = HostWorktrees(client: client)
        // Followed from here on, its folders there already: no new watch reads the list again by itself.
        _ = try await lists.list(of: repo.url, layout: layout)
        // git lists the child's worktree while its post-checkout hook waits, before Drakkar writes its marker.
        let signals = repo.sibling("signals")
        try FileManager.default.createDirectory(at: signals, withIntermediateDirectories: true)
        let (reached, go) = (signals.appending(path: "reached"), signals.appending(path: "go"))
        defer { FileManager.default.createFile(atPath: go.path(percentEncoded: false), contents: nil) }
        let waits = "while [ ! -e '\(go.path(percentEncoded: false))' ]; do sleep 0.05; done"
        try repo.writeProgram(
            ".git/hooks/post-checkout",
            "#!/bin/sh\ntouch '\(reached.path(percentEncoded: false))'\n\(waits)\n"
        )
        let creating = Task {
            try await manager.create(
                WorkspaceOptions(base: branch, parent: parent.path, parentBranch: branch),
                in: repo.url,
                layout: layout,
                preferences: preferences,
                reports: CreationReports()
            )
        }
        #expect(await eventually { FileManager.default.fileExists(atPath: reached.path(percentEncoded: false)) })
        let midway = try await lists.list(of: repo.url, layout: layout).inventory.entries
        #expect(midway.count == 3 && midway.contains { $0.kind != .main && $0.marker == nil }, "\(midway)")
        FileManager.default.createFile(atPath: go.path(percentEncoded: false), contents: nil)
        let child = try await creating.value

        let project = repo.url.path(percentEncoded: false)
        let folder = child.workspace.path.path(percentEncoded: false)
        _ = try await client.call(
            .agentPlace,
            AgentPlacement(agentID: "pane-child", workspace: AgentWorkspace(project: project, folder: folder))
        )
        let info = try await client.agentTool(
            AgentToolParams(
                agentID: "pane-child",
                tool: DrakkarMCPTools.workspaceInfo,
                arguments: [:],
                context: .pane(.workspaceInfo(WorkspaceInfoFacts(syncsFiles: false)))
            )
        )
        let ports = try #require(child.ports)
        #expect(info.text.contains(#""parent_branch":"\#(branch)""#), "\(info.text)")
        #expect(info.text.contains(#""ports":{"base":\#(ports.base),"count":\#(ports.count)}"#), "\(info.text)")
    }

    @Test("A project added to a workspace of several repositories is set up on the host with the workspace's projects")
    func addedProjectSetUpOnTheHost() async throws {
        let folder = try await TempRepository(initialise: false)
        let connection = try await Self.connected(home: folder.sibling("home"))
        let manager = connection.manager
        defer { withExtendedLifetime(connection.engine) {} }
        var projects: [URL] = []
        for name in ["api", "web"] {
            let project = folder.url.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try await TempRepository.git(["init", "--quiet", "--initial-branch=main"], in: project)
            try folder.write("README.md", "\(name)\n", in: project)
            try await folder.commitAll("init", in: project)
            projects.append(project)
        }
        var settings = Settings()
        settings.worktreesFolder = folder.sibling("location").path(percentEncoded: false)
        let api = GroupProjectOptions(
            project: projects[0],
            layout: try await manager.layout(for: projects[0], settings: settings),
            base: "main",
            preferences: ProjectPreferences(root: projects[0])
        )
        let options = GroupWorkspaceOptions(
            branch: "feature/login",
            root: folder.url,
            layout: try await manager.groupLayout(for: folder.url, isRepository: false, settings: settings),
            rootPreferences: ProjectPreferences(root: folder.url),
            projects: [api],
            allProjects: projects
        )
        let created = try await manager.createGroup(options, progress: nil, added: nil)
        let group = WorkspaceGroup(
            id: options.id,
            name: created.name,
            branch: created.branch,
            root: folder.url,
            folder: created.folder,
            members: [
                WorkspaceGroup.Member(
                    project: projects[0],
                    worktree: WorkspaceGroup.memberFolder(of: projects[0], root: folder.url, in: created.folder),
                    base: "main"
                )
            ]
        )
        let web = GroupProjectOptions(
            project: projects[1],
            layout: try await manager.layout(for: projects[1], settings: settings),
            base: "main",
            preferences: ProjectPreferences(
                root: projects[1],
                setupCommand: #"printf '%s' "$DRAKKAR_PROJECTS" > env.txt"#
            )
        )

        let added = try await manager.addGroupProject(web, to: group, place: 1, projects: ["api", "web"])
        #expect(added.setup?.succeeded == true)
        #expect(added.setupRun?.result == .succeeded)
        #expect(folder.read("env.txt", in: added.workspace.path) == "api\nweb")
    }
}

/// A watcher whose streams never tell anything: only the host's own reading finds a change.
private struct UntellingWatcher: FolderWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { _ in }
    }

    func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]> {
        AsyncStream { _ in }
    }
}
