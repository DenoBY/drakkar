import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct EngineProjectsTests {
    private static func entry(_ name: String, at path: URL, isOpen: Bool = true) -> WindowProjects.Entry {
        WindowProjects.Entry(id: ProjectID(), name: name, path: path, lastOpened: nil, isOpen: isOpen)
    }

    private static func client(of host: InProcessHost, as peer: HostEngine.Peer) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                requiresExactBuild: false
            )
        )
        _ = try await client.connect(over: await host.engine.connectInMemory(as: peer))
        return client
    }

    private static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))

    @Test func deviceIsToldTheWindowsProjectsAndWhyNoWorkStartsInSome() async throws {
        let repository = try await TempRepository()
        _ = try await repository.git("remote", "add", "origin", "https://me:token@github.com/Owner/Shop.git")
        let folder = try TempFolder()
        let host = InProcessHost()
        let window = HostProjects(client: try await Self.client(of: host, as: .window))
        let device = HostProjects(client: try await Self.client(of: host, as: Self.device))
        #expect(try await device.list() == HostProjectList(projects: [], agents: []))

        let shop = Self.entry("Shop", at: repository.url)
        let closed = Self.entry("notes", at: folder.url, isOpen: false)
        let missing = Self.entry("gone", at: folder.url.appending(path: "gone", directoryHint: .isDirectory))
        let projects = [shop, closed, missing]
        try await window.tell(WindowProjects(projects: projects, agents: [.codex, .claude]))
        let listed = try await device.list()
        #expect(listed.agents == [.codex, .claude])
        #expect(listed.projects.map(\.id) == projects.map(\.id))
        #expect(listed.projects.map(\.name) == ["Shop", "notes", "gone"])
        #expect(listed.projects.map(\.obstacle) == [nil, .closedOnMac, .folderMissing])
        #expect(listed.projects.map(\.origin?.rawValue) == ["github.com/owner/shop", nil, nil])

        try await window.tell(WindowProjects(projects: [shop], agents: []))
        #expect(try await device.list().projects.map(\.obstacle) == [.noAgent])
    }

    @Test func onlyTheWindowTellsTheProjects() async throws {
        let host = InProcessHost()
        for peer in [Self.device, .socket] {
            let projects = HostProjects(client: try await Self.client(of: host, as: peer))
            await #expect(throws: HostError.unauthorized) {
                try await projects.tell(WindowProjects(projects: [], agents: [.claude]))
            }
        }
        let device = HostProjects(client: try await Self.client(of: host, as: Self.device))
        #expect(try await device.list().agents.isEmpty)
    }

    @Test func deviceHearsOfChangedProjectsOnce() async throws {
        let repository = try await TempRepository()
        let host = InProcessHost()
        let window = try await Self.client(of: host, as: .window)
        let device = try await Self.client(of: host, as: Self.device)
        var deliveries = await device.events([.workspaces]).makeAsyncIterator()
        _ = try await deliveries.next()
        let first = WindowProjects(projects: [Self.entry("a", at: repository.url)], agents: [])
        let second = WindowProjects(projects: [], agents: [])
        for told in [first, first, second] { try await HostProjects(client: window).tell(told) }
        _ = try await HostWorkspaceMaker(client: window).layout(
            for: repository.url,
            root: nil,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        for kind in ["projects.tell", "projects.tell", "workspace.layout"] {
            guard case .event(let event) = try await deliveries.next() else { return }
            #expect(event.body.kind == kind)
        }
    }

    @Test func workspaceOfSeveralRepositoriesIsListedForItsFolder() async throws {
        let temp = try TempFolder()
        let root = try temp.folder("shop")
        let group = WorkspaceGroup(
            name: "ws-1",
            branch: "feature/checkout",
            root: root,
            folder: try temp.folder("worktrees/ws-1"),
            members: []
        )
        let host = InProcessHost()
        let window = try await Self.client(of: host, as: .window)
        let groups = HostWorkspaceGroups(client: window)
        groups.keep(group)
        await groups.flush()
        let project = Self.entry("shop", at: root)
        try await HostProjects(client: window).tell(WindowProjects(projects: [project], agents: []))
        let device = HostProjects(client: try await Self.client(of: host, as: Self.device))
        let workspaces = try await device.workspaces(of: project.id)
        #expect(workspaces.map(\.id) == [nil, group.id])
        #expect(workspaces.map(\.name) == ["shop", "checkout"])
    }

    @Test func workspacesComeByTheProjectsIdWithTheirIdsAndShownNames() async throws {
        let repository = try await TempRepository()
        try repository.write("README.md", "readme")
        _ = try await repository.commitAll("initial")
        let host = InProcessHost()
        let client = try await Self.client(of: host, as: .window)
        let maker = HostWorkspaceMaker(client: client)
        let layout = try await maker.layout(
            for: repository.url,
            root: nil,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        var folders: [URL] = []
        for branch in ["login-form", "totals"] {
            let made = try await maker.create(
                WorkspaceOptions(name: branch, base: "main", branch: branch),
                in: repository.url,
                layout: layout,
                preferences: ProjectPreferences(root: repository.url)
            ) { _ in }
            folders.append(made.workspace.path)
        }
        let preferences = HostProjectPreferences(client: client, delay: .zero)
        let before = ProjectPreferences(root: repository.url)
        var after = before
        after.workspaceNames = [PathKey.normalized(folders[1]): "Cart totals"]
        preferences.keep(after, previous: before)
        await preferences.flush()

        let project = Self.entry("Shop", at: repository.url)
        try await HostProjects(client: client).tell(WindowProjects(projects: [project], agents: [.claude]))
        let device = HostProjects(client: try await Self.client(of: host, as: Self.device))
        let workspaces = try await device.workspaces(of: project.id)
        #expect(workspaces.map(\.name).sorted() == ["Cart totals", "login-form", "main"])
        #expect(workspaces.first?.id == nil && workspaces.first?.branch == "main")
        #expect(workspaces.dropFirst().allSatisfy { $0.id != nil })
        #expect(workspaces.first { $0.name == "Cart totals" }?.branch == "totals")
        await #expect(throws: HostError.notFound) { try await device.workspaces(of: ProjectID()) }
    }

    @Test func deviceHearsThatTheMainCheckoutChangedItsBranch() async throws {
        let repository = try await TempRepository()
        try repository.write("README.md", "readme")
        _ = try await repository.commitAll("initial")
        _ = try await repository.git("worktree", "add", "-q", "-b", "side", PathKey.plain(repository.sibling("side")))
        let host = InProcessHost()
        let window = try await Self.client(of: host, as: .window)
        let layout = WorktreeLayout(root: nil, repoKey: "repo", inRepositoryFolder: ".worktrees")
        _ = try await HostWorktrees(client: window).workspaces(of: repository.url, layout: layout)
        let device = try await Self.client(of: host, as: Self.device)
        var deliveries = await device.events([.workspaces]).makeAsyncIterator()
        _ = try await deliveries.next()
        // A stream of file events may begin a moment after it was asked for.
        let switching = Task { [root = repository.url] in
            for number in 0... {
                _ = try await TempRepository.git(["checkout", "-q", "-B", "other-\(number)"], in: root)
                try await Task.sleep(for: .seconds(1))
            }
        }
        defer { switching.cancel() }
        while case .event(let event) = try await deliveries.next() {
            guard case .workspaceListed(.changed, let told) = event.body else { continue }
            #expect(PathKey.normalized(told.workspace) == PathKey.normalized(repository.url))
            break
        }
    }

    @Test func backlogOfAClosedProjectIsReadUnderItsPath() async throws {
        let folder = try TempFolder()
        let host = InProcessHost()
        let device = try await Self.client(of: host, as: Self.device)
        let project = Self.entry("notes", at: folder.url, isOpen: false)
        let call = BacklogCall.load(project: PathKey.plain(folder.url))
        let method = RPCMethod<BacklogCall, StreamedAnswer>(call.method, changesState: false)
        await #expect(throws: HostError.notFound) { _ = try await device.open(method, call) }
        try await HostProjects(client: try await Self.client(of: host, as: .window))
            .tell(WindowProjects(projects: [project], agents: []))
        let opened = try await device.open(method, call)
        #expect(try await StreamedAnswer.read(Backlog.self, from: opened.stream).tasks.isEmpty)
    }

    @Test func placesOfAServerAreItsProjects() async throws {
        let repository = try await TempRepository()
        let host = InProcessHost(role: .server)
        let places = HostPlaces(client: try await Self.client(of: host, as: .socket))
        let device = try await Self.client(of: host, as: Self.device)
        var deliveries = await device.events([.workspaces]).makeAsyncIterator()
        _ = try await deliveries.next()
        let place = try await places.open(ProjectID(), at: PathKey.plain(repository.url))
        guard case .event(let event) = try await deliveries.next() else { return }
        #expect(event.body.kind == "places.changed")
        let listed = try await HostProjects(client: device).list().projects
        #expect(listed.map(\.id) == [place.project])
        #expect(listed.map(\.name) == [repository.url.lastPathComponent])
        #expect(listed.map(\.path) == [place.path])
    }
}
