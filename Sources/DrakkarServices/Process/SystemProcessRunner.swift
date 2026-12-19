import DrakkarModel
import Foundation
import Synchronization

/// `ProcessRunner` on Foundation's `Process`, reading stdout and stderr as they arrive.
package struct SystemProcessRunner: ProcessRunner {
    // Apps started from Finder get launchd's short PATH without Homebrew,
    // where git usually lives.
    private static let fallbackSearchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    /// How long after the exit a pipe may stay open with nothing to read before the run is cut.
    ///
    /// A grandchild that inherited stdout (ssh under git, a daemon from a setup
    /// script) would otherwise keep the run open forever; pipes still holding data are read
    /// until `RunningProcess.drainLimit`.
    private static let drainAfterExit: Duration = .milliseconds(500)

    private let baseEnvironment: [String: String]?
    private let drainAfterExit: Duration

    /// Creates a runner whose processes inherit `environment`.
    ///
    /// - Parameter environment: The base environment, `nil` for the app's own, read at each start:
    ///   runners made before `ShellEnvironment.load()` still see the user's shell variables.
    package init(environment: [String: String]? = nil) {
        self.init(environment: environment, drainAfterExit: Self.drainAfterExit)
    }

    init(environment: [String: String]?, drainAfterExit: Duration) {
        self.baseEnvironment = environment
        self.drainAfterExit = drainAfterExit
    }

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let output = ProcessOutput()
        start(request, into: output)
        return output.events
    }

    /// Starts the program; its output goes to `output`, which holds the pipes back when the caller reads slowly.
    func start(_ request: ProcessRequest, into continuation: ProcessOutput) {
        let base = request.inheritsEnvironment ? baseEnvironment ?? SessionEnvironment.current : [:]
        let environment = base.merging(request.environment) { _, new in new }.filter {
            !request.removedEnvironment.contains($0.key)
        }
        let runsScript = request.scriptIsProgram && request.script != nil
        let resolved = runsScript ? nil : Self.resolve(request.executable, searchPath: environment["PATH"])
        guard runsScript || resolved != nil else {
            request.streamedInput?.end()
            continuation.finish(throwing: ProcessError.executableNotFound(request.executable))
            return
        }
        let script: URL?
        do {
            script = try request.script.map { try ScriptFile.write($0, runs: runsScript) }
        } catch {
            request.streamedInput?.end()
            continuation.finish(
                throwing: ProcessError.launchFailed(executable: request.executable, reason: ErrorText.of(error))
            )
            return
        }
        let stdio = Stdio(of: request)
        let process = Process()
        (process.executableURL, process.arguments) = Self.program(of: request, resolved: resolved, script: script)
        process.environment = environment
        if let directory = request.currentDirectory {
            process.currentDirectoryURL = directory
        }
        stdio.attach(to: process)

        let run = RunningProcess(
            process: process,
            pipes: stdio.read.map(\.handle),
            output: continuation,
            name: request.executable,
            script: script,
            input: request.streamedInput
        )
        for (handle, event) in stdio.read {
            run.listen(handle, as: event)
        }
        let drain = drainAfterExit
        process.terminationHandler = { process in
            run.exited(process.terminationStatus, drainFor: drain)
        }
        continuation.whenConsumerLeaves {
            // A run that ended removed its script already; a shell still running after a cancel
            // keeps reading the script from its open descriptor.
            run.terminate(grace: request.terminationGrace)
            if let script {
                ScriptFile.remove(script)
            }
        }

        do {
            try process.run()
        } catch {
            run.failedToLaunch(error)
            return
        }
        if request.stopsProcessGroup {
            run.leadOwnGroup()
        }
        // Not the request: it holds the stop, which would hold it back for good.
        request.stop?.whenStopped { [weak run, grace = request.terminationGrace] in run?.terminate(grace: grace) }
        if let stdin = stdio.stdin, let input = request.input {
            Self.write(input, to: stdin.fileHandleForWriting)
        }
        if let stdin = stdio.stdin, let input = request.streamedInput {
            Self.pump(input, to: stdin.fileHandleForWriting)
        }
        if let timeout = request.timeout {
            // Weak, and not the request: a finished run, its input and its stop must not stay in memory until a long
            // timeout fires.
            let grace = request.terminationGrace
            DispatchQueue.processDeadlines.asyncAfter(deadline: .now() + timeout.timeInterval) { [weak run] in
                run?.timeOut(grace: grace)
            }
        }
    }

    /// Writes stdin off the caller's thread: a pipe holds only 64 KB, and the
    /// process may not read until it has written its own output.
    ///
    /// On a serial queue of its own, which gets a thread even when the global pool is busy: on the
    /// default global queue the write waited out 12 s of work at a higher QoS, and a process that
    /// reads stdin to the end (`input=$(cat)` in the status line proxy) waited with it into its timeout.
    private static func write(_ data: Data, to handle: FileHandle) {
        // A process that exits without reading stdin must not kill the app with SIGPIPE.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue(label: "dev.drakkar.process-input", qos: .userInitiated).async {
            // The process may close stdin early; that is its choice, not a failure of the run.
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
    }

    /// Writes what the caller writes to a running program's stdin, in order, on a serial queue of its own, as
    /// ``write(_:to:)`` does, and closes it once the input is closed or ended.
    private static func pump(_ input: ProcessInput, to handle: FileHandle) {
        // A program that exits without reading stdin must not kill the app with SIGPIPE.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        let queue = DispatchQueue(label: "dev.drakkar.process-input", qos: .userInitiated)
        Task {
            while let piece = await input.next() {
                await withCheckedContinuation { written in
                    queue.async {
                        // A program that closed stdin is gone or done reading; its end comes on its own.
                        try? handle.write(contentsOf: piece.bytes)
                        written.resume()
                    }
                }
                piece.done()
            }
            queue.async { try? handle.close() }
        }
    }

    /// The program to start and its arguments: the executable with the script's file after the request's arguments, or
    /// the script's file itself when it is the program.
    private static func program(of request: ProcessRequest, resolved: URL?, script: URL?) -> (URL?, [String]) {
        guard let script, request.scriptIsProgram else {
            return (resolved, request.arguments + (script.map { [$0.path(percentEncoded: false)] } ?? []))
        }
        return (script, request.arguments)
    }

    static func resolve(_ executable: String, searchPath: String?) -> URL? {
        let fileManager = FileManager.default
        if executable.contains("/") {
            return fileManager.isExecutableFile(atPath: executable) ? URL(filePath: executable) : nil
        }
        let directories = (searchPath ?? "").split(separator: ":").map(String.init) + fallbackSearchPaths
        for directory in directories where !directory.isEmpty {
            let candidate = (directory as NSString).appendingPathComponent(executable)
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(filePath: candidate)
            }
        }
        return nil
    }
}

/// A program's stdio: the request's open files, and pipes for the rest, which the runner reads and writes.
private struct Stdio {
    /// The request's files, which their caller closes.
    let inputFile: FileHandle?
    let outputFile: FileHandle?
    let stdout: Pipe?
    let stderr = Pipe()
    /// The pipe the runner writes stdin to; `nil` for a file or none.
    let stdin: Pipe?

    /// Takes the request's files and makes the pipes the rest needs; a stream of stdin a file replaces ends.
    init(of request: ProcessRequest) {
        inputFile = request.inputDescriptor.map { FileHandle(fileDescriptor: $0, closeOnDealloc: false) }
        outputFile = request.outputDescriptor.map { FileHandle(fileDescriptor: $0, closeOnDealloc: false) }
        stdout = outputFile == nil ? Pipe() : nil
        let takesInput = request.input != nil || request.streamedInput != nil
        stdin = inputFile == nil && takesInput ? Pipe() : nil
        if inputFile != nil { request.streamedInput?.end() }
    }

    /// The ends the runner reads, each with the event it gives.
    var read: [(handle: FileHandle, event: @Sendable (Data) -> ProcessEvent)] {
        let output = stdout.map { [($0.fileHandleForReading, ProcessEvent.stdout)] } ?? []
        return output + [(stderr.fileHandleForReading, ProcessEvent.stderr)]
    }

    /// Gives `process` its stdio.
    func attach(to process: Process) {
        process.standardOutput = outputFile ?? stdout
        process.standardError = stderr
        process.standardInput = inputFile ?? stdin ?? FileHandle.nullDevice
    }
}

/// The private file of a request's ``ProcessRequest/script``.
private enum ScriptFile {
    /// Writes `script` to a new file in the user's temporary folder that only the user can read, and run when `runs`.
    static func write(_ script: String, runs: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "drakkar-script-\(UUID().uuidString)")
        // O_EXCL: never write into a file someone else placed under that name.
        let mode: mode_t = runs ? 0o700 : 0o600
        let descriptor = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(script.utf8))
            try handle.close()
        } catch {
            remove(url)
            throw error
        }
        return url
    }

    static func remove(_ url: URL) {
        // Gone already is fine; anything else is left to the system's cleaning of temporary files.
        try? FileManager.default.removeItem(at: url)
    }
}

/// Book-keeping of one launched process: open pipes, exit status, termination.
private final class RunningProcess: Sendable {
    private struct State {
        /// Descriptors of the pipes that have not reached their end yet.
        var openPipes: Set<Int32>
        var status: Int32?
        var timedOut = false
        var finished = false
        /// The process leads a process group of its own, which `terminate` stops whole.
        var leadsGroup = false
        /// When the group a stop reached gets SIGKILL.
        var groupKill: DispatchTime?
        /// The process exited, but the group a stop reached still had a member: the run ends once it is gone.
        var awaitsGroup = false
        /// The pipes still open after the exit were given up.
        var drained = false
        /// Descriptors of the pipes not read while the caller has ``ProcessOutput/limit`` bytes to read.
        var paused: Set<Int32> = []
    }

    private let process: Process
    private let pipes: [FileHandle]
    private let continuation: ProcessOutput
    private let name: String
    /// The request's script file, removed before the run ends: the caller may look for it as soon as
    /// the stream is over.
    private let script: URL?
    /// The stdin the caller writes as the program runs, ended with the run.
    private let input: ProcessInput?
    private let state: Mutex<State>

    /// The longest a run waits after the exit for pipes that keep bringing data: a grandchild
    /// writing all the time would otherwise keep it open forever.
    private static let drainLimit: Duration = .seconds(5)
    /// The longest a run waits for its group to be gone after SIGKILL.
    private static let groupEndLimit: Duration = .seconds(2)
    private static let groupLook: Duration = .milliseconds(10)

    init(
        process: Process,
        pipes: [FileHandle],
        output continuation: ProcessOutput,
        name: String,
        script: URL?,
        input: ProcessInput?
    ) {
        self.process = process
        self.pipes = pipes
        self.continuation = continuation
        self.name = name
        self.script = script
        self.input = input
        self.state = Mutex(State(openPipes: Set(pipes.map(\.fileDescriptor))))
    }

    /// Makes the launched process the leader of its own process group, so its children can be
    /// stopped with it.
    ///
    /// `Process` on macOS already spawns into a new group (pgid = pid) and its `terminate()` sends
    /// SIGTERM to that group, checked on macOS 26; the SIGKILL after the grace went to the shell only.
    /// Without such a group, `setpgid` from here works only until the child has called `exec`, and on
    /// failure only the process itself is stopped.
    func leadOwnGroup() {
        let pid = process.processIdentifier
        let leads = getpgid(pid) == pid || setpgid(pid, pid) == 0
        state.withLock { $0.leadsGroup = leads }
    }

    /// Reads `handle` as it brings data.
    func listen(_ handle: FileHandle, as event: @escaping @Sendable (Data) -> ProcessEvent) {
        handle.readabilityHandler = { [self] handle in read(handle, as: event) }
    }

    private func read(_ handle: FileHandle, as event: @escaping @Sendable (Data) -> ProcessEvent) {
        let data = handle.availableData
        guard data.isEmpty else {
            continuation.yield(event(data))
            if !continuation.hasRoom { pause(handle, as: event) }
            return
        }
        handle.readabilityHandler = nil
        state.withLock { _ = $0.openPipes.remove(handle.fileDescriptor) }
        finish()
    }

    /// Stops reading `handle` until the caller has read enough: the program then waits on a full pipe.
    private func pause(_ handle: FileHandle, as event: @escaping @Sendable (Data) -> ProcessEvent) {
        handle.readabilityHandler = nil
        let descriptor = handle.fileDescriptor
        state.withLock { _ = $0.paused.insert(descriptor) }
        let output = continuation
        Task { [self] in
            await output.waitForRoom()
            state.withLock { _ = $0.paused.remove(descriptor) }
            listen(handle, as: event)
        }
    }

    /// Notes the exit and ends the run once the pipes are read.
    ///
    /// A group a stop reached and that still has a member gets the rest of its stop first: the run ends only once
    /// the group is gone, so an owner that ends its process after it leaves none of them behind.
    func exited(_ status: Int32, drainFor drain: Duration) {
        let pid = process.processIdentifier
        let (pipesOpen, groupKill) = state.withLock { state in
            state.status = status
            if state.leadsGroup, state.groupKill != nil { state.awaitsGroup = true }
            return (!state.openPipes.isEmpty, state.awaitsGroup ? state.groupKill : nil)
        }
        if let groupKill {
            if ProcessLiveness.groupRuns(pid) {
                DispatchQueue.processDeadlines.asyncAfter(deadline: groupKill) { [self] in
                    kill(-pid, SIGKILL)
                    awaitGroupEnd(until: .now + Self.groupEndLimit)
                }
            } else {
                groupEnded()
            }
        }
        if pipesOpen {
            endDrain(after: drain, deadline: .now + Self.drainLimit)
        } else {
            finish()
        }
    }

    /// Looks until the group that got SIGKILL is gone, or `deadline` passed, and ends the run then.
    private func awaitGroupEnd(until deadline: ContinuousClock.Instant) {
        guard ProcessLiveness.groupRuns(process.processIdentifier), ContinuousClock.now < deadline else {
            groupEnded()
            return
        }
        DispatchQueue.processDeadlines.asyncAfter(deadline: .now() + Self.groupLook.timeInterval) { [self] in
            awaitGroupEnd(until: deadline)
        }
    }

    private func groupEnded() {
        state.withLock { $0.awaitsGroup = false }
        finish()
    }

    /// Ends the run `drain` from now unless an open pipe still holds unread bytes.
    ///
    /// What the process wrote before it exited is still in its pipes, and a busy machine may read
    /// them late; a pipe a grandchild keeps open and quiet has nothing to read and is cut.
    private func endDrain(after drain: Duration, deadline: ContinuousClock.Instant) {
        DispatchQueue.processDeadlines.asyncAfter(deadline: .now() + drain.timeInterval) { [self] in
            let (open, paused) = state.withLock { ($0.openPipes, $0.paused) }
            // A pipe held back for the caller is read on, however long the caller takes.
            if !paused.isEmpty || (ContinuousClock.now < deadline && open.contains(where: Self.hasUnread)) {
                endDrain(after: drain, deadline: deadline)
                return
            }
            for pipe in pipes {
                pipe.readabilityHandler = nil
            }
            state.withLock { $0.drained = true }
            finish()
        }
    }

    /// Whether `descriptor` has bytes or its end waiting to be read.
    private static func hasUnread(_ descriptor: Int32) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, 0) > 0
    }

    func failedToLaunch(_ error: any Error) {
        for pipe in pipes {
            pipe.readabilityHandler = nil
        }
        state.withLock { $0.finished = true }
        // Breaks the process → handler → self cycle, which would keep the pipes open.
        process.terminationHandler = nil
        if let script { ScriptFile.remove(script) }
        input?.end()
        continuation.finish(
            throwing: ProcessError.launchFailed(executable: name, reason: ErrorText.of(error))
        )
    }

    func timeOut(grace: Duration) {
        let running = state.withLock { state in
            guard state.status == nil else { return false }
            state.timedOut = true
            return true
        }
        if running { terminate(grace: grace) }
    }

    func terminate(grace: Duration) {
        guard isRunning else { return }
        let pid = process.processIdentifier
        let groupKill = DispatchTime.now() + grace.timeInterval
        let leadsGroup = state.withLock { state in
            if state.leadsGroup, state.groupKill == nil { state.groupKill = groupKill }
            return state.leadsGroup
        }
        if leadsGroup {
            kill(-pid, SIGTERM)
            // Children may outlive the shell that led them, so the group gets SIGKILL whatever the
            // shell did; a group that is gone already gives ESRCH.
            DispatchQueue.processDeadlines.asyncAfter(deadline: groupKill) {
                kill(-pid, SIGKILL)
            }
            return
        }
        process.terminate()
        // A process still running keeps `self` alive through its termination handler.
        DispatchQueue.processDeadlines.asyncAfter(deadline: .now() + grace.timeInterval) { [weak self] in
            if self?.isRunning == true {
                kill(pid, SIGKILL)
            }
        }
    }

    private var isRunning: Bool {
        state.withLock { $0.status == nil } && process.isRunning
    }

    private func finish() {
        let outcome: (status: Int32, timedOut: Bool)? = state.withLock { state in
            guard !state.finished, let status = state.status, !state.awaitsGroup,
                state.openPipes.isEmpty || state.drained
            else { return nil }
            state.finished = true
            return (status, state.timedOut)
        }
        guard let outcome else { return }
        // Breaks the process → handler → self cycle.
        process.terminationHandler = nil
        if let script { ScriptFile.remove(script) }
        input?.end()
        if outcome.timedOut {
            continuation.finish(throwing: ProcessError.timedOut(executable: name))
        } else {
            continuation.yield(.exited(outcome.status))
            continuation.finish()
        }
    }
}

extension DispatchQueue {
    /// Where the timeout, the SIGKILL after the grace period and the end of the drain fire.
    ///
    /// Above the default QoS: with the CPU busy at a higher one, the default global queue ran a 300 ms
    /// grace timer 7–11 s late.
    fileprivate static let processDeadlines = DispatchQueue.global(qos: .userInitiated)
}
