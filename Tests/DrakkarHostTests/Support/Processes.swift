import DrakkarProtocol
import Foundation
import Synchronization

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
    let output = try FileHandle(forWritingTo: outputFile)
    let errors = try FileHandle(forWritingTo: errorFile)
    defer {
        try? output.close()
        try? errors.close()
    }
    let process = Process()
    process.executableURL = URL(filePath: arguments[0])
    process.arguments = Array(arguments.dropFirst())
    if let environment { process.environment = environment }
    if let input {
        let inputFile = folder.appending(path: "in")
        try input.write(to: inputFile)
        process.standardInput = try FileHandle(forReadingFrom: inputFile)
    } else {
        process.standardInput = FileHandle.nullDevice
    }
    process.standardOutput = output
    process.standardError = errors
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    return ProgramResult(
        status: status,
        output: (try? String(contentsOf: outputFile, encoding: .utf8)) ?? "",
        errors: (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
    )
}

/// A protocol transport over a child process's stdin and stdout, as the Mac's ssh is one: the
/// child is `drakkar-host proxy --stdio`, directly or through `docker exec` or `ssh`.
final class ProcessTransport: HostTransport {
    let incoming: AsyncStream<[UInt8]>
    private let process: Process
    private let input: FileHandle
    /// Whether `close()` closed the input: a write to a closed `FileHandle` raises an Objective-C exception, which
    /// ends the test run, rather than throwing.
    private let isClosed = Mutex(false)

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
        let toChild = Pipe()
        let fromChild = Pipe()
        process.standardInput = toChild
        process.standardOutput = fromChild
        process.standardError = FileHandle.nullDevice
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
        #if os(macOS)
            // A child gone mid-write must fail the write, not end this process with SIGPIPE.
            _ = fcntl(toChild.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        try process.run()
        self.incoming = incoming
        self.process = process
        input = toChild.fileHandleForWriting
    }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        let input = input
        let written = isClosed.withLock { closed in
            guard !closed else { return false }
            return (try? input.write(contentsOf: bytes)) != nil
        }
        guard written else { throw TransportClosed() }
    }

    /// Ends the child's input, which ends the child; one still running a while later is terminated.
    func close() async {
        let input = input
        isClosed.withLock { closed in
            if !closed { try? input.close() }
            closed = true
        }
        let process = process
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
