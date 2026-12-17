import Darwin
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// A copy of `/bin/sleep` signed again: not one of Apple's own programs, whose environment macOS hides.
enum ResignedSleep {
    /// The copy, made once per test run.
    static let url: URL = {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-sleep-\(getpid())", directoryHint: .isDirectory)
        let copy = folder.appending(path: "sleep-copy", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: copy)
            // A copied system binary is killed at launch until it is signed again.
            let sign = Process()
            sign.executableURL = URL(filePath: "/usr/bin/codesign")
            sign.arguments = ["--force", "-s", "-", copy.path(percentEncoded: false)]
            try? sign.run()
            sign.waitUntilExit()
        }
        return copy
    }()

    static var path: String { url.path(percentEncoded: false) }
}

/// Whether macOS hides the environment of its own programs on this Mac: only while System Integrity Protection is on,
/// and a CI runner has it off.
enum AppleHidesEnvironments {
    static let here: Bool = {
        let status = Process()
        let output = Pipe()
        status.executableURL = URL(filePath: "/usr/bin/csrutil")
        status.arguments = ["status"]
        status.standardOutput = output
        guard (try? status.run()) != nil else { return true }
        let text = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        status.waitUntilExit()
        return text?.contains("status: disabled") != true
    }()

    static let reason: Comment = "System Integrity Protection is off: macOS shows the environment of its own programs"
}

/// `MachineProcesses` on real processes left behind by a shell that exited, as an agent's
/// background command is once its shell ends.
@Suite("Processes left behind", .serialized, .hangGuard)
struct LeftBehindProcessesTests {
    private let token = "token-\(UUID().uuidString)"
    private let sleep = ResignedSleep.path

    /// Runs `script` in `/bin/sh`, which exits at once, and returns the pids it prints: its background
    /// commands, which launchd then holds.
    private func leftBehind(_ script: String) async throws -> [Int32] {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", script]
        shell.standardOutput = Pipe()
        let text = String(bytes: try await runToEnd(shell), encoding: .utf8) ?? ""
        return text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }

    private func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Waits until each pid runs its program, as `argv[0]` reads, under launchd: its environment then reads
    /// as an orphan's.
    private func waitUntilOrphaned(_ programs: [Int32: String]) async throws {
        let commandLines = DarwinProcessTable()
        for _ in 0..<250 {
            let ready = programs.allSatisfy { pid, program in
                var info = proc_bsdshortinfo()
                let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return false }
                return info.pbsi_ppid == 1 && commandLines.arguments(of: pid)?.first == program
            }
            if ready { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("the processes did not start: \(programs)")
    }

    /// Starts `program` as a child of the test, in the test's own process group, with `environment` and the test's
    /// stdio alone: a descriptor another test keeps open, such as a pipe whose reader it closes, stays its own.
    private func spawnInOwnGroup(_ program: String, _ arguments: [String], environment: [String: String]) throws
        -> Int32
    {
        var argv: [UnsafeMutablePointer<CChar>?] = ([program] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for stdio: Int32 in 0...2 { posix_spawn_file_actions_addinherit_np(&actions, stdio) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        var pid: pid_t = 0
        guard posix_spawn(&pid, program, &actions, &attributes, &argv, &envp) == 0 else {
            throw CocoaError(.executableLoad)
        }
        return pid
    }

    @Test("A process carrying the token is stopped and gone; one without it, or with another, runs on")
    func stopsOnlyMarked() async throws {
        // Each in a group of its own: a process of the same group was started by the same shell.
        let pids = try await leftBehind(
            """
            set -m
            (DRAKKAR_TOKEN=\(token) exec \(sleep) 300 </dev/null >/dev/null 2>&1) & echo $!
            (exec \(sleep) 301 </dev/null >/dev/null 2>&1) & echo $!
            (DRAKKAR_TOKEN=other exec \(sleep) 302 </dev/null >/dev/null 2>&1) & echo $!
            """
        )
        try #require(pids.count == 3)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        try await waitUntilOrphaned(Dictionary(uniqueKeysWithValues: pids.map { ($0, sleep) }))
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .seconds(2))
        #expect(await finder.marked(among: Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token]) == [pids[0]])
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(pids[0]))
        #expect(isAlive(pids[1]))
        #expect(isAlive(pids[2]))
    }

    @Test("A process that ignores SIGTERM and SIGHUP gets SIGKILL after the grace period")
    func killsStubborn() async throws {
        let pids = try await leftBehind(
            "(trap '' TERM HUP; DRAKKAR_TOKEN=\(token) exec \(sleep) 300 </dev/null >/dev/null 2>&1) & echo $!"
        )
        try #require(pids.count == 1)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        try await waitUntilOrphaned([pids[0]: sleep])
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .milliseconds(300))
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(pids[0]))
    }

    @Test(
        "Apple's own program, whose environment macOS hides, counts through a marked process of its group",
        .enabled(if: AppleHidesEnvironments.here, AppleHidesEnvironments.reason)
    )
    func markedThroughGroup() async throws {
        // Job control gives each background job a group of its own; `$!` is the pipeline's last process,
        // `jobs -p` its group leader, the first.
        let pids = try await leftBehind(
            """
            set -m
            export DRAKKAR_TOKEN=\(token)
            /bin/sleep 300 </dev/null | \(sleep) 301 >/dev/null 2>&1 & echo $! $(jobs -p)
            /bin/sleep 302 </dev/null >/dev/null 2>&1 & echo $!
            """
        )
        try #require(pids.count == 3)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        let pipeline: Set<Int32> = [pids[0], pids[1]]
        let alone = pids[2]
        try #require(Set(pipeline.map(getpgid)).count == 1)
        try await waitUntilOrphaned([pids[0]: sleep, pids[1]: "/bin/sleep", alone: "/bin/sleep"])
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .seconds(2))
        #expect(await finder.marked(among: Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token]) == pipeline)
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(pipeline.allSatisfy { !isAlive($0) })
        #expect(isAlive(alone))
    }

    @Test("Nothing marked, nothing signalled: a pid that is not the user's or is gone is left alone")
    func nothingMarked() async {
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .milliseconds(100))
        #expect(await finder.stop([1, Int32.max], carrying: "DRAKKAR_TOKEN", oneOf: [token]).isEmpty)
        #expect(await finder.stop([getpid()], carrying: "DRAKKAR_TOKEN", oneOf: [token]).isEmpty)
        #expect(await finder.marked(among: [getpid()], carrying: "DRAKKAR_TOKEN", oneOf: []).isEmpty)
        #expect(isAlive(1))
        #expect(isAlive(getpid()))
    }

    @Test("A process whose environment reads without the token is someone else's, whatever its group")
    func readableWithoutTokenIsForeign() async throws {
        let pids = try await leftBehind(
            """
            set -m
            export DRAKKAR_TOKEN=\(token)
            \(sleep) 300 </dev/null | /usr/bin/env -u DRAKKAR_TOKEN \(sleep) 301 >/dev/null 2>&1 & echo $(jobs -p) $!
            """
        )
        try #require(pids.count == 2)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        try await waitUntilOrphaned([pids[0]: sleep, pids[1]: sleep])
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .seconds(2))
        #expect(await finder.marked(among: Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token]) == [pids[0]])
    }

    @Test("A marked process sharing its group with a live one not stopped, such as claude, gets its signal alone")
    func groupMateSurvives() async throws {
        // `$!` is the token-carrying copy, standing for the claude that started the command; `jobs -p` the
        // first, /bin/sleep, whose environment is hidden.
        let pids = try await leftBehind(
            """
            set -m
            export DRAKKAR_TOKEN=\(token)
            /bin/sleep 300 </dev/null | \(sleep) 301 >/dev/null 2>&1 & echo $! $(jobs -p)
            """
        )
        try #require(pids.count == 2)
        let (claude, left) = (pids[0], pids[1])
        defer { for pid in pids { kill(pid, SIGKILL) } }
        try await waitUntilOrphaned([claude: sleep, left: "/bin/sleep"])
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .seconds(2))
        let running = await finder.stop([left], carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(left))
        #expect(isAlive(claude))
    }

    @Test("Group members that cannot be read send no signal to the group: only the process gets it")
    func unreadGroupSignalsOnlyTheProcess() async throws {
        let pids = try await leftBehind(
            """
            set -m
            export DRAKKAR_TOKEN=\(token)
            \(sleep) 300 </dev/null | /usr/bin/env -u DRAKKAR_TOKEN \(sleep) 301 >/dev/null 2>&1 & echo $(jobs -p) $!
            """
        )
        try #require(pids.count == 2)
        let (marked, mate) = (pids[0], pids[1])
        defer { for pid in pids { kill(pid, SIGKILL) } }
        try await waitUntilOrphaned([marked: sleep, mate: sleep])
        let finder = MachineProcesses(table: HiddenGroups(), grace: .seconds(2))
        let running = await finder.stop([marked, mate], carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(marked))
        #expect(isAlive(mate))
    }

    @Test(
        "A process of the finder's own group counts through no group, a token-carrying member beside it or not",
        .enabled(if: AppleHidesEnvironments.here, AppleHidesEnvironments.reason)
    )
    func ownGroupNotMarked() async throws {
        let hidden = try spawnInOwnGroup("/bin/sleep", ["300"], environment: ["DRAKKAR_TOKEN": token])
        let carrier = try spawnInOwnGroup(sleep, ["301"], environment: ["DRAKKAR_TOKEN": token])
        defer {
            for pid in [hidden, carrier] {
                kill(pid, SIGKILL)
                var status: Int32 = 0
                waitpid(pid, &status, 0)
            }
        }
        try #require(getpgid(hidden) == getpgrp())
        try #require(getpgid(carrier) == getpgrp())
        let finder = MachineProcesses(table: DarwinProcessTable(), grace: .milliseconds(100))
        #expect(await finder.marked(among: [hidden], carrying: "DRAKKAR_TOKEN", oneOf: [token]).isEmpty)
    }
}

/// This Mac's processes, with no process group that reads.
private struct HiddenGroups: ProcessTable {
    let table = DarwinProcessTable()

    func snapshot() -> ProcessSnapshot { table.snapshot() }

    func allPIDs() -> [Int32] { table.allPIDs() }

    func arguments(of pid: Int32) -> [String]? { table.arguments(of: pid) }

    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup { table.environmentValue(name, of: pid) }

    func owner(of pid: Int32) -> UInt32? { table.owner(of: pid) }

    func members(ofGroup group: Int32) -> Set<Int32> { [] }

    func isSessionShell(_ pid: Int32) -> Bool { table.isSessionShell(pid) }
}
