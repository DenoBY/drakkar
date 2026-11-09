import Darwin
import DrakkarProtocol
import Foundation
import os

/// One running `ssh`: stdout as a stream, stdin written in order on its own queue, the end of
/// stderr kept for the reason it stops.
///
/// A long-lived process with streaming stdin, which `ProcessRunner` does not run; it keeps the same
/// rules: the pipes are read while the process runs, and stopping is SIGTERM, then SIGKILL.
final class SSHProcess: Sendable {
    /// The bytes ssh writes to stdout; finishes when it closes stdout.
    ///
    /// Empty for a process without stdio.
    let output: AsyncStream<[UInt8]>
    /// The process id, for logs.
    let processIdentifier: Int32
    private let process: Process
    private let input: FileHandle?
    // Writes block on a full pipe while the network is slow: they run on their own serial queue,
    // never on the reader's, and in the order they were given.
    private let writer = DispatchQueue(label: "dev.drakkar.ssh.write")
    private let stderr = Shared(StderrTail())
    private let exit = Shared(ExitState())
    private let outputClosed = Shared(false)
    private static let log = Logger(subsystem: "dev.drakkar", category: "ssh")

    /// Starts ssh.
    ///
    /// - Parameters:
    ///   - executable: The ssh program.
    ///   - arguments: Its arguments.
    ///   - environment: Its whole environment.
    ///   - stdio: Whether stdin and stdout are pipes; otherwise both are `/dev/null`.
    /// - Throws: `SSHError.launchFailed` when the process cannot start.
    init(executable: String, arguments: [String], environment: [String: String], stdio: Bool) throws(SSHError) {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = environment
        let errors = Pipe()
        process.standardError = errors
        let (output, continuation) = AsyncStream.makeStream(of: [UInt8].self, bufferingPolicy: .unbounded)
        var stdin: Pipe?
        var stdout: Pipe?
        if stdio {
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            process.standardInput = inputPipe
            process.standardOutput = outputPipe
            let outputClosed = outputClosed
            outputPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    outputClosed.withLock { $0 = true }
                    continuation.finish()
                } else {
                    continuation.yield([UInt8](data))
                }
            }
            stdin = inputPipe
            stdout = outputPipe
        } else {
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            continuation.finish()
        }
        let tail = stderr
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                let waiters = tail.withLock { tail in
                    tail.closed = true
                    defer { tail.waiters = [] }
                    return tail.waiters
                }
                for waiter in waiters {
                    waiter.resume()
                }
            } else {
                tail.withLock { $0.append(data) }
            }
        }
        let exit = exit
        process.terminationHandler = { process in
            let status = process.terminationStatus
            let waiters = exit.withLock { state in
                state.status = status
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters {
                waiter.resume(returning: status)
            }
        }
        // The app's ends of the pipes stay out of what it starts, a terminal's shell too: one holding the end of
        // stdin open would keep the remote command, or a master's watcher, from seeing the app go. Foundation's Pipe
        // has no close-on-exec of its own, so a fork in the moment since it was made still takes them.
        for handle in [stdin?.fileHandleForWriting, stdout?.fileHandleForReading, errors.fileHandleForReading] {
            if let handle { _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC) }
        }
        do {
            try process.run()
        } catch {
            stdout?.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw .launchFailed(error.localizedDescription)
        }
        if let stdin {
            // A write after ssh exited must fail with EPIPE instead of killing the app with SIGPIPE.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }
        self.process = process
        self.output = output
        input = stdin?.fileHandleForWriting
        processIdentifier = process.processIdentifier
    }

    // Last resort when the owner never stopped ssh: it must not outlive every reference to it.
    deinit {
        Self.stop(process, grace: .seconds(2))
    }

    /// Writes bytes to stdin after everything written before.
    ///
    /// - Throws: `TransportClosed` when stdin is closed or ssh is gone.
    func write(_ bytes: [UInt8]) async throws(TransportClosed) {
        guard let input else { throw TransportClosed() }
        let written = await withCheckedContinuation { continuation in
            writer.async {
                do {
                    try input.write(contentsOf: Data(bytes))
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        guard written else { throw TransportClosed() }
    }

    /// Closes stdin after everything written before: the remote command reads its end.
    func closeInput() async {
        guard let input else { return }
        await withCheckedContinuation { continuation in
            writer.async {
                try? input.close()
                continuation.resume()
            }
        }
    }

    /// Stops ssh: SIGTERM now, SIGKILL if it is still running after `grace`.
    func terminate(grace: Duration = .seconds(2)) {
        Self.stop(process, grace: grace)
    }

    /// Whether ssh closed its stdout: the remote command ended or the channel broke.
    var hasClosedOutput: Bool {
        outputClosed.withLock { $0 }
    }

    /// Whether ssh has exited.
    var hasExited: Bool {
        exit.withLock { $0.status != nil }
    }

    /// Waits for ssh to exit.
    ///
    /// - Returns: Its exit status.
    func status() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status = exit.withLock { state in
                if state.status == nil { state.waiters.append(continuation) }
                return state.status
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    /// Waits for ssh to exit, up to `limit`.
    ///
    /// - Returns: Its exit status, `nil` when it still runs.
    func status(waitingUpTo limit: Duration) async -> Int32? {
        let (ended, end) = AsyncStream.makeStream(of: Int32.self)
        let waiter = Task {
            end.yield(await status())
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        defer {
            timer.cancel()
            waiter.cancel()
        }
        for await status in ended {
            return status
        }
        return nil
    }

    /// The end of what ssh wrote to stderr so far.
    var stderrText: String {
        String(printed: stderr.withLock { $0.bytes })
    }

    /// The end of what ssh wrote to stderr, once ssh closed it or `limit` passed.
    ///
    /// The exit can come before the last of stderr is read: its reason would be lost.
    func stderrText(waitingUpTo limit: Duration) async -> String {
        let (closed, close) = AsyncStream.makeStream(of: Never.self)
        let tail = stderr
        let timer = Task {
            try? await Task.sleep(for: limit)
            close.finish()
        }
        Task {
            await withCheckedContinuation { continuation in
                let done = tail.withLock { tail in
                    if !tail.closed { tail.waiters.append(continuation) }
                    return tail.closed
                }
                if done { continuation.resume() }
            }
            close.finish()
        }
        for await _ in closed {}
        timer.cancel()
        return stderrText
    }

    private static func stop(_ process: Process, grace: Duration) {
        guard process.isRunning else { return }
        let identifier = process.processIdentifier
        process.terminate()
        // Checks the Process, not the pid: Foundation reaps the child, so a pid reused after exit
        // is never killed.
        Task {
            try? await Task.sleep(for: grace)
            if process.isRunning {
                log.notice("ssh \(identifier) ignored SIGTERM, killing it")
                kill(identifier, SIGKILL)
            }
        }
    }
}

private struct ExitState: Sendable {
    var status: Int32?
    var waiters: [CheckedContinuation<Int32, Never>] = []
}

/// The last bytes of stderr: enough for ssh's reason, bounded for a server that prints a banner
/// on every channel.
private struct StderrTail: Sendable {
    static let limit = 8 * 1024
    var bytes: [UInt8] = []
    var closed = false
    var waiters: [CheckedContinuation<Void, Never>] = []

    mutating func append(_ data: Data) {
        bytes.append(contentsOf: data)
        if bytes.count > Self.limit { bytes.removeFirst(bytes.count - Self.limit) }
    }
}
