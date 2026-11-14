import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Review's notes as a server's host keeps them: each change laid over what is there, as the host lays it.
final class ServerNotes: ReviewNotesStore {
    let projects = Mutex<[String: [String: CopyReviewNotes]]>([:])
    /// How many changes came.
    let changes = Mutex(0)

    func load(project: String) async -> [String: CopyReviewNotes]? {
        projects.withLock { $0[project] ?? [:] }
    }

    func keep(_ copies: [String: CopyReviewNotes], project: String, previous: [String: CopyReviewNotes]) {
        let change = ReviewNotesChanges(from: previous, to: copies)
        changes.withLock { $0 += 1 }
        projects.withLock { $0[project] = change.applied(to: $0[project] ?? [:]) }
    }

    func forget(project: String) {
        projects.withLock { $0[project] = nil }
    }

    func flush() async {}

    /// The texts of the notes kept for the copy `key` of every project.
    func texts(of key: String) -> [String] {
        projects.withLock { $0.values.flatMap { $0[key]?.notes.map(\.note.text) ?? [] } }
    }
}

/// A place whose server stops answering: Review's notes written meanwhile wait on this Mac, kept across a relaunch,
/// and go to the server, the queued ones to their agent, once it answers; an edit in Files waits and is saved then.
@MainActor
@Suite(.hangGuard)
struct OfflinePlaceTests {
    /// The project's place on the server, read once it answered.
    private struct Opened {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let place: ProjectStore
        let result: InitializeResult
    }

    private func opened() async throws -> Opened {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.placeStores.first)
        #expect(await eventually { !place.workspaces.isEmpty && place.isPlaceLive })
        return Opened(harness: harness, server: server, place: place, result: result)
    }

    /// What Send typed into agents' prompts.
    final class Typed {
        var texts: [String] = []
    }

    private static func review(of place: ProjectStore, typed: Typed? = nil) -> ReviewStore {
        let center = ReviewCenter(
            services: ReviewServices(
                trash: { _ in },
                readFile: { _ in nil },
                fileSize: { _ in nil },
                rollBackBlocks: { _ in .changedOnDisk }
            )
        )
        center.sendToAgent = { _, _, text in
            typed?.texts.append(text)
            return typed != nil
        }
        // The center lives with the review in these tests: the window keeps it in the app.
        held.append(center)
        return center.store(for: place)
    }

    private static var held: [ReviewCenter] = []

    @Test func notesWrittenOfflineWaitHereAndGoWithTheQueuedSendOnceTheServerAnswers() async throws {
        let opened = try await opened()
        let place = opened.place
        let workspace = place.workspaces[0]
        let key = PathKey.normalized(workspace.path)
        // An agent runs in the workspace: its pane takes what Send types.
        let agent = try #require(
            place.addTab(in: workspace.path, kind: .defaultAgent, start: .new(sessionID: UUID())).orderedPanes.first
        )
        #expect(await eventually { agent.status == .error })
        agent.command = PaneCommand(command: "attach s-9", directory: URL(filePath: "/"))
        let typed = Typed()
        let review = Self.review(of: place, typed: typed)
        await review.notesReady()
        review.review(workspace)
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Seen online")
        #expect(opened.server.notes.texts(of: key) == ["Seen online"])

        opened.harness.store.machines.noteUnreached(opened.server.name)
        #expect(!place.isPlaceLive)
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Written offline")
        // Nothing reaches the server: the note waits here, over what the server last kept.
        #expect(opened.server.notes.texts(of: key) == ["Seen online"])
        let held = try #require(review.heldNotes)
        #expect(held.base[key]?.notes.map(\.note.text) == ["Seen online"])
        #expect(held.notes[key]?.notes.map(\.note.text) == ["Seen online", "Written offline"])
        review.queueNotes()
        #expect(review.isTargetQueued)
        #expect(typed.texts.isEmpty)
        // The cache of the server holds them for a relaunch.
        let cached = await eventually {
            await opened.server.cache.saved[opened.result.hostId]?.places.first?.heldNotes?.queued == [key]
        }
        #expect(cached)

        let changesBefore = opened.server.notes.changes.withLock { $0 }
        opened.server.answers(opened.harness, opened.result)
        // The note goes to the server first, then the queued notes to the agent, both of them, leaving the copy as
        // Send does: two changes there.
        #expect(await eventually { typed.texts.count == 1 })
        #expect(typed.texts.first?.contains("Seen online") == true)
        #expect(typed.texts.first?.contains("Written offline") == true)
        #expect(await eventually { opened.server.notes.changes.withLock { $0 } == changesBefore + 2 })
        #expect(await eventually { review.notes(of: workspace).isEmpty && !review.isTargetQueued })
        #expect(await eventually { opened.server.notes.texts(of: key).isEmpty })
        #expect(review.heldNotes == nil)
        await opened.server.client.disconnect()
    }

    @Test func cancelLeavesTheNotesUnsentAndSendGoesAtOnceWhileTheServerAnswers() async throws {
        let opened = try await opened()
        let place = opened.place
        let workspace = place.workspaces[0]
        let review = Self.review(of: place)
        await review.notesReady()
        review.review(workspace)
        opened.harness.store.machines.noteUnreached(opened.server.name)
        review.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "two", text: "Later")
        review.queueNotes()
        #expect(review.isTargetQueued)
        review.cancelQueuedNotes()
        #expect(!review.isTargetQueued)
        #expect(review.heldNotes?.queued == [])
        await opened.server.client.disconnect()
    }

    @Test func notesHeldWhenTheProjectClosesAreKeptAtOnce() async throws {
        let opened = try await opened()
        let place = opened.place
        let review = Self.review(of: place)
        await review.notesReady()
        review.review(place.workspaces[0])
        opened.harness.store.machines.noteUnreached(opened.server.name)
        // Wait for the write of going offline, then write a note and close before the next one.
        #expect(await eventually { await opened.server.cache.saved[opened.result.hostId] != nil })
        review.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Closed at once")
        let project = try #require(place.home)
        opened.harness.store.closeProject(project)
        let kept = await eventually {
            await opened.server.cache.saved[opened.result.hostId]?.places.first?.heldNotes?.notes.values
                .flatMap(\.notes).map(\.note.text) == ["Closed at once"]
        }
        #expect(kept)
        await opened.server.client.disconnect()
    }

    @Test func notesHeldAtQuitComeBackFromTheCacheAndGoOnceTheServerAnswers() async throws {
        let opened = try await opened()
        let key = PathKey.normalized(opened.place.workspaces[0].path)
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 1, code: "one", text: "From the last run", isOnRemovedLine: false),
            onRemovedLine: false
        )
        var snapshot = opened.place.snapshot(home: URL(filePath: "/home/dev", directoryHint: .isDirectory))
        snapshot.heldNotes = HeldReviewNotes(base: [:], notes: [key: CopyReviewNotes(notes: [note])], queued: [])

        let relaunch = Harness(servers: opened.server.parts)
        let reopened = await relaunch.open()
        _ = try await opened.server.add(to: relaunch, project: reopened)
        relaunch.store.machines.caches[opened.result.hostId] = MachineCache(places: [snapshot])
        relaunch.store.syncPlaces(of: reopened)
        let cached = try #require(reopened.placeStores.first)
        #expect(!cached.isPlaceLive)
        let review = Self.review(of: cached)
        await review.notesReady()
        #expect(review.notesByCopy[key]?.map(\.note.text) == ["From the last run"])
        #expect(review.heldNotes != nil)
        #expect(opened.server.notes.texts(of: key).isEmpty)

        opened.server.answers(relaunch, opened.result)
        #expect(await eventually { opened.server.notes.texts(of: key) == ["From the last run"] })
        #expect(review.heldNotes == nil)
        await opened.server.client.disconnect()
    }

    @Test func anEditWaitsForTheServerAndIsSavedOnceItAnswers() async throws {
        let opened = try await opened()
        let place = opened.place
        let files = FakeProjectFiles()
        let store = FilesStore(
            project: place,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let file = place.main.path.appending(path: "a.py")
        files.put(file, "one\n")
        let document = store.open("a.py", in: place.main.path)
        #expect(await eventually { document.content == .text })
        opened.harness.store.machines.noteUnreached(opened.server.name)
        store.edited(document, text: "two\n")
        await store.save(document)
        #expect(document.saveState == .offline)
        #expect(document.isDirty)
        #expect(files.text(file) == "one\n")
        // Typing on keeps the state in sight.
        store.edited(document, text: "three\n")
        #expect(document.saveState == .offline)

        // A file not open waits too: it opens once the server answers.
        let other = place.main.path.appending(path: "b.py")
        files.put(other, "bee\n")
        files.failsSnapshots.withLock { $0 = true }
        let unopened = store.open("b.py", in: place.main.path)
        #expect(await eventually { unopened.content != .loading })
        files.failsSnapshots.withLock { $0 = false }

        opened.server.answers(opened.harness, opened.result)
        #expect(await eventually { unopened.content == .text && unopened.buffer == "bee\n" })
        #expect(await eventually { files.text(file) == "three\n" })
        #expect(await eventually { document.saveState == .saved && !document.isDirty })
        await opened.server.client.disconnect()
    }
}
