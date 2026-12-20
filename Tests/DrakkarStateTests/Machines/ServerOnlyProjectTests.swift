import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A project opened from a server's folder, with no place on this Mac: its tab's store reads the folder there, Welcome
/// keeps it with its server, and it comes back from what this Mac kept while the server does not answer.
@MainActor
@Suite(.hangGuard)
struct ServerOnlyProjectTests {
    typealias Server = PlaceStoresTests.Server

    /// Adds `server` to the machines of `harness`, answering.
    private func connect(_ server: Server, to harness: Harness) async throws -> InitializeResult {
        let transport = await server.host.connect()
        let result = try await server.client.connect(over: transport)
        var saved = SavedServer(name: server.name, address: "dev@dev-1")
        saved.hostId = result.hostId.rawValue
        harness.store.machines.add(saved, link: PlaceStoresTests.Link(client: server.client))
        server.answers(harness, result)
        return result
    }

    @Test func aServersFolderOpensAsAProjectOfItsOwnThere() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        await harness.store.start(launchDirectory: nil)
        let result = try await connect(server, to: harness)
        let id = ProjectID()

        let store = try harness.store.serverPlaces.openOnServer(server.root, on: result.hostId, project: id).get()
        #expect(store.isServerPlace)
        #expect(store.places.home == nil)
        #expect(store.place == ProjectPlace(hostId: result.hostId, path: server.root))
        #expect(harness.store.appWindows.windows.first?.selectedProject === store)
        // The tab is the server's place: no store of this Mac, no second store of its own place.
        #expect(store.placeGroup.map(\.place.hostId) == [result.hostId])
        #expect(harness.store.placeStores.contains { $0 === store })
        #expect(await eventually { store.workspaces.map(\.folderName) == ["ring-buffer"] })

        // Welcome keeps it with its server, and its only place is its root there.
        let known = try #require(harness.store.knownProjects.knownProject(at: server.root))
        #expect(known.rootHost == result.hostId)
        #expect(known.projectId == id)
        #expect(known.livesOnServers)
        #expect(known.allPlaces(thisMac: harness.store.services.thisMacId).map(\.hostId) == [result.hostId])
        #expect(harness.store.knownProjects.serverOnlyHost(ofProjectAt: server.root) == result.hostId)

        // Opening it again shows the same tab; another server's folder of the same path is another project's.
        #expect(
            try harness.store.serverPlaces.openOnServer(server.root, on: result.hostId, project: ProjectID()).get()
                === store
        )
        let other = HostID(rawValue: UUID().uuidString.lowercased())
        guard
            case .failure(let refusal) = harness.store.serverPlaces.openOnServer(
                server.root,
                on: other,
                project: ProjectID()
            )
        else {
            Issue.record("another server's folder of the same path opened")
            return
        }
        #expect(refusal == .taken(project: "sundial"))
        await server.client.disconnect()
    }

    @Test func aProjectOfAServerThatDoesNotAnswerComesBackFromWhatThisMacKept() async throws {
        let server = Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        await harness.store.start(launchDirectory: nil)
        let result = try await connect(server, to: harness)
        let store = try harness.store.serverPlaces.openOnServer(server.root, on: result.hostId, project: ProjectID())
            .get()
        #expect(await eventually { !store.workspaces.isEmpty })
        let layout = store.layout()
        harness.store.machines.noteUnreached(server.name)
        #expect(await eventually { await server.cache.saved[result.hostId] != nil })
        let kept = try #require(await server.cache.saved[result.hostId])
        let known = try #require(harness.store.knownProjects.knownProject(at: server.root))

        // The next launch: the server does not answer; the tab comes back in its window from the cache.
        let relaunch = Harness(servers: server.parts)
        await relaunch.store.start(launchDirectory: nil)
        var saved = SavedServer(name: server.name, address: "dev@dev-1")
        saved.hostId = result.hostId.rawValue
        relaunch.store.machines.add(saved, link: PlaceStoresTests.Link(client: server.client))
        relaunch.store.machines.caches[result.hostId] = kept
        relaunch.store.knownProjects.all = [known]
        relaunch.store.serverPlaces.serverTabsToRestore = [
            ServerTabToRestore(window: nil, windowIndex: 0, frame: nil, index: 0, layout: layout, wasSelected: true)
        ]
        relaunch.store.serverPlaces.serverCachesRead = true
        relaunch.store.serverPlaces.restoreServerTabs()
        let reopened = try #require(relaunch.store.appWindows.project(at: server.root))
        #expect(reopened.isServerPlace)
        #expect(!reopened.places.isLive)
        #expect(reopened.workspaces.map(\.folderName) == ["ring-buffer"])
        #expect(relaunch.store.appWindows.windows.first?.selectedProject === reopened)

        // It answers: the tab reads the folder there.
        server.answers(relaunch, result)
        #expect(await eventually { reopened.places.isLive })
        await server.client.disconnect()
    }

    @Test func aProjectOfAServerKeepsItsServerInTheFile() throws {
        let host = HostID(rawValue: "6b1f3c1e-0000-4000-8000-000000000001")
        let project = Project(
            root: URL(filePath: "/home/dev/srv/backend/", directoryHint: .isDirectory),
            rootHost: host
        )
        let data = try JSONEncoder().encode(project)
        let read = try JSONDecoder().decode(Project.self, from: data)
        #expect(read.rootHost == host)
        #expect(read.allPlaces(thisMac: HostID(rawValue: "mac")).map(\.hostId) == [host])
        // A project of this Mac writes no server and reads as before.
        let mac = Project(root: URL(filePath: "/Users/me/Projects/drakkar/", directoryHint: .isDirectory))
        let json = try #require(String(data: JSONEncoder().encode(mac), encoding: .utf8))
        #expect(!json.contains("rootHost"))
        #expect(try JSONDecoder().decode(Project.self, from: Data(json.utf8)).rootHost == nil)
    }
}
