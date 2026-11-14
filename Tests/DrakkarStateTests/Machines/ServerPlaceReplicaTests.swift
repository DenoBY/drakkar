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
        let place = try #require(project.placeStores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        // The runner brings this Mac's replica and the place's there together, each under its own root.
        #expect(
            harness.store.replicatedProjects() == [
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
        let place = try #require(project.placeStores.first)
        #expect(await eventually { harness.store.preferences(for: server.root).setupCommand == "make server" })
        #expect(await eventually { place.setupCommand == "make server" })
        // This Mac's own entry is not the place's.
        #expect(harness.store.preferences(for: project.project.root).setupCommand == nil)

        // The place's change goes to its server.
        var entry = harness.store.preferences(for: server.root)
        entry.favouriteBranches = ["main"]
        harness.store.remember(entry)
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
        #expect(await eventually { harness.store.preferences(for: server.root).lastBranchType == "fix" })
        await other.disconnect()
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
        let place = try #require(project.placeStores.first)
        #expect(await eventually { place.isPlaceLive })
        await harness.store.readPlacePreferences(of: place)

        var entry = harness.store.preferences(for: server.root)
        entry.favouriteBranches = ["release"]
        harness.store.remember(entry)
        await harness.store.flushServerPreferences()
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        #expect(await onServer.load()?.first?.favouriteBranches == ["release"])
        await server.client.disconnect()
    }
}
