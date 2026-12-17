import CDrakkarPTY
import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The programs a Linux host's engine runs, git and the like, started with ``Spawn``.
///
/// stdout and stderr are read on threads of their own while the program runs; a cancel, a stop or a timeout sends
/// SIGTERM, then SIGKILL after the request's grace, to the program or its whole group.
package struct SpawnRunner: ProcessRunner {
    /// How long after the program's exit its output may still come: a quiet grandchild that holds the pipes
    /// does not hold the run.
    static let drainWait: Duration = .seconds(5)
    /// How long a read waits before it looks whether to stop.
    static let readWait: Duration = .milliseconds(200)

    package init() {}

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let output = ProcessOutput()
        let run = Task { output.finish(throwing: await Self.run(request, into: output)) }
        output.whenConsumerLeaves { run.cancel() }
        return output.events
    }

    /// Runs the request, its script file removed by the time it returns.
    ///
    /// - Returns: Why the run failed; `nil` when the program exited, its status told.
    private static func run(
        _ request: ProcessRequest,
        into continuation: ProcessOutput
    ) async -> ProcessError? {
        let runsScript = request.scriptIsProgram && request.script != nil
        guard let program = runsScript ? request.executable : executable(request.executable) else {
            request.streamedInput?.end()
            return .executableNotFound(request.executable)
        }
        let scriptFile: String?
        if let script = request.script {
            guard let file = writeScript(script, mode: runsScript ? 0o700 : 0o600) else {
                request.streamedInput?.end()
                return .launchFailed(executable: program, reason: "no script file")
            }
            scriptFile = file
        } else {
            scriptFile = nil
        }
        // Before every `finish`: the consumer that saw the end may look for the file.
        func removeScript() {
            if let scriptFile { unlink(scriptFile) }
        }
        let arguments = arguments(of: request, program: program, script: scriptFile)
        let stdio: Stdio
        do throws(SystemError) {
            stdio = try Stdio(of: request)
        } catch {
            removeScript()
            request.streamedInput?.end()
            return .launchFailed(executable: program, reason: ErrorText.of(error))
        }
        var options = Spawn.Options()
        options.directory = request.currentDirectory?.path(percentEncoded: false)
        stdio.set(&options)
        options.ownGroup = request.stopsProcessGroup
        let pid: pid_t
        do {
            pid = try Spawn.start(arguments, environment: environment(of: request), options: options)
        } catch {
            stdio.closeAll()
            removeScript()
            request.streamedInput?.end()
            return .launchFailed(executable: program, reason: ErrorText.of(error))
        }
        stdio.closeChildEnds()
        if let input = stdio.pipes.input { feed(request, to: input.write) }
        let exited = ExitFlag()
        let readers = stdio.read.map { descriptor, event in
            Task { await read(descriptor, until: exited, into: continuation, as: event) }
        }
        let target = request.stopsProcessGroup ? -pid : pid
        let stopper = Stopper(target: target, grace: request.terminationGrace)
        request.stop?.whenStopped { Task { await stopper.stop(timedOut: false) } }
        let timer = request.timeout.map { timeout in
            Task {
                // Awake time, as a Mac's deadline of dispatch counts it: the time the machine was suspended is not the
                // program's.
                try await Task.sleep(for: timeout, clock: .suspending)
                await stopper.stop(timedOut: true)
            }
        }
        let status = await withTaskCancellationHandler {
            await waitForExit(pid)
        } onCancel: {
            Task { await stopper.stop(timedOut: false) }
        }
        timer?.cancel()
        request.streamedInput?.end()
        await stopper.exited()
        exited.raise()
        for reader in readers {
            await reader.value
        }
        for (descriptor, _) in stdio.read { POSIX.closeDescriptor(descriptor) }
        removeScript()
        if await stopper.timedOut {
            return .timedOut(executable: program)
        }
        continuation.yield(.exited(status))
        return nil
    }

    /// Writes the request's stdin to the pipe on a thread of its own and closes it: its bytes at once, or what the
    /// caller writes as the program runs, in order, until the input is closed or ended.
    private static func feed(_ request: ProcessRequest, to descriptor: Int32) {
        if let bytes = request.input {
            Task {
                _ = await BlockingThread.run {
                    POSIX.writeAll(descriptor, Array(bytes))
                    POSIX.closeDescriptor(descriptor)
                }
            }
            return
        }
        guard let input = request.streamedInput else { return }
        Task {
            let lane = BlockingLane()
            while let piece = await input.next() {
                // A program that closed stdin is gone or done reading; its end comes on its own.
                _ = await lane.run { POSIX.writeAll(descriptor, piece.bytes) }
                piece.done()
            }
            await lane.shutDown()
            POSIX.closeDescriptor(descriptor)
        }
    }

    /// Reads a pipe to its end, or until the program exited and nothing came for ``drainWait``; while the caller
    /// has ``ProcessOutput/limit`` bytes to read, the pipe is not read, and the program waits on it.
    private static func read(
        _ descriptor: Int32,
        until exited: ExitFlag,
        into output: ProcessOutput,
        as event: @Sendable ([UInt8]) -> ProcessEvent
    ) async {
        let lane = BlockingLane()
        var quietSince: ContinuousClock.Instant?
        reading: while true {
            switch await lane.run({ POSIX.readAvailable(descriptor, waitingAtMost: readWait) }) ?? .closed {
            case .bytes(let bytes):
                output.yield(event(bytes))
                quietSince = nil
                if !output.hasRoom { await output.waitForRoom() }
            case .idle where exited.isRaised:
                let since = quietSince ?? .now
                quietSince = since
                if ContinuousClock.now - since > drainWait { break reading }
            case .idle:
                continue
            case .closed:
                break reading
            }
        }
        await lane.shutDown()
    }

    /// Waits for the program on a thread of its own.
    ///
    /// - Returns: Its exit code, or the number of the signal that ended it.
    private static func waitForExit(_ pid: pid_t) async -> Int32 {
        // A task of its own: a cancelled run's wait would end before the program, which no SIGKILL would reach then.
        await Task {
            await BlockingThread.run {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 {
                    guard errno == EINTR else { return -1 }
                }
                // WIFEXITED and WEXITSTATUS are macros Swift does not import.
                let signal = status & 0x7f
                return signal == 0 ? (status >> 8) & 0xff : signal
            } ?? -1
        }.value
    }

    private static func executable(_ name: String) -> String? {
        if name.hasPrefix("/") { return access(name, X_OK) == 0 ? name : nil }
        return Executables.find(name)
    }

    /// The program's arguments, its path first: the executable with the script's file after the request's arguments,
    /// or the script's file itself when it is the program.
    private static func arguments(of request: ProcessRequest, program: String, script: String?) -> [String] {
        guard let script else { return [program] + request.arguments }
        return request.scriptIsProgram ? [script] + request.arguments : [program] + request.arguments + [script]
    }

    private static func environment(of request: ProcessRequest) -> [String] {
        var environment = request.inheritsEnvironment ? ProcessInfo.processInfo.environment : [:]
        for name in request.removedEnvironment {
            environment[name] = nil
        }
        environment.merge(request.environment) { $1 }
        return environment.map { "\($0.key)=\($0.value)" }
    }

    /// Writes a script to a private file of its own: 0600, or 0700 for one that runs as the program.
    ///
    /// - Returns: The file's path, `nil` when it cannot be written.
    private static func writeScript(_ script: String, mode: mode_t) -> String? {
        let folder = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/tmp"
        var template = Array((folder + "/drakkar-script-XXXXXX").utf8CString)
        let descriptor = template.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.map { mkstemp($0) } ?? -1
        }
        guard descriptor >= 0 else { return nil }
        let name = template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard let path = String(validating: name, as: UTF8.self) else {
            POSIX.closeDescriptor(descriptor)
            return nil
        }
        let written = fchmod(descriptor, mode) == 0 && POSIX.writeAll(descriptor, Array(script.utf8))
        POSIX.closeDescriptor(descriptor)
        guard written else {
            unlink(path)
            return nil
        }
        return path
    }

    /// The pipes of a program's stderr, of its stdout unless a file takes it, and of its stdin when it takes input;
    /// `nil` when one does not open, out of descriptors say, and those that did are closed again.
    fileprivate static func pipes(withInput: Bool, withOutput: Bool) -> Pipes? {
        let input = withInput ? Pipe() : nil
        let output = withOutput ? Pipe() : nil
        let errors = Pipe()
        if let errors, !withInput || input != nil, !withOutput || output != nil {
            return Pipes(input: input, output: output, errors: errors)
        }
        for pipe in [input, output, errors].compactMap({ $0 }) { pipe.closeBoth() }
        return nil
    }
}

/// The pipes of a program's stdio.
private struct Pipes {
    var input: Pipe?
    var output: Pipe?
    var errors: Pipe
}

/// A program's stdio: the request's files, and pipes for the rest, which the runner reads and writes.
private struct Stdio {
    /// The request's open files, which their caller closes.
    let inputFile: Int32?
    let outputFile: Int32?
    let pipes: Pipes

    /// Takes the request's files and opens the pipes the rest needs; a stream of stdin a file replaces ends.
    ///
    /// - Throws: `SystemError` of a pipe that does not open; none stays open then.
    init(of request: ProcessRequest) throws(SystemError) {
        inputFile = request.inputDescriptor
        outputFile = request.outputDescriptor
        if inputFile != nil { request.streamedInput?.end() }
        let takesInput = request.input != nil || request.streamedInput != nil
        guard let pipes = SpawnRunner.pipes(withInput: inputFile == nil && takesInput, withOutput: outputFile == nil)
        else { throw SystemError("pipe") }
        self.pipes = pipes
    }

    /// The ends the runner reads, each with the event it gives.
    var read: [(descriptor: Int32, event: @Sendable ([UInt8]) -> ProcessEvent)] {
        let stdout: @Sendable ([UInt8]) -> ProcessEvent = { .stdout(Data($0)) }
        let stderr: @Sendable ([UInt8]) -> ProcessEvent = { .stderr(Data($0)) }
        var ends = [(descriptor: pipes.errors.read, event: stderr)]
        if let output = pipes.output { ends.insert((output.read, stdout), at: 0) }
        return ends
    }

    /// Gives the program its stdio.
    func set(_ options: inout Spawn.Options) {
        options.stdout = outputFile ?? pipes.output?.write
        options.stderr = pipes.errors.write
        options.stdin = inputFile ?? pipes.input?.read
    }

    /// Closes the program's ends of the pipes, as it has its own copies now.
    func closeChildEnds() {
        pipes.output?.closeWrite()
        pipes.errors.closeWrite()
        pipes.input?.closeRead()
    }

    /// Closes the pipes, as the program did not start.
    func closeAll() {
        for pipe in [pipes.output, pipes.errors, pipes.input].compactMap({ $0 }) { pipe.closeBoth() }
    }
}

/// A pipe's two ends, close-on-exec: the program gets its end as stdio only.
private struct Pipe {
    let read: Int32
    let write: Int32

    init?() {
        var ends: [Int32] = [-1, -1]
        guard drakkar_pipe(&ends) == 0 else { return nil }
        read = ends[0]
        write = ends[1]
    }

    func closeRead() { POSIX.closeDescriptor(read) }
    func closeWrite() { POSIX.closeDescriptor(write) }

    func closeBoth() {
        closeRead()
        closeWrite()
    }
}

/// Ends a program that runs past its time or whose caller gave up: SIGTERM, then SIGKILL after the grace, to its
/// group whether or not the program itself is still there.
private actor Stopper {
    let target: pid_t
    let grace: Duration
    private(set) var timedOut = false
    /// The grace after SIGTERM, once a stop came.
    private var graceRunning: Task<Void, Never>?
    private var gone = false

    init(target: pid_t, grace: Duration) {
        self.target = target
        self.grace = grace
    }

    func stop(timedOut: Bool) async {
        if timedOut { self.timedOut = true }
        guard graceRunning == nil, !gone else { return }
        kill(target, SIGTERM)
        let duration = grace
        let waiting = Task { _ = try? await Task.sleep(for: duration) }
        graceRunning = waiting
        await waiting.value
        // A pid that was waited for may be another program by now; a group's children outlive the program that led
        // them, and its number stays theirs while one of them runs: a group that is gone gives ESRCH.
        guard !gone || target < 0 else { return }
        kill(target, SIGKILL)
    }

    /// Notes that the program was waited for: no signal goes to its pid any more.
    ///
    /// A group a stop reached and that still has a member gets the rest of its stop first: the run ends only once the
    /// group is gone or got SIGKILL, so an owner that ends its process after it leaves none of them behind.
    func exited() async {
        gone = true
        guard target < 0, let graceRunning, kill(target, 0) == 0 else { return }
        await graceRunning.value
        kill(target, SIGKILL)
    }
}

/// Raised once the program exited.
private final class ExitFlag: Sendable {
    private let value = Atomic(false)

    var isRaised: Bool { value.load(ordering: .acquiring) }

    func raise() {
        value.store(true, ordering: .releasing)
    }
}
