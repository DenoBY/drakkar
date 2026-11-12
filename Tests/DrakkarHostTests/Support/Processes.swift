import DrakkarProtocol
import Foundation
import Synchronization

/// Starts the tests' programs one at a time.
///
/// On Linux Foundation's `Process` closes in its child the descriptors it found open before `posix_spawn`, so a
/// pipe or socket another thread made meanwhile for a program of its own goes to this child too, and to what that
/// child starts. Foundation tells a program ended, and its pipes reach their end, only once every holder let go: a
/// short program whose pipe went to a git hook that waits, or to a proxy that runs for the whole test, never ends.
/// Each start makes its descriptors in its turn, and the ends this process keeps are close-on-exec before the next.
enum ProcessStarts {
    private static let turn = NSLock()

    /// Runs `process` in the start's turn.
    ///
    /// - Parameters:
    ///   - process: The program, all but its stdio set up.
    ///   - prepare: Makes the program's stdio and sets it on `process`; returns what the caller keeps, and the ends of
    ///     it this process keeps, which no later program may get.
    /// - Returns: What `prepare` returned.
    /// - Throws: What `prepare` or `run()` throws.
    static func run<Kept>(
        _ process: Process,
        prepare: () throws -> (Kept, [FileHandle])
    ) throws -> Kept {
        turn.lock()
        defer { turn.unlock() }
        let (kept, ends) = try prepare()
        try process.run()
        for end in ends {
            let descriptor = end.fileDescriptor
            _ = fcntl(descriptor, F_SETFD, fcntl(descriptor, F_GETFD) | FD_CLOEXEC)
        }
        return kept
    }
}

/// What a program printed and how it ended.
struct ProgramResult: Sendable {
    var status: Int32
    var output: String
    var errors: String
}

/// Runs `arguments` to its end.
///
/// Output goes to files rather than pipes, so a chatty program cannot fill a pipe nobody reads yet.
///
/// - Parameters:
///   - arguments: The program, then its arguments.
///   - environment: The program's environment; `nil` for this process's.
///   - input: What the program reads on stdin; nothing by default.
/// - Returns: How it ended and what it printed.
/// - Throws: When the program cannot be started.
func runToEnd(
    _ arguments: [String],
    environment: [String: String]? = nil,
    input: Data? = nil
) async throws -> ProgramResult {
    let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-run-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let outputFile = folder.appending(path: "out")
    let errorFile = folder.appending(path: "err")
    try Data().write(to: outputFile)
    try Data().write(to: errorFile)
    let inputFile = folder.appending(path: "in")
    if let input { try input.write(to: inputFile) }
    let process = Process()
    process.executableURL = URL(filePath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    if let environment { process.environment = environment }
    // The files are opened in the start's turn, as a pipe would be: no other program's start gets them.
    let opened = Mutex<[FileHandle]>([])
    defer {
        for handle in opened.withLock({ $0 }) { try? handle.close() }
    }
    let prepare = { () throws -> (Void, [FileHandle]) in
        let output = try FileHandle(forWritingTo: outputFile)
        let errors = try FileHandle(forWritingTo: errorFile)
        let reading = input == nil ? nil : try FileHandle(forReadingFrom: inputFile)
        let handles = [output, errors] + (reading.map { [$0] } ?? [])
        opened.withLock { $0 = handles }
        process.standardInput = reading ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        return ((), handles)
    }
    // A cancelled test stops the program: one that never ends, such as a `docker exec` Docker no longer answers, would
    // keep the test from ending, and the hang guard could not end it.
    let stop = ProgramStop(process)
    let status: Int32 = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try ProcessStarts.run(process, prepare: prepare)
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            stop.started()
        }
    } onCancel: {
        stop.cancel()
    }
    return ProgramResult(
        status: status,
        output: (try? String(contentsOf: outputFile, encoding: .utf8)) ?? "",
        errors: (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
    )
}

/// Stops a program of ``runToEnd(_:environment:input:)`` once its test is cancelled, whether it had started then
/// or starts after: SIGTERM, then SIGKILL for one that does not end on it.
private final class ProgramStop: Sendable {
    private let process: Process
    /// Whether the program runs, and whether the test was cancelled.
    private let state = Mutex((running: false, cancelled: false))

    init(_ process: Process) {
        self.process = process
    }

    func started() {
        let cancelled = state.withLock { state in
            state.running = true
            return state.cancelled
        }
        if cancelled { stop() }
    }

    func cancel() {
        let running = state.withLock { state in
            state.cancelled = true
            return state.running
        }
        if running { stop() }
    }

    private func stop() {
        let process = process
        process.terminate()
        let pid = process.processIdentifier
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 10)
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// A protocol transport over a child process's stdin and stdout, as the Mac's ssh is one: the
/// child is `drakkar-host proxy --stdio`, directly or through `docker exec` or `ssh`.
final class ProcessTransport: HostTransport {
    let incoming: AsyncStream<[UInt8]>
    private let process: Process
    private let input: FileHandle
    /// Whether `close()` came, and whether a write is under way, which then closes the input itself: a write to a
    /// closed `FileHandle` raises an Objective-C exception, which ends the test run, rather than throwing.
    private let state = Mutex((closed: false, writing: false))

    /// Starts the child.
    ///
    /// - Parameters:
    ///   - arguments: The program, then its arguments.
    ///   - environment: Its environment; `nil` for this process's.
    /// - Throws: When the program cannot be started.
    init(_ arguments: [String], environment: [String: String]? = nil) throws {
        ignoreBrokenPipes()
        let process = Process()
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        if let environment { process.environment = environment }
        process.standardError = FileHandle.nullDevice
        // The pipes are made in the start's turn: a proxy runs for the whole test, and another program's pipe it got
        // would keep that program from ending for as long.
        let (toChild, fromChild) = try ProcessStarts.run(process) {
            let toChild = Pipe()
            let fromChild = Pipe()
            process.standardInput = toChild
            process.standardOutput = fromChild
            #if os(macOS)
                // A child gone mid-write must fail the write, not end this process with SIGPIPE.
                _ = fcntl(toChild.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            #endif
            return ((toChild, fromChild), [toChild.fileHandleForWriting, fromChild.fileHandleForReading])
        }
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        fromChild.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield([UInt8](data))
            }
        }
        self.incoming = incoming
        self.process = process
        input = toChild.fileHandleForWriting
    }

    /// Writes the bytes to the child's input on a thread of its own.
    ///
    /// A child that stops reading blocks the write, which must hold neither a thread of the cooperative pool nor
    /// the lock `close()` takes. The connection writes one batch at a time.
    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        let open = state.withLock { state in
            guard !state.closed else { return false }
            state.writing = true
            return true
        }
        guard open else { throw TransportClosed() }
        let written = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            Thread.detachNewThread { [self] in
                let written = (try? input.write(contentsOf: bytes)) != nil
                // A close that came meanwhile left the input to this write.
                let closeNow = state.withLock { state in
                    state.writing = false
                    return state.closed
                }
                if closeNow { try? input.close() }
                done.resume(returning: written)
            }
        }
        guard written else { throw TransportClosed() }
    }

    /// Ends the child's input, which ends the child; one still running a while later is terminated.
    ///
    /// A write still blocked on a child that does not read ends with the child, terminated at once.
    func close() async {
        let process = process
        let blocked = state.withLock { state in
            defer { state.closed = true }
            guard !state.closed else { return false }
            if !state.writing { try? input.close() }
            return state.writing
        }
        if blocked, process.isRunning { process.terminate() }
        Task {
            try? await Task.sleep(for: .seconds(10))
            if process.isRunning { process.terminate() }
        }
    }
}

/// On Linux a write to a pipe whose reader is gone raises SIGPIPE, which would end the test run; on macOS
/// `ProcessTransport` turns it off for its own pipe.
private func ignoreBrokenPipes() {
    #if os(Linux)
        _ = brokenPipesIgnored
    #endif
}

#if os(Linux)
    private let brokenPipesIgnored: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()
#endif
