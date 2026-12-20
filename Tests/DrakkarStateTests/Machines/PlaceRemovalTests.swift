import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Remove <project> from <machine>: the server takes its place aside, the project forgets it, Undo puts it back while
/// it lasts, and the place is purged after.
@MainActor
@Suite(.hangGuard)
struct PlaceRemovalTests {
    /// A repository with one commit in a folder of its own.
    private static func repository() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-place-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for arguments in [
            ["init", "-q"],
            ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init"],
        ] {
            let git = Process()
            git.executableURL = URL(filePath: "/usr/bin/git")
            git.arguments = ["-C", folder.path(percentEncoded: false)] + arguments
            try git.run()
            git.waitUntilExit()
        }
        return folder
    }

    @Test func aRemovedPlaceLeavesTheProjectAndComesBackWithUndo() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        let folder = try Self.repository()
        defer { try? FileManager.default.removeItem(at: folder) }
        let projectId = harness.store.knownProjects.projectId(ofProjectAt: project.project.root)
        _ = try await HostPlaces(client: server.client).open(projectId, at: folder.path(percentEncoded: false))
        let place = ProjectPlace(hostId: result.hostId, path: folder)
        harness.store.knownProjects.addPlace(place, toProjectAt: project.project.root)

        let facts = try #require(
            await harness.store.placeRemovals.placeRemovalFacts(ofProjectAt: project.project.root, on: "dev-1")
        )
        #expect(facts.place == place)
        #expect(facts.facts.repository?.worktrees == 0)

        let removed = try await harness.store.placeRemovals.removePlace(
            place,
            on: server.client,
            fromProjectAt: project.project.root
        )
        #expect(!harness.store.knownProjects.places(ofProjectAt: project.project.root).contains(place))
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        // The notice says what went where, with Undo while the server keeps the folder.
        #expect(removed.title == "\(project.project.name) removed from dev-1")
        let notices = harness.store.noticeCenter.stacks.values.flatMap(\.self) + harness.store.noticeCenter.history
        #expect(notices.contains { $0.content == .placeRemoved(removed) })
        #expect(harness.store.canAct(on: .placeRemoved(removed)))

        try await harness.store.placeRemovals.undoPlaceRemoval(removed)
        #expect(harness.store.knownProjects.places(ofProjectAt: project.project.root).contains(place))
        #expect(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))

        // Once Undo is over the place is purged: it can no longer come back.
        harness.store.placeRemovals.placeRemovalUndo = .milliseconds(20)
        let again = try await harness.store.placeRemovals.removePlace(
            place,
            on: server.client,
            fromProjectAt: project.project.root
        )
        #expect(await eventually { harness.store.placeRemovals.placePurges.isEmpty })
        await #expect(throws: HostError.place(.unknown)) {
            try await harness.store.placeRemovals.undoPlaceRemoval(again)
        }
        #expect(!harness.store.canAct(on: .placeRemoved(again)))
        await server.client.disconnect()
    }

    @Test func aRemovalTheServerRefusesLeavesTheProjectsPlace() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        // The server keeps no place there: it refuses, and the project's place stays.
        let place = ProjectPlace(hostId: result.hostId, path: server.root)
        await #expect(throws: HostError.place(.notAPlace)) {
            _ = try await harness.store.placeRemovals.removePlace(
                place,
                on: server.client,
                fromProjectAt: project.project.root
            )
        }
        #expect(harness.store.knownProjects.places(ofProjectAt: project.project.root).contains(place))
        await server.client.disconnect()
    }
}
