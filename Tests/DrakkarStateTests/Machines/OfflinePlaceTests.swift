import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Observation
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
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty && place.places.isLive })
        return Opened(harness: harness, server: server, place: place, result: result)
    }

    /// What Send typed into agents' prompts.
    final class Typed {
        var texts: [String] = []
    }

    private static func review(of place: ProjectStore, in app: AppStore, typed: Typed? = nil) -> ReviewStore {
        center(of: app, typed: typed).store(for: place)
    }

    private static func center(of app: AppStore, typed: Typed? = nil) -> ReviewCenter {
        let center = ReviewCenter(
            services: ReviewServices(
                trash: { _, _ in },
                readFile: { _, _ in nil },
                fileSize: { _, _ in nil },
                rollBackBlocks: { _ in .changedOnDisk },
                details: FakeDetails()
            ),
            app: app
        )
        let terminals = AgentTerminals()
        terminals.send = { text, _ in
            typed?.texts.append(text)
            return typed != nil
        }
        center.delegate = terminals
        // The center lives with the review in these tests: the window keeps it in the app.
        held.append((center, terminals))
        return center
    }

    private static var held: [(ReviewCenter, AgentTerminals)] = []

    /// The place's workspace with an agent whose pane takes what Send types, reviewed by the review of `typed`.
    private struct Agent {
        let workspace: WorkspaceModel
        let key: String
        let pane: PaneModel
        let review: ReviewStore
    }

    private func agent(in opened: Opened, typed: Typed?) async throws -> Agent {
        let place = opened.place
        let workspace = place.workspaces[0]
        let pane = try #require(
            place.tabState.addTab(in: workspace.path, kind: .defaultAgent, start: .new()).orderedPanes
                .first
        )
        #expect(await eventually { pane.status == .error })
        pane.command = PaneCommand(command: "attach s-9", directory: URL(filePath: "/"))
        let review = Self.review(of: place, in: opened.harness.store, typed: typed)
        await review.notebook.notesReady()
        review.review(workspace)
        return Agent(workspace: workspace, key: PathKey.normalized(workspace.path), pane: pane, review: review)
    }

    @Test func sendWhileTheServerIsAwayLeavesReviewAndWaitsInTheAgentsPaneUntilItAnswers() async throws {
        let opened = try await opened()
        let typed = Typed()
        let agent = try await agent(in: opened, typed: typed)
        let review = agent.review
        let key = agent.key
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Seen online")
        #expect(opened.server.notes.texts(of: key) == ["Seen online"])

        opened.harness.store.machines.noteUnreached(opened.server.name)
        #expect(!opened.place.places.isLive)
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Written offline")
        // Nothing reaches the server: the note waits here, over what the server last kept.
        #expect(opened.server.notes.texts(of: key) == ["Seen online"])
        let held = try #require(review.notebook.heldNotes)
        #expect(held.base[key]?.notes.map(\.note.text) == ["Seen online"])
        #expect(held.notes[key]?.notes.map(\.note.text) == ["Seen online", "Written offline"])
        let places = opened.harness.store.serverPlaces
        #expect(places.unsentNoteCount(onServer: opened.server.name) == 1)
        await review.notebook.sendNotes()
        #expect(typed.texts.isEmpty)
        #expect(review.notebook.notes(of: agent.workspace).isEmpty)
        #expect(review.notebook.waitingNoteCount(of: agent.pane) == 2)
        #expect(opened.place.activeTab === opened.place.tab(of: agent.pane))
        // A second Send adds to them.
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "two", text: "One more")
        await review.notebook.sendNotes()
        #expect(review.notebook.waitingNoteCount(of: agent.pane) == 3)
        #expect(opened.place.places.waitingNoteCount(in: agent.pane) == 3)
        #expect(places.unsentNoteCount(onServer: opened.server.name) == 3)
        // The cache of the server holds them for a relaunch.
        let cached = await eventually {
            let held = await opened.server.cache.saved[opened.result.hostId]?.places.first?.heldNotes
            return held?.waiting.map(\.pane) == [agent.pane.id] && held?.waiting.first?.notes.count == 3
        }
        #expect(cached)

        let changesBefore = opened.server.notes.changes.withLock { $0 }
        opened.server.answers(opened.harness, opened.result)
        // The notes the server kept leave it, as after Send, and the waiting ones go to the agent in one message.
        #expect(await eventually { typed.texts.count == 1 })
        #expect(typed.texts.first?.contains("Seen online") == true)
        #expect(typed.texts.first?.contains("Written offline") == true)
        #expect(typed.texts.first?.contains("One more") == true)
        #expect(await eventually { opened.server.notes.changes.withLock { $0 } == changesBefore + 1 })
        #expect(await eventually { review.notebook.waitingNoteCount(of: agent.pane) == 0 })
        #expect(opened.server.notes.texts(of: key).isEmpty)
        #expect(review.notebook.notes(of: agent.workspace).isEmpty)
        #expect(review.notebook.heldNotes == nil)
        await opened.server.client.disconnect()
    }

    @Test func cancelReturnsTheWaitingNotesToReviewUnsent() async throws {
        let opened = try await opened()
        let agent = try await agent(in: opened, typed: nil)
        let review = agent.review
        opened.harness.store.machines.noteUnreached(opened.server.name)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "two", text: "Later")
        await review.notebook.sendNotes()
        review.notebook.addNote(path: "a.py", line: 3, onRemovedLine: false, code: "three", text: "Written after")
        #expect(review.notebook.waitingNoteCount(of: agent.pane) == 1)
        opened.place.places.cancelWaitingNotes(in: agent.pane)
        #expect(review.notebook.waitingNoteCount(of: agent.pane) == 0)
        #expect(review.notebook.notes(of: agent.workspace).map(\.note.text) == ["Later", "Written after"])
        #expect(review.notebook.heldNotes?.waiting == [])
        #expect(review.notice == nil)
        await opened.server.client.disconnect()
    }

    @Test func cancelInAPaneBeforeReviewOpenedTakesTheNotesTheLastRunLeftAndTellsThePane() async throws {
        let opened = try await opened()
        let place = opened.place
        let workspace = place.workspaces[0]
        let key = PathKey.normalized(workspace.path)
        let pane = try #require(
            place.tabState.addTab(in: workspace.path, kind: .defaultAgent, start: .new()).orderedPanes
                .first
        )
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 1, code: "one", text: "Sent last run", isOnRemovedLine: false),
            onRemovedLine: false
        )
        opened.harness.store.machines.noteUnreached(opened.server.name)
        opened.harness.store.reviews = Self.center(of: opened.harness.store)
        place.places.cachedHeldNotes = HeldReviewNotes(
            base: [:],
            notes: [:],
            waiting: [WaitingReviewNotes(copy: key, pane: pane.id, notes: [note])]
        )
        #expect(place.places.waitingNoteCount(in: pane) == 1)
        let changed = Mutex(false)
        withObservationTracking {
            _ = place.places.waitingNoteCount(in: pane)
        } onChange: {
            changed.withLock { $0 = true }
        }
        place.places.cancelWaitingNotes(in: pane)
        #expect(changed.withLock { $0 })
        #expect(place.places.waitingNoteCount(in: pane) == 0)
        let review = try #require(place.review)
        #expect(review.notebook.notes(of: workspace).map(\.note.text) == ["Sent last run"])
        await opened.server.client.disconnect()
    }

    @Test func notesWaitingForNoPaneWaitForTheCopysAgent() async throws {
        let opened = try await opened()
        let place = opened.place
        let workspace = place.workspaces[0]
        let key = PathKey.normalized(workspace.path)
        let pane = try #require(
            place.tabState.addTab(in: workspace.path, kind: .defaultAgent, start: .new()).orderedPanes
                .first
        )
        #expect(await eventually { pane.status == .error })
        pane.command = PaneCommand(command: "attach s-9", directory: URL(filePath: "/"))
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 1, code: "one", text: "Queued before", isOnRemovedLine: false),
            onRemovedLine: false
        )
        opened.harness.store.machines.noteUnreached(opened.server.name)
        place.places.cachedHeldNotes = HeldReviewNotes(
            base: [:],
            notes: [:],
            waiting: [WaitingReviewNotes(copy: key, pane: nil, notes: [note])]
        )
        #expect(place.places.waitingNoteCount(in: pane) == 0)
        let review = Self.review(of: place, in: opened.harness.store)
        await review.notebook.notesReady()
        #expect(review.notebook.notesByCopy[key] == nil)
        #expect(review.notebook.waitingNoteCount(of: pane) == 1)
        #expect(review.notebook.heldNotes?.waiting.first?.pane == nil)
        await opened.server.client.disconnect()
    }

    @Test func notesHeldWhenTheProjectClosesAreKeptAtOnce() async throws {
        let opened = try await opened()
        let place = opened.place
        let review = Self.review(of: place, in: opened.harness.store)
        await review.notebook.notesReady()
        review.review(place.workspaces[0])
        opened.harness.store.machines.noteUnreached(opened.server.name)
        // Wait for the write of going offline, then write a note and close before the next one.
        #expect(await eventually { await opened.server.cache.saved[opened.result.hostId] != nil })
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Closed at once")
        let project = try #require(place.places.home)
        opened.harness.store.appWindows.closeProject(project)
        let kept = await eventually {
            await opened.server.cache.saved[opened.result.hostId]?.places.first?.heldNotes?.notes.values
                .flatMap(\.notes).map(\.note.text) == ["Closed at once"]
        }
        #expect(kept)
        await opened.server.client.disconnect()
    }

    @Test func aServerRemovedWhileAwayLosesWhatThisMacKeptOfItAndItsNeighbourKeepsAll() async throws {
        let opened = try await opened()
        let (store, host) = (opened.harness.store, opened.result.hostId)
        let neighbour = HostID(rawValue: "neighbour")
        var saved = SavedServer(name: "dev-2", address: "dev@dev-2")
        saved.hostId = neighbour.rawValue
        // A client of its own, never connected: notices read through a live one would move the place kept below.
        let away = PlaceStoresTests.Server(workspaces: []).client
        store.machines.add(saved, link: PlaceStoresTests.Link(client: away))
        store.machines.caches[neighbour] = MachineCache(notices: NoticePlace(journal: UUID(), seq: 7))
        store.keepCacheSoon(of: neighbour)
        let review = Self.review(of: opened.place, in: store)
        await review.notebook.notesReady()
        review.review(opened.place.workspaces[0])
        store.machines.noteUnreached(opened.server.name)
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "one", text: "Never sent")
        let kept = await eventually {
            let saved = await opened.server.cache.saved
            return saved[host]?.places.first?.heldNotes != nil && saved[neighbour]?.notices?.seq == 7
        }
        #expect(kept, "A server that only does not answer keeps all")

        store.serverPlaces.keepCache(of: host)
        await store.machines.remove(opened.server.name)
        #expect(store.machines.caches[host] == nil)
        review.notebook.addNote(path: "a.py", line: 2, onRemovedLine: false, code: "two", text: "After")
        await store.serverPlaces.keepPlaceCaches()
        let left = await opened.server.cache.saved
        #expect(left[host] == nil)
        #expect(left[neighbour]?.notices?.seq == 7)
        #expect(Set(left.keys).isSubset(of: [neighbour, store.services.thisMacId]))
        await opened.server.client.disconnect()
    }

    @Test func notesHeldAtQuitComeBackFromTheCacheAndGoOnceTheServerAnswers() async throws {
        let opened = try await opened()
        let key = PathKey.normalized(opened.place.workspaces[0].path)
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 1, code: "one", text: "From the last run", isOnRemovedLine: false),
            onRemovedLine: false
        )
        var snapshot = opened.place.places.snapshot(home: URL(filePath: "/home/dev", directoryHint: .isDirectory))
        snapshot.heldNotes = HeldReviewNotes(base: [:], notes: [key: CopyReviewNotes(notes: [note])])

        let relaunch = Harness(servers: opened.server.parts)
        let reopened = await relaunch.open()
        _ = try await opened.server.add(to: relaunch, project: reopened)
        relaunch.store.machines.caches[opened.result.hostId] = MachineCache(places: [snapshot])
        relaunch.store.serverPlaces.syncPlaces(of: reopened)
        let cached = try #require(reopened.places.stores.first)
        #expect(!cached.places.isLive)
        let review = Self.review(of: cached, in: relaunch.store)
        await review.notebook.notesReady()
        #expect(review.notebook.notesByCopy[key]?.map(\.note.text) == ["From the last run"])
        #expect(review.notebook.heldNotes != nil)
        #expect(opened.server.notes.texts(of: key).isEmpty)

        opened.server.answers(relaunch, opened.result)
        #expect(await eventually { opened.server.notes.texts(of: key) == ["From the last run"] })
        #expect(review.notebook.heldNotes == nil)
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
