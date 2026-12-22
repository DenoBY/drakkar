import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

/// `workspace.inventory`, `workspace.forgetEntry`, `workspace.busy` and `workspace.processes.*`: a client lists,
/// forgets and checks a repository's worktrees on this Mac's host as the host's own code does.
@Suite("Worktrees over the host", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreesOverHostTests {
    private static func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
    }

    /// The engine, which the test keeps while it calls, and its worktrees through a connected client.
    private static func connected(home: URL) async throws -> (engine: HostEngine, worktrees: HostWorktrees) {
        let engine = HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: DarwinPlatform(processes: TempRepository.appRunner),
            storage: .inMemory,
            adapters: HostAgentAdapters([
                ClaudeHostAdapter(
                    folders: ClaudeFolders(
                        root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID())")
                    )
                )
            ]),
            home: home
        )
        let client = client()
        try await client.connect(over: await engine.connectInMemory())
        return (engine, HostWorktrees(client: client))
    }

    @Test("The inventory, what keeps each worktree busy and Forget come from the host")
    func worktreesComeFromTheHost() async throws {
        let fixture = try await WorktreeFixture()
        let (engine, host) = try await Self.connected(home: fixture.repo.sibling("home"))
        defer { withExtendedLifetime(engine) {} }
        try await fixture.repo.git(
            "worktree",
            "lock",
            "--reason",
            "someone",
            fixture.external.path(percentEncoded: false)
        )

        let inventory = try await host.inventory(
            of: fixture.repo.url,
            inRepositoryFolder: ".worktrees",
            drakkarRoot: fixture.root
        )
        let local = try await fixture.inventory()
        #expect(inventory.entries == local.entries)
        #expect(inventory.nestedByCopy == local.nestedByCopy)
        #expect(inventory.gitdirs == local.gitdirs)
        // Times go over the wire to the millisecond.
        #expect(Set(inventory.madeAt.keys) == Set(local.madeAt.keys))
        #expect(
            local.madeAt.allSatisfy {
                abs(($0.value.timeIntervalSince(inventory.madeAt[$0.key] ?? .distantPast))) < 0.001
            }
        )
        let external = try #require(inventory.entry(fixture.external))
        let busy = await host.busyReasons(of: inventory.entries)
        #expect(busy[external.worktree.path] == [.foreignLock(reason: "someone")])
        #expect(busy.count == inventory.entries.count)

        let gitdir = try #require(inventory.gitdirs[external.worktree.path])
        await #expect(throws: WorktreeEntryError.self) { try await host.forgetEntry(gitdir: gitdir) }
        try await fixture.repo.git("worktree", "unlock", fixture.external.path(percentEncoded: false))
        try FileManager.default.removeItem(at: fixture.external)
        try await host.forgetEntry(gitdir: gitdir)
        await #expect(throws: WorktreeEntryError.entryNotFound(id: gitdir.lastPathComponent)) {
            try await host.forgetEntry(gitdir: gitdir)
        }
        let after = try await host.inventory(
            of: fixture.repo.url,
            inRepositoryFolder: ".worktrees",
            drakkarRoot: fixture.root
        )
        #expect(after.entry(fixture.external) == nil)
    }

    @Test("The host tells which processes run and which carry a variable")
    func processesAreAskedOfTheHost() async throws {
        let (engine, host) = try await Self.connected(home: FileManager.default.temporaryDirectory)
        defer { withExtendedLifetime(engine) {} }
        let own = ProcessInfo.processInfo.processIdentifier

        #expect(await host.runningProcesses(among: [own, Int32.max]) == [own])
        #expect(await host.marked(among: [own], carrying: "DRAKKAR_NO_SUCH_VARIABLE", oneOf: ["1"]).isEmpty)
    }

    @Test("A host that cannot be asked lists and forgets nothing, checks no worktree, counts every process running")
    func unansweredHost() async throws {
        let host = HostWorktrees(client: Self.client())
        let main = ClassifiedWorktree(
            worktree: Worktree(path: URL(filePath: "/repo/"), head: nil, branch: "main"),
            kind: .main
        )

        await #expect(throws: (any Error).self) {
            try await host.inventory(of: URL(filePath: "/repo/"), inRepositoryFolder: ".worktrees", drakkarRoot: nil)
        }
        await #expect(throws: (any Error).self) {
            try await host.forgetEntry(gitdir: URL(filePath: "/repo/.git/worktrees/x/"))
        }
        #expect(await host.busyReasons(of: [main]) == [main.worktree.path: [.unchecked]])
        #expect(await host.runningProcesses(among: [1, 2]) == [1, 2])
        #expect(await host.stop([1, 2], carrying: "DRAKKAR_TOKEN", oneOf: ["t"]) == [1, 2])
        #expect(await host.marked(among: [1, 2], carrying: "DRAKKAR_TOKEN", oneOf: ["t"]).isEmpty)
    }
}
