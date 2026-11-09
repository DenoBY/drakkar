import DrakkarModel
import Foundation
import Synchronization

/// Runs the host's programs in the tests with Foundation's `Process`, on macOS and Linux alike: the app's
/// own runner lives with the app, and a Linux host brings its own.
///
/// Git runs with the user's and the system's config switched off, so hooks, signing and aliases of the
/// machine do not change what the tests see. A request's script goes in a temporary file after its arguments, as the
/// app's runner passes it; a stop ends the program, not its whole group.
struct TestProcesses: ProcessRunner {
    static let environment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DRAKKAR_") }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test Author"
        environment["GIT_AUTHOR_EMAIL"] = "author@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test Author"
        environment["GIT_COMMITTER_EMAIL"] = "author@example.com"
        return environment
    }()

    /// Programs running at once: a parallel run of hundreds of git tests would use up the descriptors of the
    /// process, and `Process` would fail to start with `EBADF`.
    private static let gate = ProcessGate(permits: 16)

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let (events, continuation) = AsyncThrowingStream.makeStream(of: ProcessEvent.self, throwing: (any Error).self)
        let task = Task {
            await Self.gate.acquire()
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
            await Self.gate.release()
        }
        continuation.onTermination = { _ in task.cancel() }
        return events
    }

    /// The request's script in a file of its own, `nil` without one.
    private static func scriptFile(of request: ProcessRequest) throws -> URL? {
        guard let text = request.script else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "drakkar-script-\(UUID().uuidString)")
        try Data(text.utf8).write(to: file)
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
            process.arguments =
                [request.executable] + request.arguments + (script.map { [$0.path(percentEncoded: false)] } ?? [])
            let base = request.inheritsEnvironment ? Self.environment : [:]
            process.environment = base.merging(request.environment) { _, new in new }
                .filter { !request.removedEnvironment.contains($0.key) }
            if let folder = request.currentDirectory { process.currentDirectoryURL = folder }
            let output = Pipe()
            let errors = Pipe()
            // A pipe for input only when there is some: each one holds two descriptors.
            let input = request.input == nil && request.streamedInput == nil ? nil : Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = input ?? FileHandle.nullDevice
            let running = process
            continuation.onTermination = { _ in
                if running.isRunning { running.terminate() }
            }
            do {
                try process.run()
            } catch {
                request.streamedInput?.end()
                continuation.finish(
                    throwing: ProcessError.launchFailed(executable: request.executable, reason: "\(error)")
                )
                return
            }
            if let input { feed(request, to: input.fileHandleForWriting) }
            // Each pipe has its own reader: a full one would stall the process. stdout goes on as it comes, so a
            // caller that stops reading stops the program, as the app's runner does.
            let collected = Collected()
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
                    guard collected.add(bytes, isOutput: isOutput) else { return }
                    running.waitUntilExit()
                    request.streamedInput?.end()
                    let stderr = collected.both.1
                    if !stderr.isEmpty { continuation.yield(.stderr(stderr)) }
                    continuation.yield(.exited(running.terminationStatus))
                    continuation.finish()
                }
            }
        }
    }
}

/// Writes the request's stdin and closes it: its bytes at once, or what the caller writes as the program runs, a
/// thread a write, until the input ends.
private func feed(_ request: ProcessRequest, to handle: FileHandle) {
    if let bytes = request.input {
        Thread.detachNewThread {
            handle.write(bytes)
            try? handle.close()
        }
        return
    }
    guard let input = request.streamedInput else { return }
    #if canImport(Darwin)
        // A program that exits without reading stdin must not kill the tests with SIGPIPE.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
    #else
        signal(SIGPIPE, SIG_IGN)
    #endif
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
private actor ProcessGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) {
        free = permits
    }

    func acquire() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

/// The output of both pipes, gathered by their readers.
private final class Collected: Sendable {
    private let pipes = Mutex<(stdout: Data?, stderr: Data?)>((nil, nil))

    /// Keeps one pipe's bytes; true for the reader that finishes last, which reports the run.
    func add(_ bytes: Data, isOutput: Bool) -> Bool {
        pipes.withLock { pipes in
            if isOutput { pipes.stdout = bytes } else { pipes.stderr = bytes }
            return pipes.stdout != nil && pipes.stderr != nil
        }
    }

    var both: (Data, Data) {
        pipes.withLock { ($0.stdout ?? Data(), $0.stderr ?? Data()) }
    }
}
