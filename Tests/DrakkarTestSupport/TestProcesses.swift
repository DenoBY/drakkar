import DrakkarModel
import Foundation
import Synchronization

/// Runs the host's programs in the tests with Foundation's `Process`, on macOS and Linux alike: the app's
/// own runner lives with the app, and a Linux host brings its own.
///
/// Git runs with the user's and the system's config switched off, so hooks, signing and aliases of the
/// machine do not change what the tests see. A request's script goes in a temporary file after its arguments, or runs
/// as the program, as the app's runner passes it; a stop sends SIGTERM to the program alone, never SIGKILL.
package struct TestProcesses: ProcessRunner {
    package static let environment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DRAKKAR_") }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test Author"
        environment["GIT_AUTHOR_EMAIL"] = "author@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test Author"
        environment["GIT_COMMITTER_EMAIL"] = "author@example.com"
        return environment
    }()

    package init() {}

    /// Programs running at once.
    ///
    /// A parallel run of hundreds of git tests would use up the descriptors of the process, and `Process` would fail
    /// to start with `EBADF`; more programs than the processors can run only make each of them slower. Eight a
    /// processor stay far below the descriptors' limit; fewer would make a test that runs many programs one after
    /// another, as a move's does, wait its turn behind the whole run for each of them, past its hang guard.
    private static let gate = ProcessGate(permits: max(16, ProcessInfo.processInfo.activeProcessorCount * 8))

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let (events, continuation) = AsyncThrowingStream.makeStream(of: ProcessEvent.self, throwing: (any Error).self)
        let task = Task {
            let program = ([request.executable] + request.arguments).joined(separator: " ")
            guard let permit = await Self.gate.acquire(for: program) else {
                continuation.finish(throwing: CancellationError())
                return
            }
            let (inner, innerContinuation) = AsyncThrowingStream.makeStream(
                of: ProcessEvent.self,
                throwing: (any Error).self
            )
            let script: URL?
            do {
                script = try Self.scriptFile(of: request)
            } catch {
                script = nil
                innerContinuation.finish(
                    throwing: ProcessError.launchFailed(executable: request.executable, reason: "\(error)")
                )
            }
            if script != nil || request.script == nil { Self.launch(request, script: script, into: innerContinuation) }
            do {
                for try await event in inner { continuation.yield(event) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
            if let script { try? FileManager.default.removeItem(at: script) }
            await Self.gate.release(permit)
        }
        continuation.onTermination = { _ in task.cancel() }
        return events
    }

    /// The request's script in a file of its own, `nil` without one.
    private static func scriptFile(of request: ProcessRequest) throws -> URL? {
        guard let text = request.script else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "drakkar-script-\(UUID().uuidString)")
        try Data(text.utf8).write(to: file)
        let mode = request.scriptIsProgram ? 0o700 : 0o600
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path(percentEncoded: false))
        return file
    }

    private static func launch(
        _ request: ProcessRequest,
        script: URL?,
        into continuation: AsyncThrowingStream<ProcessEvent, any Error>.Continuation
    ) {
        do {
            // Its own scope: what it opens closes with it.
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/env")
            let scriptPath = script.map { [$0.path(percentEncoded: false)] } ?? []
            process.arguments =
                request.scriptIsProgram && script != nil
                ? scriptPath + request.arguments
                : [request.executable] + request.arguments + scriptPath
            let base = request.inheritsEnvironment ? Self.environment : [:]
            process.environment = base.merging(request.environment) { _, new in new }
                .filter { !request.removedEnvironment.contains($0.key) }
            if let folder = request.currentDirectory { process.currentDirectoryURL = folder }
            let running = process
            continuation.onTermination = { _ in
                if running.isRunning { running.terminate() }
            }
            // The run ends once both pipes are read and the program exited, whichever comes last. Not by
            // `waitUntilExit()`: on Linux it spins its thread's empty run loop until the exit is noticed, a processor
            // each, and a run of many programs at once starved the tests that wait for theirs.
            let collected = Collected()
            let report: @Sendable () -> Void = {
                guard let (stderr, status) = collected.ended else { return }
                request.streamedInput?.end()
                if !stderr.isEmpty { continuation.yield(.stderr(stderr)) }
                continuation.yield(.exited(status))
                continuation.finish()
            }
            process.terminationHandler = { ended in
                collected.exited(ended.terminationStatus)
                report()
            }
            let output: Pipe
            let errors: Pipe
            let input: Pipe?
            do {
                // The pipes are made in the start's turn: no other program's start sees them.
                (output, errors, input) = try ProcessStarts.run(process) {
                    let output = Pipe()
                    let errors = Pipe()
                    // A pipe for input only when there is some: each one holds two descriptors.
                    let input = request.input == nil && request.streamedInput == nil ? nil : Pipe()
                    process.standardOutput = output
                    process.standardError = errors
                    process.standardInput = input ?? FileHandle.nullDevice
                    let kept = [output.fileHandleForReading, errors.fileHandleForReading]
                    return ((output, errors, input), kept + (input.map { [$0.fileHandleForWriting] } ?? []))
                }
            } catch {
                request.streamedInput?.end()
                continuation.finish(
                    throwing: ProcessError.launchFailed(executable: request.executable, reason: "\(error)")
                )
                return
            }
            request.stop?.whenStopped { [weak running] in terminate(running) }
            if let input { feed(request, to: input.fileHandleForWriting) }
            // Each pipe has its own reader: a full one would stall the process. stdout goes on as it comes, so a
            // caller that stops reading stops the program, as the app's runner does.
            for (pipe, isOutput) in [(output, true), (errors, false)] {
                Thread.detachNewThread {
                    let handle = pipe.fileHandleForReading
                    var bytes = Data()
                    while true {
                        let piece = handle.availableData
                        if piece.isEmpty { break }
                        if isOutput { continuation.yield(.stdout(piece)) } else { bytes.append(piece) }
                    }
                    try? handle.close()
                    collected.add(bytes, isOutput: isOutput)
                    report()
                }
            }
        }
    }
}

/// Sends SIGTERM to `process` unless it ended.
private func terminate(_ process: Process?) {
    if let process, process.isRunning { process.terminate() }
}

/// Writes the request's stdin and closes it: its bytes at once, or what the caller writes as the program runs, a
/// thread a write, until the input ends.
private func feed(_ request: ProcessRequest, to handle: FileHandle) {
    #if canImport(Darwin)
        // A program that exits without reading stdin must not kill the tests with SIGPIPE.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
    #else
        signal(SIGPIPE, SIG_IGN)
    #endif
    if let bytes = request.input {
        Thread.detachNewThread {
            // The throwing write: the other one traps on the broken pipe of a program that exited without reading.
            try? handle.write(contentsOf: bytes)
            try? handle.close()
        }
        return
    }
    guard let input = request.streamedInput else { return }
    Task {
        while let piece = await input.next() {
            await withCheckedContinuation { written in
                Thread.detachNewThread {
                    try? handle.write(contentsOf: piece.bytes)
                    written.resume()
                }
            }
            piece.done()
        }
        try? handle.close()
    }
}

/// Lets a bounded number of programs run at once.
///
/// A program that waits long for its turn names on stderr the programs that hold the permits: one that never gives
/// its permit back stalls every test that runs a program.
private actor ProcessGate {
    private var free: Int
    private var waiting: [(id: UUID, turn: CheckedContinuation<UUID?, Never>)] = []
    /// The programs that hold a permit, by permit, with when they took it.
    private var holders: [UUID: (program: String, since: ContinuousClock.Instant)] = [:]
    /// How long a program waits for its turn before the holders are named.
    private static let longWait = Duration.seconds(30)

    init(permits: Int) {
        free = permits
    }

    /// Takes a permit for `program`, waiting for one.
    ///
    /// - Returns: The permit for ``release(_:)``; `nil`, with no permit, when the caller was cancelled while it
    ///   waited: a cancelled test leaves the queue rather than wait behind the programs of a run under load.
    func acquire(for program: String) async -> UUID? {
        let id = UUID()
        if free > 0 {
            free -= 1
            holders[id] = (program, .now)
            return id
        }
        let watch = Task { [weak self] in
            try await Task.sleep(for: Self.longWait)
            await self?.tellHolders(waiting: program)
        }
        defer { watch.cancel() }
        let permit = await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((id, $0)) }
        } onCancel: {
            Task { await self.leave(id) }
        }
        if let permit { holders[permit] = (program, .now) }
        return permit
    }

    func release(_ permit: UUID) {
        holders[permit] = nil
        if waiting.isEmpty {
            free += 1
        } else {
            let next = waiting.removeFirst()
            next.turn.resume(returning: next.id)
        }
    }

    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: nil)
    }

    private func tellHolders(waiting program: String) {
        let now = ContinuousClock.Instant.now
        let held = holders.values.sorted { $0.since < $1.since }.map { "  \(now - $0.since): \($0.program)" }
        let text =
            "TestProcesses: \(program) waits \(Self.longWait) behind \(waiting.count - 1) others; "
            + "the programs that run:\n\(held.joined(separator: "\n"))\n"
        FileHandle.standardError.write(Data(text.utf8))
    }
}

/// The output of both pipes, gathered by their readers, and how the program exited.
private final class Collected: Sendable {
    private struct State {
        var stdout: Data?
        var stderr: Data?
        var status: Int32?
        var reported = false
    }

    private let state = Mutex(State())

    /// Keeps one pipe's bytes.
    func add(_ bytes: Data, isOutput: Bool) {
        state.withLock { state in
            if isOutput { state.stdout = bytes } else { state.stderr = bytes }
        }
    }

    /// Keeps the program's exit status.
    func exited(_ status: Int32) {
        state.withLock { $0.status = status }
    }

    /// stderr and the exit status once both pipes are read and the program exited, to the one caller that reports
    /// the run; `nil` before, and to every later caller.
    var ended: (stderr: Data, status: Int32)? {
        state.withLock { state in
            guard !state.reported, state.stdout != nil, let stderr = state.stderr, let status = state.status else {
                return nil
            }
            state.reported = true
            return (stderr, status)
        }
    }
}
