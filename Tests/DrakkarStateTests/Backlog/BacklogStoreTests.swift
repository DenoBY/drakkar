import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Backlog storage whose read waits until the test lets it go, recording what is kept.
private final class HeldBacklogStorage: BacklogStorage {
    private let saved: Backlog
    private let gate = AsyncStream<Void>.makeStream()
    private let keptBacklogs = Mutex<[Backlog]>([])

    init(saved: Backlog) {
        self.saved = saved
    }

    /// What was kept, oldest first.
    var kept: [Backlog] { keptBacklogs.withLock { $0 } }

    /// Lets the read finish.
    func release() {
        gate.continuation.yield()
        gate.continuation.finish()
    }

    /// Makes every read after it fail, as a host that cannot be reached does.
    let fails = Mutex(false)

    func load(project: String) async -> Backlog? {
        for await _ in gate.stream { break }
        return fails.withLock { $0 } ? nil : saved
    }

    func keep(_ backlog: Backlog, project: String, previous: Backlog) {
        keptBacklogs.withLock { $0.append(backlog) }
    }

    func flush() async {}
}

@MainActor
@Suite("Backlog store", .hangGuard)
struct BacklogStoreTests {
    private static let workspace = "/projects/drakkar/.worktrees/ws-1"
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A saved backlog: #1 in progress in ``workspace``, #2 in Todo.
    private static func saved() throws -> Backlog {
        var backlog = Backlog()
        try backlog.add(title: "Git log keeps the old branch", label: .bug, at: now)
        try backlog.add(title: "Show the Todo count", at: now)
        let link = BacklogLink.workspace(BacklogWorkspace(path: workspace, branch: "fix/git-log-keeps"))
        try backlog.take(1, link: link, listed: { _ in true })
        return backlog
    }

    @Test("Events before the read wait for it and apply to the saved tasks; nothing is written before")
    func eventsWaitForRead() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        store.startLoading()
        store.record(.merged(workspace: Self.workspace, commit: "m1", at: Self.now))
        #expect(throws: BacklogError.notLoaded) { try store.add(title: "Too early") }
        #expect(!store.isLoaded)
        #expect(storage.kept.isEmpty)
        storage.release()
        await store.load()
        #expect(store.task(1)?.status == .done)
        #expect(store.task(1)?.commit == "m1")
        let written = try #require(storage.kept.last)
        #expect(written.tasks.map(\.number) == [2, 1])
        #expect(written.task(1)?.status == .done)
        #expect(written.nextNumber == 3)
    }

    @Test("A read slower than the loading delay shows loading until the backlog is read")
    func loadingShownWhileSlow() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            loadingDelay: .milliseconds(20),
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        store.startLoading()
        #expect(!store.isLoadingShown)
        #expect(await eventually { store.isLoadingShown })
        #expect(!store.isLoaded)
        storage.release()
        await store.load()
        #expect(store.isLoaded)
        #expect(!store.isLoadingShown)
    }

    @Test("A read that ends before the loading delay leaves loading off")
    func quickReadShowsNoLoading() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        // Longer than any run takes to read, so the delay never runs out here: only the read acts.
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            loadingDelay: .seconds(60),
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        storage.release()
        await store.load()
        #expect(store.isLoaded)
        #expect(!store.isLoadingShown)
    }

    @Test("A backlog read again while the host cannot be read stays as it is")
    func failedReloadKeepsTheBacklog() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        storage.release()
        await store.load()
        try store.add(title: "Written here")
        let shown = store.backlog
        storage.fails.withLock { $0 = true }
        await store.reload()
        #expect(store.backlog == shown)
    }

    @Test("Without events, reading writes nothing; a change after it keeps the saved tasks")
    func changeAfterRead() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        store.now = { Self.now }
        storage.release()
        await store.load()
        #expect(storage.kept.isEmpty)
        let task = try store.add(title: "New", label: .idea)
        #expect(task.number == 3)
        #expect(storage.kept.last?.tasks.map(\.number) == [3, 2, 1])
    }

    @Test("A Delete and its Undo before the read both apply after it, in order")
    func deleteAndUndoBeforeRead() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        store.startLoading()
        let batch = UUID()
        store.record(.deleted(workspace: Self.workspace, batch: batch))
        store.record(.deletionUndone(batch: batch))
        storage.release()
        await store.load()
        #expect(store.task(1)?.status == .inProgress)
        #expect(store.task(1)?.link?.workspace?.path == Self.workspace)
    }

    @Test("The read forgets the Deletes the trash no longer keeps; one it keeps stays for its Undo")
    func readForgetsGoneDeletes() async throws {
        var saved = try Self.saved()
        let kept = UUID()
        let gone = UUID()
        saved.apply(.deleted(workspace: Self.workspace, batch: gone))
        let other = BacklogWorkspace(path: "/projects/drakkar/.worktrees/ws-2", branch: nil)
        try saved.take(2, link: .workspace(other), listed: { _ in false })
        saved.apply(.deleted(workspace: other.path, batch: kept))
        let storage = HeldBacklogStorage(saved: saved)
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { _ in false },
            isUndoable: { $0 == kept }
        )
        storage.release()
        await store.load()
        #expect(store.task(1)?.deletion == nil)
        #expect(store.task(1)?.status == .todo)
        #expect(store.task(2)?.deletion?.batch == kept)
        #expect(storage.kept.last?.task(1)?.deletion == nil)
    }

    @Test("A listed workspace holds its task")
    func listedWorkspaceHolds() async throws {
        let storage = HeldBacklogStorage(saved: try Self.saved())
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: storage,
            isListed: { $0 == Self.workspace },
            isUndoable: { _ in false }
        )
        storage.release()
        await store.load()
        let task = try #require(store.task(1))
        #expect(store.isHeld(task))
        #expect(throws: BacklogError.self) { try store.move(1, to: .todo) }
    }

    @Test("Tasks deleted one after another go back to their places when restored in the reverse order")
    func restoresInReverse() async throws {
        let store = BacklogStore(
            root: "/projects/drakkar",
            storage: nil,
            isListed: { _ in false },
            isUndoable: { _ in false }
        )
        await store.load()
        for title in ["A", "B", "C", "D", "E"] { try store.add(title: title) }
        let before = store.tasks.map(\.number)
        let removed = try [before[1], before[2], before[4]].map { try store.delete($0) }
        #expect(store.tasks.map(\.number) == [before[0], before[3]])
        for item in removed.reversed() { store.restore(item.task, at: item.index) }
        #expect(store.tasks.map(\.number) == before)
    }

    @Test("The app holds one backlog per root; a project's workspaces hold their tasks")
    func onePerRoot() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let backlog = try #require(harness.store.backlogs.backlog(for: project))
        #expect(harness.store.backlogs.backlog(for: project) === backlog)
        await backlog.load()
        let path = try #require(project.workspaces.first).path
        try backlog.add(title: "Task")
        try backlog.take(1, link: .workspace(BacklogWorkspace(path: PathKey.normalized(path), branch: nil)))
        #expect(backlog.isHeld(try #require(backlog.task(1))))
    }
}
