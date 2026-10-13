import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemProcessRunner")
struct ProcessRunnerTests {
    let runner = SystemProcessRunner()

    private func shell(_ script: String, timeout: Duration? = nil, grace: Duration = .seconds(2)) -> ProcessRequest {
        ProcessRequest(executable: "/bin/sh", arguments: ["-c", script], timeout: timeout, terminationGrace: grace)
    }

    @Test("Collects stdout, stderr and a non-zero status")
    func collectsOutput() async throws {
        let result = try await runner.run(shell("echo out; echo err >&2; exit 3"))
        #expect(result.status == 3)
        #expect(result.stdoutText == "out\n")
        #expect(result.stderrText == "err\n")
        #expect(!result.succeeded)
    }

    @Test("Reads both pipes at once, so large output on each does not deadlock")
    func readsPipesConcurrently() async throws {
        let result = try await runner.run(shell("head -c 300000 /dev/zero; head -c 300000 /dev/zero >&2"))
        #expect(result.succeeded)
        #expect(result.stdout.count == 300_000)
        #expect(result.stderr.count == 300_000)
    }

    @Test("Writes input to stdin and closes it")
    func writesInput() async throws {
        var request = ProcessRequest(executable: "cat")
        request.input = Data("hello\nworld".utf8)
        let result = try await runner.run(request)
        #expect(result.stdoutText == "hello\nworld")
    }

    @Test("Stdin is /dev/null when there is no input")
    func closedStdin() async throws {
        let result = try await runner.run(ProcessRequest(executable: "cat", timeout: .seconds(5)))
        #expect(result.succeeded)
        #expect(result.stdout.isEmpty)
    }

    @Test("Merges the environment over the inherited one and runs in the given folder")
    func environmentAndFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        var request = shell("echo \"$DRAKKAR_TEST:$HOME\"; pwd -P")
        request.environment = ["DRAKKAR_TEST": "on"]
        request.currentDirectory = folder
        let lines = try await runner.run(request).stdoutText.split(separator: "\n").map(String.init)
        #expect(lines.first == "on:\(ProcessInfo.processInfo.environment["HOME"] ?? "")")
        let printed = lines.last.map { URL(filePath: $0, directoryHint: .isDirectory).resolvingSymlinksInPath().path() }
        #expect(printed == folder.resolvingSymlinksInPath().path())
    }

    @Test("A missing program is a typed error")
    func missingExecutable() async {
        await #expect(throws: ProcessError.executableNotFound("drakkar-no-such-tool")) {
            try await runner.run(ProcessRequest(executable: "drakkar-no-such-tool"))
        }
    }

    @Test("A process that outlives its timeout is stopped")
    func timeout() async {
        let started = ContinuousClock.now
        await #expect(throws: ProcessError.timedOut(executable: "/bin/sh")) {
            try await runner.run(shell("sleep 20", timeout: .milliseconds(200)))
        }
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test("Cancelling the task terminates the process")
    func cancellation() async throws {
        let pid = try await cancelRun(of: "sleep 20", grace: .seconds(2))
        #expect(await exits(pid, within: .seconds(3)))
    }

    @Test("A process that ignores SIGTERM is killed after the grace period")
    func killsAfterGrace() async throws {
        let pid = try await cancelRun(of: "trap '' TERM; sleep 4; sleep 4", grace: .milliseconds(300))
        #expect(await exits(pid, within: .seconds(3)))
    }

    /// Starts `script`, cancels its run once it is going, and returns the shell's pid.
    private func cancelRun(of script: String, grace: Duration) async throws -> Int32 {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let request = shell("echo $$ > '\(pidFile.path(percentEncoded: false))'; \(script)", grace: grace)
        let task = Task { try await runner.run(request) }
        var pid: Int32?
        for _ in 0..<50 where pid == nil {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap {
                Int32($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        return try #require(pid)
    }

    private func exits(_ pid: Int32, within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test("Streams output chunks and ends with the exit status")
    func streams() async throws {
        var output = ""
        var events: [ProcessEvent] = []
        for try await event in runner.stream(shell("echo one; sleep 0.1; echo two")) {
            events.append(event)
            if case .stdout(let data) = event { output += data.lossyUTF8 }
        }
        #expect(output == "one\ntwo\n")
        #expect(events.last == .exited(0))
    }
}
