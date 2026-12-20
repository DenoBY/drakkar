import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the app's quit sends a server: what waits to go there goes while it answers, and the quit does not wait for
/// one known offline.
@MainActor
@Suite(.hangGuard)
struct QuitServerCallsTests {
    /// A server's place with a change of its preferences waiting to go there, and a removed place waiting for its
    /// purge; every later call of its client is held until the test lets it go.
    private func quitting(_ server: PlaceStoresTests.Server) async throws -> (Harness, any ProjectPreferencesStorage) {
        server.keepsPreferences = true
        server.preferencesDelay = .seconds(3600)
        let cut = CallCut()
        server.cut = cut
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.places.isLive })
        await harness.store.preferences.readPlacePreferences(of: place)
        let shown = place.settings.snapshot()
        #expect(
            place.settings.saveWorkspaceSettings(setup: "make server", teardown: nil, copy: shown.copy, shown: shown)
        )
        harness.store.placeRemovals.placePurges[UUID()] = (server.client, Task {})
        let storage = try #require(harness.store.preferences.serverPreferences.values.first?.storage)
        cut.stall()
        return (harness, storage)
    }

    /// A server's place whose Review wrote a note that goes to the server's host only when flushed.
    private struct Noted {
        let harness: Harness
        let center: ReviewCenter
        let review: ReviewStore
        let result: InitializeResult
        /// The project's root and the copy's key, as the notes are kept under them.
        let project: String
        let copy: String
    }

    private func noted(_ server: PlaceStoresTests.Server) async throws -> Noted {
        server.keepsNotes = true
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty && place.places.isLive })
        let center = ReviewCenter(
            services: ReviewServices(
                trash: { _, _ in },
                readFile: { _, _ in nil },
                fileSize: { _, _ in nil },
                rollBackBlocks: { _ in .changedOnDisk },
                details: FakeDetails()
            ),
            app: harness.store
        )
        harness.store.reviews = center
        let review = center.store(for: place)
        await review.notebook.notesReady()
        let copy = place.workspaces[0]
        review.review(copy)
        #expect(
            review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Before quit")
                != nil
        )
        return Noted(
            harness: harness,
            center: center,
            review: review,
            result: result,
            project: PathKey.normalized(place.project.root),
            copy: PathKey.normalized(copy.path)
        )
    }

    @Test func theQuitSendsTheReviewNotesWaitingForAServerThatAnswers() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let noted = try await noted(server)

        await noted.harness.store.shutdown()

        let onServer = HostReviewNotesStore(client: server.client, delay: .zero)
        let kept = await onServer.load(project: noted.project)
        #expect(kept?[noted.copy]?.notes.map(\.note.text) == ["Before quit"])
        withExtendedLifetime(noted) {}
        await server.client.disconnect()
    }

    @Test func theReviewNotesAServerKnownOfflineDidNotTakeWaitInItsCache() async throws {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let cut = CallCut()
        server.cut = cut
        let noted = try await noted(server)
        cut.stall()
        noted.harness.store.machines.noteUnreached(server.name)

        // Every send of its client is held: a quit that called it would not end.
        await noted.harness.store.shutdown()

        let held = await server.cache.saved[noted.result.hostId]?.places.first?.heldNotes
        #expect(held?.base[noted.copy] == nil)
        #expect(held?.notes[noted.copy]?.notes.map(\.note.text) == ["Before quit"])
        withExtendedLifetime(noted) {}
        cut.heal()
        await server.client.disconnect()
    }

    @Test func theQuitSkipsTheCallsToAServerKnownOffline() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let (harness, storage) = try await quitting(server)
        let cut = try #require(server.cut)
        harness.store.machines.noteUnreached(server.name)

        // Every send of its client is held: a quit that called it would not end.
        await harness.store.shutdown()

        // The change it did not send still waits to go there.
        cut.heal()
        await storage.flush()
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        #expect(await onServer.load()?.first?.setupCommand == "make server")
        await server.client.disconnect()
    }

    @Test func theQuitWaitsForTheCallsToAServerThatAnswers() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let log = HostCallLog()
        server.log = log
        let (harness, _) = try await quitting(server)
        let cut = try #require(server.cut)
        let ended = Latch()

        let quit = Task {
            await harness.store.shutdown()
            ended.open()
        }
        #expect(await eventually { cut.stalledSends > 0 })
        #expect(!ended.isOpen)
        cut.heal()
        await quit.value

        let methods = log.sent.map(\.method)
        #expect(methods.contains("preferences.change"))
        #expect(methods.contains("places.purge"))
        let onServer = HostProjectPreferences(client: server.client, delay: .zero)
        #expect(await onServer.load()?.first?.setupCommand == "make server")
        await server.client.disconnect()
    }
}
