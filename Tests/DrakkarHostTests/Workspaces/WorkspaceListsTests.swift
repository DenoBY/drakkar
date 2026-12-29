import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// How the host tells a list's changes and which changes on its disk read the list again.
@Suite("The host's lists of workspaces")
struct WorkspaceListsTests {
    private let filter = ListEventFilter(
        commonDir: "/private/tmp/r/.git",
        workspaces: "/w/repo",
        listed: ["/tmp/r", "/w/repo/ws-1"],
        records: WorkspaceLists.recordFiles
    )

    private func touches(_ path: String, _ flags: FileEvent.Flags = .modified) -> Bool {
        filter.touchesList([FileEvent(path: path, flags: flags)])
    }

    @Test("Git's records of worktrees and what comes or goes in the workspaces folder read the list again")
    func touching() {
        for path in [
            "/tmp/r/.git/worktrees", "/tmp/r/.git/worktrees/ws-2", "/private/tmp/r/.git/worktrees/ws-1/locked",
            "/tmp/r/.git/worktrees/ws-1/gitdir", "/tmp/r/.git/worktrees/ws-1/drakkar.json", "/w/repo/ws-3",
            "/w/repo/ws-1", "/w/repo", "/w/repo/ws-1/.git", "/tmp/r/.git/HEAD",
        ] {
            #expect(touches(path), "\(path)")
        }
        #expect(touches("/elsewhere", .mustRescan))
    }

    @Test("A worktree's work, git's other files and files inside a workspace leave the list alone")
    func notTouching() {
        for path in [
            "/tmp/r/.git/worktrees/ws-1/HEAD", "/tmp/r/.git/worktrees/ws-1/index",
            "/tmp/r/.git/worktrees/ws-1/logs/HEAD", "/tmp/r/.git/logs/HEAD", "/tmp/r/.git/HEAD.lock",
            "/tmp/r/.git/objects/ab/cdef", "/tmp/r/.git/refs/heads/main", "/w/repo/ws-1/src/a.swift",
            "/w/repo/ws-1/node_modules", "/w/repo/ws-1/src/.git",
        ] {
            #expect(!touches(path), "\(path)")
        }
    }

    @Test("A list tells what came, changed and went by path; a new commit alone changes nothing")
    func changes() {
        func entry(_ path: String, head: String, branch: String) -> ClassifiedWorktree {
            ClassifiedWorktree(
                worktree: Worktree(path: URL(filePath: path, directoryHint: .isDirectory), head: head, branch: branch),
                kind: .external
            )
        }
        let before = Inventory(entries: [
            entry("/r", head: "a", branch: "main"), entry("/w/ws-1", head: "b", branch: "one"),
            entry("/w/ws-2", head: "c", branch: "two"),
        ])
        let after = Inventory(entries: [
            entry("/r", head: "z", branch: "main"), entry("/w/ws-1", head: "b", branch: "renamed"),
            entry("/w/ws-3", head: "d", branch: "three"),
        ])
        let told = WorkspaceLists.changes(from: before, to: after).map { "\($0.0) \($0.1.lastPathComponent)" }
        #expect(told == ["changed ws-1", "created ws-3", "removed ws-2"])
    }
}

/// How a followed list keeps up with its disk when its watches tell nothing.
@Suite(.hangGuard)
struct WorkspaceListsFollowingTests {
    private func lists(
        of repository: TempRepository,
        inventory: any WorktreeInventory,
        told: ToldNews
    ) async -> WorkspaceLists {
        let lists = WorkspaceLists(
            inventory: inventory,
            git: TempRepository.client,
            // Tells nothing: only the host's own reading can find a change.
            watcher: SilentWatcher(),
            agents: AgentRegistry([]),
            log: DrakkarLog.silent
        ) { news in
            told.names.withLock { $0.append("\(news.kind) \(news.event.workspace.lastPathComponent)") }
        }
        await lists.laidOut(
            repository.url,
            as: WorktreeLayout(root: repository.url.deletingLastPathComponent(), repoKey: "workspaces")
        )
        return lists
    }

    private static func inventory(home: URL) -> DiskWorktreeInventory {
        DiskWorktreeInventory(
            git: TempRepository.client,
            agents: AgentRegistry([]),
            probes: [:],
            home: home,
            creationDate: { _ in nil },
            log: DrakkarLog.silent
        )
    }

    @Test("A worktree added after the read and before the watches begin comes as news all the same")
    func changeBeforeTheWatches() async throws {
        let repository = try await TempRepository()
        try repository.write("README.md", "readme")
        _ = try await repository.commitAll("initial")
        let workspace = repository.sibling("workspaces").appending(path: "ws-1")
        let url = repository.url
        let inventory = ChangingAfterTheFirstRead(inner: Self.inventory(home: repository.sibling("home"))) {
            _ = try? await TempRepository.git(["worktree", "add", "--quiet", "-b", "ws-1", workspace.path], in: url)
        }
        let told = ToldNews()
        let lists = await lists(of: repository, inventory: inventory, told: told)

        let listed = try await lists.list(repository.url, origin: "test")

        #expect(listed.entries.count == 1)
        #expect(await eventually { told.names.withLock { $0 } == ["created ws-1"] })
        #expect(await lists.current(of: repository.url)?.entries.count == 2)
    }

    @Test("Read again on the host's word, a followed list has a worktree its watches have not told of")
    func readAgain() async throws {
        let repository = try await TempRepository()
        try repository.write("README.md", "readme")
        _ = try await repository.commitAll("initial")
        let told = ToldNews()
        let inventory = ChangingAfterTheFirstRead(inner: Self.inventory(home: repository.sibling("home"))) {}
        let lists = await lists(of: repository, inventory: inventory, told: told)
        _ = try await lists.list(repository.url, origin: "test")
        // The read the new watches start, which finds nothing new.
        #expect(await eventually { inventory.reads.withLock { $0 } == 2 })
        // That read follows its folders in its turn, after the count: had the worktree come meanwhile, a watch of its
        // folder would start and read the list again by itself, midway through `worktree add` or after it. A read
        // after it waits for that turn to end.
        _ = try await lists.list(repository.url, origin: "test")
        let workspace = repository.sibling("workspaces").appending(path: "ws-1")
        _ = try await repository.git("worktree", "add", "--quiet", "-b", "ws-1", workspace.path)
        #expect(await lists.current(of: repository.url)?.entries.count == 1)

        await lists.readAgain(repository.url)

        #expect(await lists.current(of: repository.url)?.entries.count == 2)
        #expect(told.names.withLock { $0 } == ["created ws-1"])
    }
}

/// Reads worktrees with `inner` and runs `change` once, after the first read and before it answers: a change that
/// lands while the list starts following its folders.
private final class ChangingAfterTheFirstRead: WorktreeInventory {
    private let inner: any WorktreeInventory
    private let change: Mutex<(@Sendable () async -> Void)?>
    /// How many reads ended.
    let reads = Mutex(0)

    init(inner: any WorktreeInventory, change: @escaping @Sendable () async -> Void) {
        self.inner = inner
        self.change = Mutex(change)
    }

    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        let read = try await inner.inventory(
            of: repository,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot
        )
        if let change = change.withLock({ $0.take() }) { await change() }
        reads.withLock { $0 += 1 }
        return read
    }

    func forgetEntry(gitdir: URL) async throws {
        try await inner.forgetEntry(gitdir: gitdir)
    }
}

/// What a list told, as `<kind> <workspace>`.
private final class ToldNews: Sendable {
    let names = Mutex<[String]>([])
}

/// A watcher whose streams never tell anything.
private struct SilentWatcher: FolderWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { _ in }
    }

    func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]> {
        AsyncStream { _ in }
    }
}
