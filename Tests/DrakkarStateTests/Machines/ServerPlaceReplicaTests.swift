import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A project's one Backlog and its settings with a place on a server: a task worked on there goes by that place, and
/// the place reads and keeps its settings on its server, the shared ones of which its replica brings.
@MainActor
@Suite(.hangGuard)
struct ServerPlaceReplicaTests {
    @Test func aTaskWorkedOnInAServersWorkspaceGoesByThatPlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        // The runner brings this Mac's replica and the place's there together, each under its own root.
        #expect(
            harness.store.serverPlaces.replicatedProjects() == [
                ReplicatedProject(
                    root: PathKey.normalized(project.project.root),
                    places: [result.hostId: server.root.path(percentEncoded: false)]
                )
            ]
        )

        let backlog = try #require(project.rootBacklog)
        #expect(place.rootBacklog === backlog)
        await backlog.load()
        let task = try backlog.add(title: "Ring buffer")
        let workspace = place.workspaces[0]
        try backlog.take(task.number, link: place.backlogLink(of: workspace))
        let taken = try #require(backlog.task(task.number))
        #expect(project.backlogPlace(of: taken) === place)
        #expect(project.backlogWorkspace(of: taken) === workspace)
        // The server's place lists the workspace: it holds its task.
        #expect(backlog.isHeld(taken))
        project.goToBacklogWorkspace(of: taken)
        #expect(project.shownStore === place)

        // Its Delete, told by the place, sends the task back to Todo in the project's one backlog.
        place.noteWorkspaceDeleted(at: PathKey.normalized(workspace.path), batch: nil, wasMerged: false)
        #expect(backlog.task(task.number)?.status == .todo)
        await server.client.disconnect()
    }

    @Test func aServersPlaceReadsAndKeepsItsPreferencesOnItsServer() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        server.keepsPreferences = true
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        // What the server keeps of the place before this Mac reads it: its own setup.
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        var kept = ProjectPreferences(root: server.root)
        kept.setupCommand = "make server"
        onServer.keep(kept, previous: ProjectPreferences(root: server.root))
        await onServer.flush()

        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(
            await eventually { harness.store.preferences.preferences(for: server.root).setupCommand == "make server" }
        )
        #expect(await eventually { place.settings.snapshot().setup == "make server" })
        // This Mac's own entry is not the place's.
        #expect(harness.store.preferences.preferences(for: project.project.root).setupCommand == nil)

        // The place's change goes to its server.
        var entry = harness.store.preferences.preferences(for: server.root)
        entry.favouriteBranches = ["main"]
        harness.store.preferences.remember(entry)
        #expect(await eventually { await onServer.load()?.first?.favouriteBranches == ["main"] })
        #expect(await onServer.load()?.first?.setupCommand == "make server")
        let serverRoot = PathKey.normalized(server.root)
        #expect(harness.preferences.entries.withLock { $0 }.allSatisfy { PathKey.normalized($0.root) != serverRoot })

        // Another client's change there, such as a sync's, shows here.
        let other = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "other", name: "Other"),
                requiresExactBuild: true
            )
        )
        try await other.connect(over: await server.host.connect())
        let otherPreferences = HostProjectPreferences(client: other, delay: .zero)
        let before = try #require(await otherPreferences.load()?.first)
        var changed = before
        changed.lastBranchType = "fix"
        otherPreferences.keep(changed, previous: before)
        await otherPreferences.flush()
        #expect(await eventually { harness.store.preferences.preferences(for: server.root).lastBranchType == "fix" })
        await other.disconnect()
        await server.client.disconnect()
    }

    @Test func theSharedFilesOfARepositoryOfAFolderReachItOnTheServerAndTheFoldersStillDo() async throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "member-replica-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: disk) }
        let macRoot = disk.appending(path: "mac/shop", directoryHint: .isDirectory)
        let serverRoot = disk.appending(path: "dev/shop", directoryHint: .isDirectory)
        // `api` is on both machines, `web` only on this Mac.
        for repository in ["mac/shop/api", "mac/shop/web", "dev/shop/api"] {
            try FileManager.default.createDirectory(
                at: disk.appending(path: "\(repository)/.git"),
                withIntermediateDirectories: true
            )
        }
        let server = PlaceStoresTests.Server(workspaces: [], root: serverRoot)
        server.keepsPreferences = true
        let harness = Harness(root: macRoot, hostPreferences: true, servers: server.parts)
        let project = await harness.open()
        #expect(await eventually { project.members.count == 2 })
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.members.count == 1 })

        // A repository of the folder is replicated with its settings only, under its root on each machine with it.
        let macApi = macRoot.appending(path: "api", directoryHint: .isDirectory)
        let serverApi = serverRoot.appending(path: "api", directoryHint: .isDirectory)
        let macWeb = macRoot.appending(path: "web", directoryHint: .isDirectory)
        let serverPath = serverRoot.path(percentEncoded: false)
        #expect(
            harness.store.serverPlaces.replicatedProjects() == [
                ReplicatedProject(root: PathKey.normalized(macRoot), places: [result.hostId: serverPath]),
                ReplicatedProject(
                    root: PathKey.normalized(macApi),
                    places: [result.hostId: serverApi.path(percentEncoded: false)],
                    data: [.sharedPreferences]
                ),
                ReplicatedProject(root: PathKey.normalized(macWeb), places: [:], data: [.sharedPreferences]),
            ]
        )

        // The member's files on every machine edited on this Mac reach its member on the server; its setup and its own
        // list stay here.
        let shared = SharedCopyList(copy: [".env", ".env.testing"])
        var api = harness.store.preferences.preferences(for: macApi)
        api.sharedCopyList = shared
        api.copyPaths = [".env.mac"]
        api.setupCommand = "make api"
        harness.store.preferences.remember(api)
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        let serverApiKey = PathKey.normalized(serverApi)
        #expect(
            await eventually {
                let entry = await onServer.load()?.first { PathKey.normalized($0.root) == serverApiKey }
                return entry?.sharedCopyList == shared
            }
        )
        #expect(harness.store.preferences.preferences(for: serverApi).setupCommand == nil)

        // The folder's goes as before.
        var folder = harness.store.preferences.preferences(for: macRoot)
        folder.sharedCopyList = SharedCopyList(copy: [".env.local"])
        harness.store.preferences.remember(folder)
        let serverKey = PathKey.normalized(serverRoot)
        #expect(
            await eventually {
                let entry = await onServer.load()?.first { PathKey.normalized($0.root) == serverKey }
                return entry?.sharedCopyList?.copy == [".env.local"]
            }
        )
        let entries = await onServer.load() ?? []
        let serverEntry = entries.first { PathKey.normalized($0.root) == serverApiKey }
        #expect(serverEntry?.sharedCopyList == shared)
        #expect(serverEntry?.copyPaths == nil)
        await server.client.disconnect()
    }

    @Test func aChangeOfAServersPlaceJustBeforeQuittingReachesTheServer() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        server.keepsPreferences = true
        // Long enough that only the quit's flush sends it.
        server.preferencesDelay = .seconds(600)
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.places.isLive })
        await harness.store.preferences.readPlacePreferences(of: place)

        var entry = harness.store.preferences.preferences(for: server.root)
        entry.favouriteBranches = ["release"]
        harness.store.preferences.remember(entry)
        await harness.store.preferences.flushServerPreferences()
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        #expect(await onServer.load()?.first?.favouriteBranches == ["release"])
        await server.client.disconnect()
    }

    @Test func aChangeWaitingForAServerGoesThroughTheClientThatTookTheOldOnesPlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        server.keepsPreferences = true
        // Long enough that the change still waits when the client is replaced.
        server.preferencesDelay = .seconds(3600)
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.places.isLive })
        await harness.store.preferences.readPlacePreferences(of: place)
        var entry = harness.store.preferences.preferences(for: server.root)
        entry.favouriteBranches = ["release"]
        harness.store.preferences.remember(entry)

        // The server comes back with a link of its own, as when it was removed and added again: a store of its place
        // made now goes through the new client.
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await server.host.connect())
        let saved = try #require(harness.store.machines.server(named: server.name))
        harness.store.machines.add(saved, link: PlaceStoresTests.Link(client: client))
        let parts = try #require(
            ServerStoreParts(for: place.place, machines: harness.store.machines, services: harness.store.services)
        )
        let again = ProjectStore(project: place.project, services: parts.services, app: harness.store)
        await harness.store.preferences.readPlacePreferences(of: again)

        #expect(harness.store.preferences.preferences(for: server.root).favouriteBranches == ["release"])
        let onServer = HostProjectPreferences(client: client, delay: .zero)
        #expect(await onServer.load()?.first?.favouriteBranches == ["release"])
        await client.disconnect()
        await server.client.disconnect()
    }
}
