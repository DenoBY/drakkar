import DrakkarModel
import Foundation
import Synchronization

/// Runs the host's programs in the tests with Foundation's `Process`, on macOS and Linux alike: the app's
/// own runner lives with the app, and a Linux host brings its own.
///
/// Git runs with the user's and the system's config switched off, so hooks, signing and aliases of the
/// machine do not change what the tests see.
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

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = [request.executable] + request.arguments
            let base = request.inheritsEnvironment ? Self.environment : [:]
            process.environment = base.merging(request.environment) { _, new in new }
                .filter { !request.removedEnvironment.contains($0.key) }
            if let folder = request.currentDirectory { process.currentDirectoryURL = folder }
            let output = Pipe()
            let errors = Pipe()
            let input = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = request.input == nil ? FileHandle.nullDevice : input
            let running = process
            continuation.onTermination = { _ in
                if running.isRunning { running.terminate() }
            }
            do {
                try process.run()
            } catch {
                continuation.finish(
                    throwing: ProcessError.launchFailed(executable: request.executable, reason: "\(error)")
                )
                return
            }
            if let bytes = request.input {
                Thread.detachNewThread {
                    input.fileHandleForWriting.write(bytes)
                    try? input.fileHandleForWriting.close()
                }
            }
            // Each pipe has its own reader: a full one would stall the process.
            let collected = Collected()
            for (pipe, isOutput) in [(output, true), (errors, false)] {
                Thread.detachNewThread {
                    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                    guard collected.add(bytes, isOutput: isOutput) else { return }
                    running.waitUntilExit()
                    let (stdout, stderr) = collected.both
                    if !stdout.isEmpty { continuation.yield(.stdout(stdout)) }
                    if !stderr.isEmpty { continuation.yield(.stderr(stderr)) }
                    continuation.yield(.exited(running.terminationStatus))
                    continuation.finish()
                }
            }
        }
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
