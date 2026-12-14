#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A program to run, with its arguments, folder and environment.
package struct ProcessRequest: Sendable, Hashable {
    /// Program name looked up in `PATH`, or an absolute path.
    package var executable: String
    package var arguments: [String]
    /// Text the runner writes to a private temporary file, passed after ``arguments`` (a shell's
    /// options) and removed when the run ends, `nil` for none.
    ///
    /// Its bytes reach the program unaltered, unlike ``arguments`` and ``environment``: Foundation
    /// passes those decomposed (`й` becomes `и` and a combining breve), so a script given as
    /// `sh -c <script>` no longer matches composed text it reads.
    package var script: String?
    /// True to run ``script`` itself as the program, by its `#!` line, with ``arguments`` after its file: the file is
    /// then 0700, and ``executable`` only names the run in errors.
    package var scriptIsProgram = false
    /// Working directory, `nil` for the app's own.
    package var currentDirectory: URL?
    /// Variables set on top of the inherited environment.
    package var environment: [String: String]
    /// Inherited variables the process must not get, such as a secret of Drakkar's own.
    package var removedEnvironment: Set<String> = []
    /// False to give the process ``environment`` and nothing else, such as for one whose children inherit all it has.
    package var inheritsEnvironment = true
    /// True to stop the process's whole group on cancel or timeout, SIGKILL included, not only the
    /// process: a child of `sh -c "build && test"` that survives SIGTERM would otherwise outlive the shell.
    package var stopsProcessGroup = false
    /// Bytes written to stdin before it is closed, `nil` for `/dev/null`.
    package var input: Data?
    /// stdin its caller writes while the program runs, such as a language server's, in place of ``input``; the
    /// runner ends it once the program is gone.
    package var streamedInput: ProcessInput?
    /// An open file stdin reads in place of ``input`` and ``streamedInput``, none of it held in memory; `nil` for
    /// none.
    ///
    /// The caller opened it, keeps it and closes it after the run: what it opened is what the program gets, whatever
    /// lies at its path by then.
    package var inputDescriptor: Int32?
    /// An open file stdout writes in place of the result's ``ProcessResult/stdout``, none of it held in memory; `nil`
    /// keeps stdout.
    ///
    /// The caller opened it, keeps it and closes it after the run.
    package var outputDescriptor: Int32?
    /// Time limit after which the process is terminated, `nil` for none.
    package var timeout: Duration?
    /// Time between SIGTERM and SIGKILL when the run is cancelled, stopped or times out.
    package var terminationGrace: Duration
    /// Ends the program while its caller reads on to the exit, `nil` for none.
    package var stop: ProcessStop?

    package init(
        executable: String,
        arguments: [String] = [],
        currentDirectory: URL? = nil,
        environment: [String: String] = [:],
        input: Data? = nil,
        timeout: Duration? = nil,
        terminationGrace: Duration = .seconds(2)
    ) {
        self.executable = executable
        self.arguments = arguments
        self.currentDirectory = currentDirectory
        self.environment = environment
        self.input = input
        self.timeout = timeout
        self.terminationGrace = terminationGrace
    }
}

/// Exit status and full output of a finished process.
package struct ProcessResult: Sendable, Hashable, Codable {
    /// Exit code, or the signal number when the process was killed by a signal.
    package var status: Int32
    package var stdout: Data
    package var stderr: Data

    package init(status: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    /// True when the process exited with status 0.
    package var succeeded: Bool { status == 0 }

    /// Stdout decoded as UTF-8, invalid bytes replaced.
    package var stdoutText: String { stdout.lossyUTF8 }

    /// Stderr decoded as UTF-8, invalid bytes replaced.
    package var stderrText: String { stderr.lossyUTF8 }
}

extension Data {
    /// The bytes decoded as UTF-8, invalid sequences replaced with U+FFFD.
    package var lossyUTF8: String {
        // Tool output may carry bytes that are not UTF-8 (file names, binary diffs);
        // they must not cost the rest of the text.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: self, as: UTF8.self)
    }
}

/// A piece of output or the exit of a streamed process.
package enum ProcessEvent: Sendable, Hashable {
    case stdout(Data)
    case stderr(Data)
    /// Last event of the stream: the exit status.
    case exited(Int32)
}

/// Why a process could not run to completion.
package enum ProcessError: Error, Sendable, Hashable {
    /// The program is not in `PATH` or the file is not executable.
    case executableNotFound(String)
    case launchFailed(executable: String, reason: String)
    case timedOut(executable: String)
}

extension ProcessError: UserFacingError {
    package var sentence: String {
        switch self {
        case .executableNotFound(let executable): "\(executable) was not found or can't run."
        case .launchFailed(let executable, let reason): "\(executable) did not start: \(reason)"
        case .timedOut(let executable): "\(executable) took too long and was stopped."
        }
    }
}

/// Runs external programs; the only way the app and a host's engine start a non-terminal process.
package protocol ProcessRunner: Sendable {
    /// Runs a process to the end and collects its output.
    ///
    /// Cancelling the calling task terminates the process (SIGTERM, then SIGKILL).
    /// - Parameter request: The program and how to run it.
    /// - Returns: The exit status with stdout and stderr; a non-zero status is not an error.
    /// - Throws: `ProcessError`, or `CancellationError` when the task was cancelled.
    func run(_ request: ProcessRequest) async throws -> ProcessResult

    /// Runs a process and delivers its output as it arrives.
    ///
    /// The stream ends after `.exited`. Ending the iteration early terminates the process; so does the request's
    /// ``ProcessRequest/stop``, and the stream goes on to `.exited`.
    /// - Parameter request: The program and how to run it.
    /// - Returns: Output chunks followed by the exit status; fails with `ProcessError`.
    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error>
}

extension ProcessRunner {
    package func run(_ request: ProcessRequest) async throws -> ProcessResult {
        var result = ProcessResult(status: -1)
        for try await event in stream(request) {
            switch event {
            case .stdout(let data): result.stdout.append(data)
            case .stderr(let data): result.stderr.append(data)
            case .exited(let status): result.status = status
            }
        }
        // A cancelled stream ends without an error; the caller must not see a half result.
        try Task.checkCancellation()
        return result
    }
}
