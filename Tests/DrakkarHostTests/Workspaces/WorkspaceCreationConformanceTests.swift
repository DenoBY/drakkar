import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

/// `workspace.*` creations: what every host does the same when a client makes workspaces on it.
extension HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func workspacesAreMadeOnTheHost(kind: HostKind) async throws {
        try #require(TempRepository.gitAvailable)
        let host = kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        let location = repo.sibling("location")

        let layout = try await maker.layout(
            for: repo.url,
            root: location,
            legacyFolder: ".worktrees",
            isRepository: true
        )
        #expect(layout.root == location)
        #expect(layout.repoKey.hasPrefix("repo-"))
        #expect(try await maker.nextFreeName(in: repo.url, layout: layout, excluding: ["ws-1"]) == "ws-2")

        let events = Mutex<[WorkspaceCreationEvent]>([])
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            events: { event in events.withLock { $0.append(event) } }
        )
        #expect(made.workspace.name == "ws-1")
        #expect(
            made.workspace.path
                == layout.workspacesFolder(project: repo.url).appending(path: "ws-1", directoryHint: .isDirectory)
        )
        #expect(made.ports != nil)
        #expect(events.withLock { $0.first } == .added(made.workspace))
        #expect(repo.read("README.md", in: made.workspace.path) == "readme\n")

        try await maker.changeMarker(of: made.workspace.path, .branch(from: "ws-1", to: "feature/one"))
        let file = try await TempRepository.client.gitPath(DrakkarWorktreeMarker.fileName, in: made.workspace.path)
        let marker = try #require(DrakkarWorktreeMarker.decode(try Data(contentsOf: file)))
        #expect(marker.branch == "feature/one")
        #expect(marker.ports == made.ports)
        #expect(await maker.assignPorts(to: [made.workspace.path], in: repo.url, layout: layout).isEmpty)

        // What the host refuses comes back as it threw it.
        await #expect(throws: WorktreeError.nameTaken("ws-1")) {
            try await maker.create(
                WorkspaceOptions(name: "ws-1", base: "main"),
                in: repo.url,
                layout: layout,
                preferences: ProjectPreferences(root: repo.url),
                events: { _ in }
            )
        }
        await #expect(throws: WorktreeError.self) {
            try await maker.layout(
                for: repo.sibling("nowhere"),
                root: location,
                legacyFolder: ".worktrees",
                isRepository: true
            )
        }
    }

    @Test("A workspace whose host was not reached is no git refusal: nothing was made, and the card says not connected")
    func unreachedCreation() async throws {
        let maker = HostWorkspaceMaker(client: client(of: HostKind.inProcess.start()))
        let project = URL(filePath: "/tmp/repo", directoryHint: .isDirectory)
        await #expect(throws: WorktreeError.unanswered(mayHaveRun: false)) {
            try await maker.create(
                WorkspaceOptions(base: "main"),
                in: project,
                layout: WorktreeLayout(root: nil, repoKey: "repo", legacyFolder: ".worktrees"),
                preferences: ProjectPreferences(root: project),
                events: { _ in }
            )
        }
    }
}
