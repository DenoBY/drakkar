import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The stores of a project's places on servers: one per place whose server answered, shown in the project's tab,
/// listed from what this Mac last knew while the server does not answer, with shells in the server's sessions.
@MainActor
@Suite(.hangGuard)
struct PlaceStoresTests {
    /// A server's host in this process, with what a store of its place reads there.
    final class Server {
        let name = "dev-1"
        let host: LocalHost
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        let root = URL(filePath: "/home/dev/projects/sundial/", directoryHint: .isDirectory)
        let git: FakeGit
        let worktrees: FakeWorktrees
        let files = FakeFiles()
        let terminals = SessionTerminals()
        let attached = AttachedPanes()
        let cache = MemoryCache()

        init(workspaces: [String]) {
            host = LocalHost.inProcess(terminals: terminals)
            git = FakeGit(root: root, repository: FakeRepository(branch: "main", workspaces: workspaces))
            worktrees = FakeWorktrees(git: git)
            files.add(root, .folder)
        }

        /// What the harness builds the stores of this server's places over.
        var parts: ServerParts {
            let (git, worktrees, files) = (git, worktrees, files)
            return ServerParts(
                parts: { _ in
                    MachineParts(
                        git: git,
                        worktrees: worktrees,
                        sessions: FakeSessions(),
                        folderWatcher: FakeWatcher(),
                        files: files,
                        workspaceSettings: WorkspaceSettingsDisk(log: SilentLog()),
                        agentFiles: AgentFilesSync.onThisMac,
                        inventory: FakeInventory(worktrees: worktrees),
                        occupancy: FakeOccupancy(),
                        leftBehind: MachineProcesses.onThisMac(),
                        backlog: nil,
                        preferences: nil,
                        workspaceRuns: WorkspaceRunCache(send: nil),
                        screens: PlaceScreens(
                            git: GitScreenServices(
                                details: CLIGitClient(runner: SystemProcessRunner()),
                                files: DiskFiles(runner: SystemProcessRunner())
                            ),
                            review: ReviewServices(
                                github: ReviewGitHub(edits: PullRequestEdits()),
                                trash: { _ in },
                                readFile: { _ in nil },
                                fileSize: { _ in nil },
                                rollBackBlocks: { _ in .changedOnDisk }
                            ),
                            files: FilesServices(
                                files: FakeProjectFiles(),
                                languageServers: { _ in NoLanguageServers() }
                            )
                        )
                    )
                },
                terminals: attached,
                cache: cache
            )
        }

        /// Adds the server to the machines of `harness` with its client connected, and the place of its project there.
        ///
        /// - Returns: What its host told when it answered.
        func add(to harness: Harness, project: ProjectStore) async throws -> InitializeResult {
            let result = try await client.connect(over: await host.connect())
            var saved = SavedServer(name: name, address: "dev@dev-1")
            saved.hostId = result.hostId.rawValue
            harness.store.machines.add(saved, link: Link(client: client))
            harness.store.addPlace(ProjectPlace(hostId: result.hostId, path: root), toProjectAt: project.project.root)
            return result
        }

        /// Tells the store that the server answers.
        func answers(_ harness: Harness, _ result: InitializeResult) {
            let home = URL(filePath: result.home ?? "/home/dev", directoryHint: .isDirectory)
            harness.store.machines.noteReached(name, ServerReach(hostId: result.hostId, home: home))
        }
    }

    struct Link: ServerLink {
        let client: HostClient
        func start() async {}
        func reconnectNow() async {}
        func stop() async {}
    }

    @Test func aServersPlaceOpensInTheProjectsTabOnceTheServerAnswers() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        // Until the server answers there is nothing to list of it.
        #expect(project.placeStores.isEmpty)

        server.answers(harness, result)
        let place = try #require(project.placeStores.first)
        #expect(place.home === project)
        #expect(place.isServerPlace)
        #expect(place.place == ProjectPlace(hostId: result.hostId, path: server.root))
        #expect(project.placeGroup.map(\.place.hostId) == [harness.store.services.thisMacId, result.hostId])
        #expect(await eventually { place.workspaces.map(\.folderName) == ["ring-buffer"] })
        #expect(place.main.branch == "main")
        #expect(harness.store.window(of: place) === harness.store.window(of: project))

        // A row of the server's place shows it in the tab; one of this Mac's shows this Mac's again.
        project.showPlace(place)
        #expect(project.shownStore === place)
        #expect(harness.store.windows.first?.selectedProject === project)
        place.showPlace(project)
        #expect(project.shownPlace == nil)

        project.showPlace(place)
        harness.store.removePlace(on: result.hostId, fromProjectAt: project.project.root)
        #expect(project.placeStores.isEmpty)
        #expect(project.shownStore === project)
        await server.client.disconnect()
    }

    @Test func aServerThatStopsAnsweringKeepsItsListAndItsCacheListsItAfterARelaunch() async throws {
        let server = Server(workspaces: ["ring-buffer", "api-auth"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.placeStores.first)
        #expect(await eventually { place.workspaces.count == 2 })

        harness.store.machines.noteUnreached(server.name)
        // The place stays, as it last read it, and this Mac keeps that.
        #expect(project.placeStores.first === place)
        #expect(place.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        #expect(await eventually { await server.cache.saved[result.hostId] != nil })
        let kept = try #require(await server.cache.saved[result.hostId])
        #expect(kept.places.map(\.root) == [server.root.path(percentEncoded: false)])
        #expect(kept.places.first?.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        #expect(kept.places.first?.branch == "main")

        // Another launch lists the place from the cache before the server answers.
        let relaunch = Harness(servers: server.parts)
        let reopened = await relaunch.open()
        _ = try await server.add(to: relaunch, project: reopened)
        relaunch.store.machines.caches[result.hostId] = kept
        relaunch.store.syncPlaces(of: reopened)
        let cached = try #require(reopened.placeStores.first)
        #expect(cached.workspaces.map(\.folderName) == ["ring-buffer", "api-auth"])
        #expect(!cached.isPlaceLive)
        await server.client.disconnect()
    }

    @Test func aShellOfAServersPlaceRunsInASessionThereThatItsPaneShows() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.placeStores.first)
        #expect(await eventually { !place.workspaces.isEmpty })

        let tab = place.addTab(in: place.workspaces[0].path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.command == "attach s-1")
        #expect(pane.serverSession?.id == TerminalSessionID(rawValue: "s-1"))
        #expect(server.terminals.opened.withLock { $0 } == [place.workspaces[0].path.path(percentEncoded: false)])

        // Closing the tab ends the session there and lets go of its attach.
        place.close(tab, answer: .stop)
        #expect(await eventually { server.terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
        #expect(await eventually { await server.attached.released == [pane.id] })

        // An agent there starts only as its server's host launches it (`agent.run`), never on this Mac in the server's
        // folder: this host launches none, so its start fails and nothing opens there.
        let agentTab = place.addTab(in: place.workspaces[0].path, kind: .defaultAgent, start: .new(sessionID: UUID()))
        let agent = try #require(agentTab.orderedPanes.first)
        #expect(await eventually { agent.status == .error })
        #expect(agent.command == nil)
        #expect(server.terminals.opened.withLock { $0.count } == 1)
        await server.client.disconnect()
    }
}

/// Terminals of a server: every open is the session `s-1`.
final class SessionTerminals: HostTerminals, Sendable {
    /// The folders the opens asked for.
    let opened = Mutex<[String]>([])
    let closed = Mutex<[TerminalSessionID]>([])

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        opened.withLock { $0.append(params.cwd ?? "") }
        return .session(TerminalSessionID(rawValue: "s-1"))
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {
        closed.withLock { $0.append(session) }
    }

    func list() async -> [TerminalSessionInfo] { [] }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

/// Attaches panes to sessions by naming the session, and remembers the panes let go.
actor AttachedPanes: ServerTerminals {
    private(set) var released: [UUID] = []

    func attach(pane: UUID, to session: TerminalSessionID, on client: HostClient, size: TerminalSize) -> PaneCommand? {
        PaneCommand(command: "attach \(session.rawValue)", directory: URL(filePath: "/"))
    }

    func release(pane: UUID) {
        released.append(pane)
    }
}

/// What this Mac keeps of its servers, in memory.
actor MemoryCache: MachineCacheStoring {
    private(set) var saved: [HostID: MachineCache] = [:]

    func load(_ host: HostID) -> MachineCache? { saved[host] }

    func save(_ cache: MachineCache, for host: HostID) {
        saved[host] = cache
    }
}
