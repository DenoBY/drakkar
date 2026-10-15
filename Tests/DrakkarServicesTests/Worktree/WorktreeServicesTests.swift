import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Worktree marker, occupancy and admin", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeServicesTests {
    let store = WorktreeMarkerStore(git: TempRepository.client)

    @Test("The marker survives a write and a read; absent or corrupt reads as nil")
    func markerRoundtrip() async throws {
        let fixture = try await WorktreeFixture()
        #expect(try await store.read(in: fixture.workspace) == nil)

        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: fixture.repo.url.path(percentEncoded: false),
            name: "ws-1",
            branch: "feature/x",
            base: "main",
            parent: fixture.repo.url.path(percentEncoded: false)
        )
        try await store.write(marker, in: fixture.workspace)
        #expect(try await store.read(in: fixture.workspace) == marker)
        #expect(WorktreeMarkerStore.read(gitdir: try await fixture.gitdir(of: fixture.workspace)) == marker)

        let file = try await TempRepository.client.gitPath("drakkar.json", in: fixture.workspace)
        try Data("{not json".utf8).write(to: file)
        #expect(try await store.read(in: fixture.workspace) == nil)
    }

    @Test("Finds a process working inside a worktree and the locks on others")
    func occupancy() async throws {
        let fixture = try await WorktreeFixture()
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["30"]
        let folder = fixture.workspace.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sleeper.currentDirectoryURL = folder
        try sleeper.run()
        defer { sleeper.terminate() }
        let pid = sleeper.processIdentifier
        try await fixture.repo.git(
            "worktree",
            "lock",
            "--reason",
            "someone",
            fixture.external.path(percentEncoded: false)
        )
        try await fixture.lockCopy(pid: pid, start: try await startTime(of: pid))

        let inventory = try await fixture.inventory()
        let occupancy = SystemWorktreeOccupancy(runner: TempRepository.runner)
        let reasons = await occupancy.busyReasons(of: inventory.entries)

        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        #expect(reasons[workspace] == [.process(pid: pid, name: "sleep")])
        let main = try #require(inventory.entries.first).worktree.path
        #expect(reasons[main] == [])
        #expect(reasons[try #require(inventory.entry(fixture.copy)).worktree.path] == [.claudeLock(alive: true)])
        #expect(
            reasons[try #require(inventory.entry(fixture.external)).worktree.path] == [.foreignLock(reason: "someone")]
        )
    }

    @Test("A Claude lock is alive only while its pid runs with the recorded start time")
    func claudeLockLiveness() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { sleeper.terminate() }
        let pid = sleeper.processIdentifier
        let occupancy = SystemWorktreeOccupancy(runner: TempRepository.runner)

        #expect(await occupancy.isClaudeLockAlive(pid: Int(pid), start: try await startTime(of: pid)))
        #expect(await occupancy.isClaudeLockAlive(pid: Int(pid), start: nil))
        #expect(await !occupancy.isClaudeLockAlive(pid: Int(pid), start: "Thu Jan  1 00:00:00 1970"))
        #expect(await !occupancy.isClaudeLockAlive(pid: Int(Int32.max), start: nil))
    }

    @Test("Dropping an entry refuses a live worktree and removes a stale one")
    func dropEntry() async throws {
        let fixture = try await WorktreeFixture()
        let commonDir = try await TempRepository.client.commonDir(in: fixture.repo.url)
        let admin = WorktreeAdmin()

        let live = try await fixture.gitdir(of: fixture.workspace).lastPathComponent
        #expect(throws: WorktreeAdminError.self) { try admin.dropEntry(id: live, commonDir: commonDir) }
        #expect(throws: WorktreeAdminError.invalidID("../x")) { try admin.dropEntry(id: "../x", commonDir: commonDir) }

        let staleGitdir = try await fixture.gitdir(of: fixture.external)
        try FileManager.default.removeItem(at: fixture.external)
        try admin.dropEntry(id: staleGitdir.lastPathComponent, commonDir: commonDir)
        #expect(!FileManager.default.fileExists(atPath: staleGitdir.path(percentEncoded: false)))
        let listed = try await TempRepository.client.worktrees(in: fixture.repo.url)
        #expect(listed.count == 3)
        #expect(!listed.contains { samePath($0.path, fixture.external) })
    }

    private func startTime(of pid: Int32) async throws -> String {
        let result = try await TempRepository.runner.run(
            ProcessRequest(
                executable: "/bin/ps",
                arguments: ["-o", "lstart=", "-p", String(pid)],
                environment: ["LC_ALL": "C", "TZ": "UTC"]
            )
        )
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
