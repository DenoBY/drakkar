import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A Delete a server ran for its place: the window takes its end from the place's Review, and Undo of what it trashed
/// goes to that server.
@MainActor
@Suite(.hangGuard)
struct PlaceDeletesTests {
    /// A record of a workspace of the server's place in the trash.
    private static func trashed(batch: UUID) -> TrashedWorktree {
        TrashedWorktree(
            entry: "entry",
            originalPath: "/home/dev/projects/sundial-ws/ring-buffer",
            trashFolder: "/home/dev/.drakkar-host/trash",
            projectRoot: "/home/dev/projects/sundial",
            commonDir: "/home/dev/projects/sundial/.git",
            gitdirID: "ring-buffer",
            branch: "ring-buffer",
            branchTip: nil,
            deleteBranch: nil,
            deletedAt: Date(),
            batch: batch,
            sequence: 0
        )
    }

    /// The server's place of an open project, read once, and its Review.
    private static func place(
        _ server: PlaceStoresTests.Server,
        in harness: Harness
    ) async throws -> (place: ProjectStore, review: ReviewStore) {
        let project = await harness.open()
        server.answers(harness, try await server.add(to: harness, project: project))
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty })
        let review = ReviewCenter(services: try #require(place.services.screens?.review), app: harness.store)
            .store(for: place)
        return (place, review)
    }

    @Test("The end of a place's Delete whose answer was lost shows how it went, in place of 'may be deleted'")
    func lostAnswerOfAPlacesDelete() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let (place, review) = try await Self.place(server, in: harness)
        let workspace = try #require(place.workspaces.first)
        let id = UUID()
        review.finish.askedInHost.insert(id)
        review.finish.unknownInHost[id] = DeletingInHost(workspace: workspace)
        let ended = { (delete: UUID) in
            DeleteEnded(
                project: place.project.root,
                workspace: workspace.path,
                name: workspace.name,
                caller: "",
                folders: [],
                outcome: .kept(DeleteRefusal(.setupRunning, of: workspace.name)),
                delete: delete
            )
        }

        // This Mac's own news finds no Review of its own that asked: the place's end is not its.
        await harness.store.deletes.take(ended(id))
        #expect(review.finish.unknownInHost[id] != nil)
        // Another Delete of the server, such as another client's, is not the place's own.
        await harness.store.deletes.takePlace(ended(UUID()), of: place)
        #expect(review.finish.unknownInHost[id] != nil)

        await harness.store.deletes.takePlace(ended(id), of: place)
        #expect(review.finish.unknownInHost.isEmpty)
        #expect(!review.finish.askedInHost.contains(id))
        #expect(
            review.notice
                == .failure(
                    title: ReviewFinish.keptTitle(workspace.name, merged: false),
                    detail: WorkspaceHold.setupRunning.notice
                )
        )
        await server.client.disconnect()
    }

    @Test("Undo of a Delete a server ran goes to that server, not to this Mac's host")
    func undoOfAServersDeleteGoesThere() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let (place, _) = try await Self.place(server, in: harness)
        let trash = harness.store.workspaceTrash.trash
        let (onServer, onMac) = (UUID(), UUID())
        trash.keepElsewhere(
            [Self.trashed(batch: onServer)],
            batch: onServer,
            on: harness.store.deletes.serverDeletes(of: place)
        )
        trash.keepElsewhere([Self.trashed(batch: onMac)], batch: onMac)
        #expect(harness.store.deletes.serverDeletes(of: harness.store.appWindows.projects[0]) == nil)

        // The server is gone: its Undo does not reach it, and is offered again.
        await server.client.disconnect()
        let failures = try #require(await harness.store.undoDelete(onServer))
        #expect(!failures.isEmpty)
        #expect(failures.allSatisfy { $0.notReached })
        #expect(trash.holds(onServer))

        // This Mac's host answers its own: the record is unknown there, which is no failure to reach it.
        let mac = try #require(await harness.store.undoDelete(onMac))
        #expect(!mac.isEmpty)
        #expect(!mac.contains { $0.notReached })
    }
}
