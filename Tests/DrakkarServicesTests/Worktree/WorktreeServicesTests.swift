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
        // The sleeper is this test's child; with a pid of no process as Drakkar's, it is someone else's.
        let occupancy = SystemWorktreeOccupancy(runner: TempRepository.runner, ownPID: Int32.max)
        let reasons = await occupancy.busyReasons(of: inventory.entries)

        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        #expect(reasons[workspace] == [.process(pid: pid, name: "sleep")])
        let main = try #require(inventory.entries.first).worktree.path
        #expect(reasons[main] == [])
        #expect(
            reasons[try #require(inventory.entry(fixture.copy)).worktree.path] == [
                .agentLock(agent: .claude, alive: true)
            ]
        )
        #expect(
            reasons[try #require(inventory.entry(fixture.external)).worktree.path] == [.foreignLock(reason: "someone")]
        )
    }

    @Test("Processes Drakkar started are not busy; one that runs outside its tree is")
    func ownDescendantsIgnored() async throws {
        let fixture = try await WorktreeFixture()
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = fixture.workspace
        try child.run()
        defer { child.terminate() }
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = [
            "-c", #"cd "$1" || exit 1; /bin/sleep 30 </dev/null >/dev/null 2>&1 & echo $!"#, "sh",
            fixture.workspace.path(percentEncoded: false),
        ]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let outside = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(outside, SIGTERM) }

        let inventory = try await fixture.inventory()
        let reasons = await SystemWorktreeOccupancy(runner: TempRepository.runner).busyReasons(of: inventory.entries)
        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        #expect(reasons[workspace] == [.process(pid: outside, name: "sleep")])
    }

    @Test("Counting tab processes reports what Drakkar's children started inside, not the children themselves")
    func tabProcessesCount() async throws {
        let fixture = try await WorktreeFixture()
        // A shell in place of a tab's: it stays, with a sleep it started, both inside the workspace.
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = [
            "-c", #"cd "$1" || exit 1; /bin/sleep 30 </dev/null >/dev/null 2>&1 & echo $!; wait"#, "sh",
            fixture.workspace.path(percentEncoded: false),
        ]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        defer { shell.terminate() }
        let text = String(bytes: output.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        let started = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(started, SIGTERM) }

        let inventory = try await fixture.inventory()
        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        let occupancy = SystemWorktreeOccupancy(runner: TempRepository.runner)
        #expect(await occupancy.busyReasons(of: inventory.entries, own: .ignored)[workspace] == [])
        let counted = await occupancy.busyReasons(of: inventory.entries, own: .tabProcesses)[workspace]
        #expect(counted == [.process(pid: started, name: "sleep")])
    }

    @Test("What quitting stops is only what a tab's shell runs and the locks of Drakkar's own claude")
    func stoppedByQuit() async throws {
        let fixture = try await WorktreeFixture()
        // A login and a shell in place of a tab's, both inside the workspace, with a sleep the shell started.
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = [
            "-c",
            #"cd "$1" || exit 1; /bin/sh -c '/bin/sleep 30 </dev/null >/dev/null 2>&1 & echo $!; wait'; :"#,
            "sh",
            fixture.workspace.path(percentEncoded: false),
        ]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        defer { shell.terminate() }
        let text = String(bytes: output.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        let started = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(started, SIGTERM) }
        // A sleep that outlived its shell belongs to launchd: someone else's, it goes on after a quit.
        let leaving = Process()
        leaving.executableURL = URL(filePath: "/bin/sh")
        leaving.arguments = [
            "-c", #"cd "$1" || exit 1; /bin/sleep 30 </dev/null >/dev/null 2>&1 & echo $!"#, "sh",
            fixture.workspace.path(percentEncoded: false),
        ]
        let leftOutput = Pipe()
        leaving.standardOutput = leftOutput
        try leaving.run()
        leaving.waitUntilExit()
        let left = String(bytes: leftOutput.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let outside = try #require(Int32(left.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(outside, SIGTERM) }
        // The claude that locked the copy, a descendant of this test as a pane's claude is of Drakkar.
        let holder = Process()
        holder.executableURL = URL(filePath: "/bin/sleep")
        holder.arguments = ["30"]
        try holder.run()
        defer { holder.terminate() }
        try await fixture.lockCopy(
            pid: holder.processIdentifier,
            start: try await startTime(of: holder.processIdentifier)
        )
        try await fixture.repo.git(
            "worktree",
            "lock",
            "--reason",
            "someone",
            fixture.external.path(percentEncoded: false)
        )

        let inventory = try await fixture.inventory()
        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        let copy = try #require(inventory.entry(fixture.copy)).worktree.path
        let external = try #require(inventory.entry(fixture.external)).worktree.path
        let own = await SystemWorktreeOccupancy(runner: TempRepository.runner)
            .busyReasons(of: inventory.entries, own: .stoppedByQuit)
        #expect(own[workspace] == [.process(pid: started, name: "sleep")])
        #expect(own[copy] == [.agentLock(agent: .claude, alive: true)])
        #expect(own[external] == [])
        // With a pid of no process as Drakkar's, all of it is someone else's.
        let others = await SystemWorktreeOccupancy(runner: TempRepository.runner, ownPID: Int32.max)
            .busyReasons(of: inventory.entries, own: .stoppedByQuit)
        #expect(others[workspace] == [])
        #expect(others[copy] == [])
    }

    @Test("A busy process goes by the command it was started as, not its executable's file; a tab's own is not busy")
    func namedByCommand() async throws {
        let fixture = try await WorktreeFixture()
        // Claude Code as installed: a version file run through a `claude` link, and as its own `ugrep`.
        let install = FileManager.default.temporaryDirectory
            .appending(path: "claude-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: install) }
        let version = install.appending(path: "2.1.310", directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: version)
        // A copied system binary is killed at launch until it is signed again.
        let sign = try await TempRepository.runner.run(
            ProcessRequest(executable: "/usr/bin/codesign", arguments: ["--force", "-s", "-", version.path])
        )
        try #require(sign.succeeded)
        let link = install.appending(path: "claude", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: version)

        let claude = try await start(link, as: "-" + link.path(percentEncoded: false), in: fixture.workspace)
        defer { claude.terminate() }
        let ugrep = try await start(version, as: "ugrep", in: fixture.workspace)
        defer { ugrep.terminate() }
        #expect(try await commandName(of: claude.processIdentifier) == "2.1.310")

        let inventory = try await fixture.inventory()
        let workspace = try #require(inventory.entry(fixture.workspace)).worktree.path
        // With a pid of no process as Drakkar's, both are someone else's, named as they were started.
        let others = await SystemWorktreeOccupancy(runner: TempRepository.runner, ownPID: Int32.max)
            .busyReasons(of: inventory.entries)
        let expected: Set<BusyReason> = [
            .process(pid: claude.processIdentifier, name: "claude"),
            .process(pid: ugrep.processIdentifier, name: "ugrep"),
        ]
        #expect(Set(others[workspace] ?? []) == expected)
        // As this test's children they are what a tab's claude is to Drakkar: none of them is busy.
        let own = await SystemWorktreeOccupancy(runner: TempRepository.runner).busyReasons(of: inventory.entries)
        #expect(own[workspace] == [])
    }

    /// Starts `executable` with `argv0` as its name in `folder`, and returns once it runs as that.
    private func start(_ executable: URL, as argv0: String, in folder: URL) async throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [
            "-c", #"cd "$1" || exit 1; exec -a "$2" "$3" 30"#, "sh",
            folder.path(percentEncoded: false), argv0, executable.path(percentEncoded: false),
        ]
        try process.run()
        for _ in 0..<250 {
            if SystemProcessCommandLines().arguments(of: process.processIdentifier)?.first == argv0 { return process }
            try await Task.sleep(for: .milliseconds(20))
        }
        process.terminate()
        throw CancellationError()
    }

    private func commandName(of pid: Int32) async throws -> String {
        let result = try await TempRepository.runner.run(
            ProcessRequest(executable: "/bin/ps", arguments: ["-o", "ucomm=", "-p", String(pid)])
        )
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("A process descends from itself and its parents' chain, so many generations below; a loop ends the walk")
    func descends() {
        let parents: [Int32: Int32] = [30: 20, 20: 10, 10: 1, 1: 0, 40: 1, 50: 51, 51: 50]
        #expect(SystemWorktreeOccupancy.descends(30, from: 10, parents: parents))
        #expect(SystemWorktreeOccupancy.descends(10, from: 10, parents: parents))
        #expect(!SystemWorktreeOccupancy.descends(40, from: 10, parents: parents))
        #expect(!SystemWorktreeOccupancy.descends(50, from: 10, parents: parents))
        #expect(!SystemWorktreeOccupancy.descends(99, from: 10, parents: parents))
        #expect(SystemWorktreeOccupancy.generation(of: 30, below: 10, parents: parents) == 2)
        #expect(SystemWorktreeOccupancy.generation(of: 10, below: 10, parents: parents) == 0)
        #expect(SystemWorktreeOccupancy.generation(of: 50, below: 10, parents: parents) == nil)
    }

    @Test("A Claude lock is alive only while its pid runs with the recorded start time")
    func claudeLockLiveness() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { sleeper.terminate() }
        let pid = sleeper.processIdentifier
        let probe = ClaudeCopyProbe(runner: TempRepository.runner)
        func lock(_ pid: Int32, start: String?) -> AgentLock {
            AgentLock(agent: .claude, holder: .subagent, name: "a1", pid: Int(pid), start: start)
        }

        #expect(await probe.isHolderAlive(lock(pid, start: try await startTime(of: pid))))
        #expect(await probe.isHolderAlive(lock(pid, start: nil)))
        #expect(await !probe.isHolderAlive(lock(pid, start: "Thu Jan  1 00:00:00 1970")))
        #expect(await !probe.isHolderAlive(lock(Int32.max, start: nil)))
    }

    @Test("Of the pids asked about, only those of processes that still run come back")
    func runningProcesses() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        let pid = sleeper.processIdentifier
        let occupancy = SystemWorktreeOccupancy(runner: TempRepository.runner)
        #expect(await occupancy.runningProcesses(among: [pid, Int32.max]) == [pid])

        sleeper.terminate()
        sleeper.waitUntilExit()
        #expect(await occupancy.runningProcesses(among: [pid]).isEmpty)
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
