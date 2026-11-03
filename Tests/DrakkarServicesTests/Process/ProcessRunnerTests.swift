import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

@Suite("SystemProcessRunner")
struct ProcessRunnerTests {
    let runner = SystemProcessRunner(environment: TestEnvironment.inherited)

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

    @Test("Output still in the pipes when the process exits is read whole, however short the drain")
    func readsOutputLeftAtExit() async throws {
        let runner = SystemProcessRunner(environment: TestEnvironment.inherited, drainAfterExit: .zero)
        for _ in 0..<20 {
            let result = try await runner.run(shell("head -c 60000 /dev/zero; head -c 60000 /dev/zero >&2"))
            #expect(result.stdout.count == 60000)
            #expect(result.stderr.count == 60000)
        }
    }

    @Test("A grandchild holding stdout open and quiet does not keep the run open")
    func cutsQuietGrandchild() async throws {
        let start = ContinuousClock.now
        // Far from the grandchild's 60 s: a loaded machine takes many seconds over the cut itself.
        let result = try await runner.run(shell("sleep 60 & echo $!", timeout: .seconds(90)))
        let pid = try #require(Int32(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)))
        kill(pid, SIGKILL)
        #expect(result.succeeded)
        #expect(ContinuousClock.now - start < .seconds(30))
    }

    @Test("Writes input to stdin and closes it")
    func writesInput() async throws {
        var request = ProcessRequest(executable: "cat")
        request.input = Data("hello\nworld".utf8)
        let result = try await runner.run(request)
        #expect(result.stdoutText == "hello\nworld")
    }

    @Test("Input reaches stdin while the global pool is busy above the default QoS")
    func writesInputUnderLoad() async throws {
        // Four times the cores of busy blocks hold every thread of the global pool until the run ends;
        // the 30 s cap only bounds a regression, where the write waits for the pool past the run's timeout.
        let stop = Atomic(false)
        let cap = ContinuousClock.now + .seconds(30)
        for _ in 0..<(4 * ProcessInfo.processInfo.activeProcessorCount) {
            DispatchQueue.global(qos: .userInitiated).async {
                while !stop.load(ordering: .relaxed), ContinuousClock.now < cap {}
            }
        }
        defer { stop.store(true, ordering: .relaxed) }
        let start = ContinuousClock.now
        let result = try await runner.run(
            ProcessRequest(executable: "/bin/cat", input: Data("hello".utf8), timeout: .seconds(20))
        )
        #expect(result.stdoutText == "hello")
        #expect(ContinuousClock.now - start < .seconds(15))
    }

    @Test("A script reaches the shell byte for byte: composed letters in it match composed input")
    func scriptKeepsComposedLetters() async throws {
        var request = ProcessRequest(executable: "/bin/sh", input: Data("план: й, ё, é".utf8))
        request.script = "grep -q 'й, ё, é'"
        #expect(try await runner.run(request).status == 0)
    }

    @Test("The script's file comes after the shell's options, is private, and is gone when the run ends")
    func scriptFile() async throws {
        // `-e` reaches the shell as an option: the script stops at `false`.
        var request = ProcessRequest(executable: "/bin/sh", arguments: ["-e"])
        request.script = #"printf '%s\n' "$0"; stat -f %Lp "$0"; false; echo after"#
        let result = try await runner.run(request)
        let lines = result.stdoutText.split(separator: "\n").map(String.init)
        #expect(result.status == 1)
        try #require(lines.count == 2)
        #expect(lines[1] == "600")
        #expect(!FileManager.default.fileExists(atPath: lines[0]))
    }

    @Test("The script's file is gone after a timeout and after the caller stops reading")
    func scriptFileAfterStop() async throws {
        // The deadline only has to come after the shell has printed the path.
        var request = ProcessRequest(executable: "/bin/sh", timeout: .seconds(5))
        request.script = #"echo "$0"; sleep 60"#
        var path = ""
        await #expect(throws: ProcessError.timedOut(executable: "/bin/sh")) {
            for try await case .stdout(let data) in runner.stream(request) {
                path += data.lossyUTF8
            }
        }
        #expect(await gone(path.trimmingCharacters(in: .whitespacesAndNewlines)))

        request.timeout = nil
        path = ""
        for try await case .stdout(let data) in runner.stream(request) {
            path = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        #expect(await gone(path))
    }

    /// True once nothing is at `path`, a non-empty path, within a few seconds.
    private func gone(_ path: String) async -> Bool {
        guard !path.isEmpty else { return false }
        for _ in 0..<100 {
            if !FileManager.default.fileExists(atPath: path) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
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

    @Test("Removed variables are not inherited, even when the base environment has them")
    func removedEnvironment() async throws {
        let runner = SystemProcessRunner(environment: ["PATH": "/usr/bin:/bin", "DRAKKAR_TOKEN": "secret", "KEEP": "1"])
        var request = shell("echo \"${DRAKKAR_TOKEN-unset}:$KEEP\"")
        request.removedEnvironment = ["DRAKKAR_TOKEN"]
        #expect(try await runner.run(request).stdoutText == "unset:1\n")
    }

    @Test("A timed-out shell that stops its process group takes its children with it")
    func stopsProcessGroup() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "drakkar-child-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        // A child that ignores SIGTERM outlives the shell; only SIGKILL to the group reaches it. The
        // deadline only has to come after the shell has started the child and written its pid, which
        // took a loaded machine longer than half a second.
        var request = shell(
            "(trap '' TERM; sleep 30) & echo $! > '\(file.path(percentEncoded: false))'; wait",
            timeout: .seconds(5),
            grace: .milliseconds(300)
        )
        request.stopsProcessGroup = true
        await #expect(throws: ProcessError.self) { try await runner.run(request) }
        let text = String(
            bytes: FileManager.default.contents(atPath: file.path(percentEncoded: false)) ?? Data(),
            encoding: .utf8
        )
        let child = try #require(text.flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        let gone = await exits(child, within: .seconds(20))
        if !gone { kill(child, SIGKILL) }
        #expect(gone)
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
            try await runner.run(shell("sleep 60", timeout: .milliseconds(200)))
        }
        // Well before the sleep ends; the margin allows for a loaded machine.
        #expect(ContinuousClock.now - started < .seconds(30))
    }

    // The shells never end by themselves, so an exit before the deadline is the runner's doing; the
    // long deadline only covers a machine loaded by the parallel suite.
    @Test("Cancelling the task terminates the process")
    func cancellation() async throws {
        let pid = try await cancelRun(grace: .seconds(2))
        #expect(await exits(pid, within: .seconds(20)))
    }

    @Test("A process that ignores SIGTERM is killed after the grace period")
    func killsAfterGrace() async throws {
        let pid = try await cancelRun(ignoringTerm: true, grace: .milliseconds(300))
        #expect(await exits(pid, within: .seconds(20)))
    }

    /// Starts a shell that loops forever, cancels its run once it is going, and returns its pid.
    ///
    /// The pid is written after the trap, so the cancel cannot land before SIGTERM is ignored.
    private func cancelRun(ignoringTerm: Bool = false, grace: Duration) async throws -> Int32 {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let trap = ignoringTerm ? "trap '' TERM; " : ""
        let script = "\(trap)echo $$ > '\(pidFile.path(percentEncoded: false))'; while :; do sleep 1; done"
        let request = shell(script, grace: grace)
        let task = Task { try await runner.run(request) }
        var pid: Int32?
        for _ in 0..<200 where pid == nil {
            try await Task.sleep(for: .milliseconds(50))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap {
                Int32($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        return try #require(pid)
    }

    /// True once `pid`, a child of this process, has ended: gone, or a zombie Foundation has not reaped yet.
    private func exits(_ pid: Int32, within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            var info = siginfo_t()
            if kill(pid, 0) != 0 { return true }
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { return true }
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
