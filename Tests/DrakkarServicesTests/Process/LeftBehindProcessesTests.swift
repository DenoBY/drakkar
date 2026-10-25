import Darwin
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

/// `SystemLeftBehindProcesses` on real processes left behind by a shell that exited, as an agent's
/// background command is once its shell ends.
@Suite("SystemLeftBehindProcesses", .serialized, .timeLimit(.minutes(1)))
struct LeftBehindProcessesTests {
    private let token = "token-\(UUID().uuidString)"
    private let sleep = ResignedSleep.path

    /// Runs `script` in `/bin/sh`, which exits at once, and returns the pids it prints: its background
    /// commands, which launchd then holds.
    private func leftBehind(_ script: String) throws -> [Int32] {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", script]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }

    private func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Waits until launchd took each of `pids` and it runs its program, so its environment reads as an
    /// orphan's.
    private func waitUntilOrphaned(_ pids: [Int32]) async {
        for _ in 0..<100 {
            let parents = pids.map { pid -> Int32 in
                var info = proc_bsdshortinfo()
                let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return 0 }
                return Int32(bitPattern: info.pbsi_ppid)
            }
            if parents.allSatisfy({ $0 == 1 }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test("A process carrying the token is stopped and gone; one without it, or with another, runs on")
    func stopsOnlyMarked() async throws {
        // Each in a group of its own: a process of the same group was started by the same shell.
        let pids = try leftBehind(
            """
            set -m
            (DRAKKAR_TOKEN=\(token) exec \(sleep) 300 </dev/null >/dev/null 2>&1) & echo $!
            (exec \(sleep) 301 </dev/null >/dev/null 2>&1) & echo $!
            (DRAKKAR_TOKEN=other exec \(sleep) 302 </dev/null >/dev/null 2>&1) & echo $!
            """
        )
        try #require(pids.count == 3)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        await waitUntilOrphaned(pids)
        let finder = SystemLeftBehindProcesses(grace: .seconds(2))
        #expect(finder.marked(among: Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token]) == [pids[0]])
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(pids[0]))
        #expect(isAlive(pids[1]))
        #expect(isAlive(pids[2]))
    }

    @Test("A process that ignores SIGTERM and SIGHUP gets SIGKILL after the grace period")
    func killsStubborn() async throws {
        let pids = try leftBehind(
            "(trap '' TERM HUP; DRAKKAR_TOKEN=\(token) exec \(sleep) 300 </dev/null >/dev/null 2>&1) & echo $!"
        )
        try #require(pids.count == 1)
        defer { for pid in pids { kill(pid, SIGKILL) } }
        await waitUntilOrphaned(pids)
        let finder = SystemLeftBehindProcesses(grace: .milliseconds(300))
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(!isAlive(pids[0]))
    }

    @Test("Apple's own program, whose environment macOS hides, counts through a marked process of its group")
    func markedThroughGroup() async throws {
        // Job control gives each background job a group of its own; `$!` is the pipeline's last process,
        // `jobs -p` its group leader, the first.
        let pids = try leftBehind(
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
        await waitUntilOrphaned(pids)
        let finder = SystemLeftBehindProcesses(grace: .seconds(2))
        #expect(finder.marked(among: Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token]) == pipeline)
        let running = await finder.stop(Set(pids), carrying: "DRAKKAR_TOKEN", oneOf: [token])
        #expect(running.isEmpty)
        #expect(pipeline.allSatisfy { !isAlive($0) })
        #expect(isAlive(alone))
    }

    @Test("Nothing marked, nothing signalled: a pid that is not the user's or is gone is left alone")
    func nothingMarked() async {
        let finder = SystemLeftBehindProcesses(grace: .milliseconds(100))
        #expect(await finder.stop([1, Int32.max], carrying: "DRAKKAR_TOKEN", oneOf: [token]).isEmpty)
        #expect(await finder.stop([getpid()], carrying: "DRAKKAR_TOKEN", oneOf: [token]).isEmpty)
        #expect(finder.marked(among: [getpid()], carrying: "DRAKKAR_TOKEN", oneOf: []).isEmpty)
        #expect(isAlive(1))
        #expect(isAlive(getpid()))
    }
}
