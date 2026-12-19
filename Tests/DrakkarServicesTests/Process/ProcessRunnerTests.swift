import DrakkarModel
import DrakkarTestSupport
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
        // The grandchild outlasts the hang guard: only a run that stops waiting for it ends the test.
        let result = try await runner.run(shell("sleep 3600 & echo $!"))
        let pid = try #require(Int32(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)))
        kill(pid, SIGKILL)
        #expect(result.succeeded)
    }

    @Test("Writes input to stdin and closes it")
    func writesInput() async throws {
        var request = ProcessRequest(executable: "cat")
        request.input = Data("hello\nworld".utf8)
        let result = try await runner.run(request)
        #expect(result.stdoutText == "hello\nworld")
    }

    @Test("stdin reads an open file and stdout writes one, none of it in the result; the caller keeps them")
    func stdioFiles() async throws {
        let folder = try TempFolder()
        let source = try folder.write("line one\nline two\n", to: "in.txt").path(percentEncoded: false)
        let target = folder.url.appending(path: "out.txt").path(percentEncoded: false)
        let input = open(source, O_RDONLY | O_CLOEXEC)
        let output = open(target, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        defer {
            close(input)
            close(output)
        }
        var request = shell("cat; echo said >&2")
        request.inputDescriptor = input
        request.outputDescriptor = output
        request.input = Data("not this".utf8)

        let result = try await runner.run(request)

        #expect(result.succeeded)
        #expect(result.stdout.isEmpty)
        #expect(result.stderrText == "said\n")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "line one\nline two\n")
        // Still open: a write after the run lands after what the program wrote.
        #expect(write(output, "end\n", 4) == 4)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "line one\nline two\nend\n")
    }

    @Test("Input reaches stdin while the global pool is busy above the default QoS")
    func writesInputUnderLoad() async throws {
        // Four times the cores of busy blocks hold every thread of the global dispatch pool until the run
        // ends. A write that waits for that pool waits past the hang guard, which runs on the concurrency
        // pool the blocks leave free. The cap, far past the guard, only releases the pool so a failed run
        // can end at all: its end comes through the pool too. Ending the blocks early cannot fail the test.
        let stop = Atomic(false)
        let cap = ContinuousClock.now + .seconds(600)
        for _ in 0..<(4 * ProcessInfo.processInfo.activeProcessorCount) {
            DispatchQueue.global(qos: .userInitiated).async {
                while !stop.load(ordering: .relaxed), ContinuousClock.now < cap {}
            }
        }
        defer { stop.store(true, ordering: .relaxed) }
        let result = try await runner.run(ProcessRequest(executable: "/bin/cat", input: Data("hello".utf8)))
        #expect(result.stdoutText == "hello")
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

    @Test("A script that is the program runs by its #! line from a 0700 file, with the arguments after it")
    func scriptAsProgram() async throws {
        let script = "#!/bin/cat\nplain text, no shell"
        var request = ProcessRequest(executable: "/bin/cat")
        request.script = script
        request.scriptIsProgram = true
        #expect(try await runner.run(request).stdoutText == script)

        request.script = #"#!/bin/sh -e"# + "\n" + #"printf '%s\n' "$0" "$1"; stat -f %Lp "$0"; false; echo after"#
        request.arguments = ["one"]
        let result = try await runner.run(request)
        let lines = result.stdoutText.split(separator: "\n").map(String.init)
        #expect(result.status == 1)
        try #require(lines.count == 3)
        #expect(lines[1] == "one")
        #expect(lines[2] == "700")
        #expect(!FileManager.default.fileExists(atPath: lines[0]))
    }

    @Test("The file of a script that is the program is gone after a timeout")
    func scriptAsProgramAfterTimeout() async throws {
        var request = ProcessRequest(executable: "/bin/sh", timeout: .seconds(5))
        request.script = "#!/bin/sh\necho \"$0\"; sleep 60"
        request.scriptIsProgram = true
        var path = ""
        await #expect(throws: ProcessError.timedOut(executable: "/bin/sh")) {
            for try await case .stdout(let data) in runner.stream(request) {
                path += data.lossyUTF8
            }
        }
        #expect(await gone(path.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// True once nothing is at `path`, a non-empty path.
    private func gone(_ path: String) async -> Bool {
        guard !path.isEmpty else { return false }
        return await eventually { !FileManager.default.fileExists(atPath: path) }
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
        let gone = await exits(child)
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
        // The sleep outlasts the hang guard: only a run that stops it at its timeout ends the test.
        await #expect(throws: ProcessError.timedOut(executable: "/bin/sh")) {
            try await runner.run(shell("sleep 3600", timeout: .milliseconds(200)))
        }
    }

    @Test("A finished run with a long timeout lets its stop go at once")
    func finishedRunLetsGo() async throws {
        weak var released: ProcessStop?
        do {
            let stop = ProcessStop()
            released = stop
            var request = shell("exit 0", timeout: .seconds(3600))
            request.stop = stop
            #expect(try await runner.run(request).succeeded)
        }
        #expect(await eventually { released == nil })
    }

    // The shells never end by themselves, so an exit is the runner's doing.
    @Test("Cancelling the task terminates the process")
    func cancellation() async throws {
        let pid = try await cancelRun(grace: .seconds(2))
        #expect(await exits(pid))
    }

    @Test("A process that ignores SIGTERM is killed after the grace period")
    func killsAfterGrace() async throws {
        let pid = try await cancelRun(ignoringTerm: true, grace: .milliseconds(300))
        #expect(await exits(pid))
    }

    @Test("A stop kills a process that ignores SIGTERM after the grace period, and the run ends with its exit")
    func stop() async throws {
        let started = FileManager.default.temporaryDirectory.appending(path: "drakkar-started-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: started) }
        let script = "trap '' TERM; : > '\(started.path(percentEncoded: false))'; while :; do sleep 1; done"
        var request = shell(script, grace: .milliseconds(300))
        let stop = ProcessStop()
        request.stop = stop
        let task = Task { try await runner.run(request) }
        try #require(await eventually { FileManager.default.fileExists(atPath: started.path(percentEncoded: false)) })
        stop.stop()
        #expect(try await task.value.status == SIGKILL)
    }

    @Test("A stopped run ends once its group's child that outlives SIGTERM and its shell is gone")
    func stoppedRunEndsAfterItsGroup() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "drakkar-child-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let path = pidFile.path(percentEncoded: false)
        var request = shell(
            #"sh -c 'trap "" TERM; echo $$ > "$0"; exec sleep 600 >/dev/null 2>&1' '\#(path)' & wait"#,
            grace: .milliseconds(300)
        )
        request.stopsProcessGroup = true
        let stop = ProcessStop()
        request.stop = stop
        let task = Task { try await runner.run(request) }
        try #require(await eventually { (try? String(contentsOfFile: path, encoding: .utf8))?.hasSuffix("\n") == true })
        let child = try #require(
            Int32(String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        stop.stop()
        _ = try await task.value
        let alive = ProcessLiveness.runs(child)
        if alive { kill(child, SIGKILL) }
        #expect(!alive)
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
        _ = await eventually {
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap {
                Int32($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return pid != nil
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        return try #require(pid)
    }

    /// True once `pid`, a child of this process, has ended: gone, or a zombie Foundation has not reaped yet.
    private func exits(_ pid: Int32) async -> Bool {
        await eventually {
            var info = siginfo_t()
            if kill(pid, 0) != 0 { return true }
            return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
        }
    }

    @Test("A caller that reads slowly holds the program back: no more than the limit and a read wait, nothing is lost")
    func slowCallerHoldsTheProgramBack() async throws {
        let limit = 64 * 1024
        let size = 16 * 1024 * 1024
        let output = ProcessOutput(limit: limit)
        runner.start(shell("head -c \(size) /dev/zero; echo done >&2"), into: output)
        var stdout = 0
        var stderr = ""
        var most = 0
        var events = output.events.makeAsyncIterator()
        while true {
            // Read only once the runner filled what may wait, or the program ended: it must stop there.
            _ = await eventually { !output.hasRoom || output.isFinished }
            most = max(most, output.waitingBytes)
            guard let event = try await events.next() else { break }
            switch event {
            case .stdout(let data): stdout += data.count
            case .stderr(let data): stderr += data.lossyUTF8
            case .exited(let status): #expect(status == 0)
            }
        }
        #expect(stdout == size)
        #expect(stderr == "done\n")
        // One read of a pipe past the limit at most.
        #expect(most <= limit + 1024 * 1024, "\(most) bytes waited")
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
