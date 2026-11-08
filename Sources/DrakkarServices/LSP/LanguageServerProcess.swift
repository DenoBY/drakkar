import Darwin
import DrakkarModel
import Foundation
import os

/// A byte pipe to a JSON-RPC peer; lets the connection run over a process or an in-memory fake.
protocol RPCTransport: Sendable {
    /// Bytes from the peer in arrival order; finishes when the peer closes its output.
    var incoming: AsyncStream<Data> { get }
    /// Queues bytes for the peer without waiting; bytes reach it in call order.
    ///
    /// A failed write is not reported here: a peer that cannot take input is gone, and the
    /// reader sees its output close.
    func enqueue(_ data: Data)
}

/// A long-lived language server process with stdin, stdout and stderr pipes.
///
/// Kept inside the LSP folder until the shared `ProcessRunner` supports long-lived processes
/// with streaming stdin; it follows the same rules: pipes are read while the process runs,
/// and stopping is SIGTERM, then SIGKILL after a grace period.
actor LanguageServerProcess: RPCTransport {
    nonisolated let incoming: AsyncStream<Data>
    nonisolated let processIdentifier: Int32
    private let process: Process
    private let input: FileHandle
    /// How long a SIGTERM may be ignored before SIGKILL.
    private let killGrace: Duration
    // Writes can block on a full pipe while the server is busy; they run on their own serial
    // queue so the actor stays free, and FIFO order keeps didChange edits in sequence.
    private let writer = DispatchQueue(label: "dev.drakkar.lsp.write")
    private let stderr: OutputTail
    /// Reads stderr until the server closes it; finishes when the process exits.
    private let stderrDrain: Task<Void, Never>
    private static let log = Logger(subsystem: "dev.drakkar", category: "lsp")

    /// Starts the process.
    ///
    /// - Parameters:
    ///   - executable: Absolute path of the binary.
    ///   - arguments: Arguments after the binary.
    ///   - directory: Working directory, the project root.
    ///   - environment: The whole environment of the process.
    ///   - killGrace: How long a SIGTERM may be ignored before SIGKILL.
    /// - Throws: `LSPError.launchFailed` when the process cannot be started.
    init(
        executable: String,
        arguments: [String],
        directory: String,
        environment: [String: String],
        killGrace: Duration = .seconds(5)
    ) throws {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(filePath: directory, directoryHint: .isDirectory)
        process.environment = environment
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let (incoming, output) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        let (errors, errorOutput) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        // The handlers capture only the stream continuations, never the actor.
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                output.finish()
            } else {
                output.yield(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                errorOutput.finish()
            } else {
                errorOutput.yield(data)
            }
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw LSPError.launchFailed("\((executable as NSString).lastPathComponent): \(error.localizedDescription)")
        }
        // A write after the server died must fail with EPIPE instead of killing the app with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        self.process = process
        self.input = stdin.fileHandleForWriting
        self.incoming = incoming
        self.processIdentifier = process.processIdentifier
        self.killGrace = killGrace
        let tail = OutputTail()
        self.stderr = tail
        self.stderrDrain = Task {
            for await chunk in errors {
                await tail.append(chunk)
            }
        }
    }

    // Last resort when the owner never stopped the server: it must not outlive every reference to it.
    deinit {
        Self.stop(process, grace: killGrace)
    }

    nonisolated func enqueue(_ data: Data) {
        let input = input
        writer.async {
            do {
                try input.write(contentsOf: data)
            } catch {
                Self.log.debug("language server stdin closed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The last lines the server printed to stderr, the best explanation of a crash.
    ///
    /// - Parameter wait: How long to wait for stderr to close. A dying server's last words arrive on
    ///   their own pipe, possibly after stdout closed and before Foundation marks the process exited,
    ///   so the wait does not depend on `isRunning`.
    /// - Returns: Up to the last 20 lines, trimmed.
    func stderrTail(waitingUpTo wait: Duration = .zero) async -> String {
        if wait > .zero {
            let drain = stderrDrain
            // `drain.value` does not end on cancellation, so a task group would wait for it past the
            // limit, for as long as a server whose connection broke runs on with stderr open. The
            // waiting task ends with stderr, when the process does.
            let (ended, end) = AsyncStream.makeStream(of: Never.self)
            Task {
                await drain.value
                end.finish()
            }
            let timer = Task {
                try? await Task.sleep(for: wait)
                end.finish()
            }
            for await _ in ended {}
            timer.cancel()
        }
        return await stderr.text()
    }

    /// Whether the process is still running.
    func isRunning() -> Bool {
        process.isRunning
    }

    /// Stops the process: SIGTERM now, SIGKILL if it is still alive after the grace period.
    ///
    /// Returns at once; the wait happens in the background so closing an editor is not delayed.
    func terminate() {
        Self.stop(process, grace: killGrace)
    }

    private static func stop(_ process: Process, grace: Duration) {
        guard process.isRunning else { return }
        let identifier = process.processIdentifier
        process.terminate()
        // Checks the Process, not just the pid: Foundation reaps the child, so a pid reused by
        // another program after exit is never killed.
        Task {
            try? await Task.sleep(for: grace)
            if process.isRunning {
                log.notice("language server \(identifier) ignored SIGTERM, killing it")
                kill(identifier, SIGKILL)
            }
        }
    }
}

/// The last lines of a stream of text output.
actor OutputTail {
    private static let lineLimit = 20
    /// Bytes of one line kept at most: a server printing progress without newlines must not grow it
    /// for as long as it runs.
    static let lineByteLimit = 4096
    private var lines: [String] = []
    /// Bytes after the last newline; kept raw because a chunk can end inside a UTF-8 character.
    private var partialLine = Data()

    func append(_ chunk: Data) {
        partialLine.append(chunk)
        while let newline = partialLine.firstIndex(of: 0x0A) {
            lines.append(Self.decode(Self.ending(of: partialLine[partialLine.startIndex..<newline])))
            partialLine = Data(partialLine[partialLine.index(after: newline)...])
        }
        if partialLine.count > Self.lineByteLimit { partialLine = Data(Self.ending(of: partialLine[...])) }
        if lines.count > Self.lineLimit {
            lines.removeFirst(lines.count - Self.lineLimit)
        }
    }

    /// The last ``lineByteLimit`` bytes of a line, starting on a character boundary.
    static func ending(of line: Data.SubSequence) -> Data.SubSequence {
        var ending = line.suffix(lineByteLimit)
        while let first = ending.first, ending.count < line.count, first & 0xC0 == 0x80 {
            ending = ending.dropFirst()
        }
        return ending
    }

    func text() -> String {
        (lines + [Self.decode(partialLine)]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decode(_ bytes: Data) -> String {
        String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
}
