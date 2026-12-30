#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One run of a workspace's setup or teardown as Drakkar keeps it: what ran, how it ended, when, for how
/// long and the end of what it printed.
///
/// Only the last run of each command of a workspace is kept (``WorkspaceLastRuns``), so an agent asked to
/// check a slow or broken setup sees what the user saw.
package struct WorkspaceCommandRun: Sendable, Hashable, Codable {
    /// How the command ended.
    package enum Result: Sendable, Hashable, Codable {
        /// It ran and exited with status 0.
        case succeeded
        /// It ran and exited with another status, or a signal's number.
        case failed(status: Int32)
        /// The shell did not start, or `.drakkar/workspace/` was not what the command may run with.
        case couldNotStart(reason: String)
        /// It was stopped, as when the creation of its workspace was cancelled.
        case cancelled
        /// A file of the workspace's `.drakkar/workspace/` was changed there and not committed, so it did not run.
        case keptChanges(path: String)
        /// It needs the user's approval it does not have, so it did not run.
        case notApproved

        package var holdsAgent: Bool {
            switch self {
            case .failed, .couldNotStart, .cancelled, .keptChanges: true
            case .succeeded, .notApproved: false
            }
        }
    }

    package static let cutShort = "Drakkar restarted before the setup ended."
    package static let agentDidNotStart = "Its agent did not start."
    package static let deviceRemoved = "The device that started it was removed."

    /// Lines of output kept at most.
    package static let outputLines = 60
    /// Bytes of output kept at most, UTF-8.
    package static let outputBytes = 8 * 1024

    package var command: String
    package var started: Date
    /// Seconds it ran; `nil` when it did not run.
    package var duration: Double?
    package var result: Result
    /// The end of what it printed, stdout then stderr, at most ``outputLines`` lines and ``outputBytes``.
    package var output: String
    /// True when ``output`` lost its beginning to the limits.
    package var isOutputCut: Bool

    /// Creates a run, keeping only the end of `output`.
    package init(command: String, started: Date, duration: Double?, result: Result, output: String) {
        self.command = command
        self.started = started
        self.duration = duration
        self.result = result
        (self.output, isOutputCut) = Self.tail(of: output)
    }

    /// True when the command ran and exited with status 0.
    package var succeeded: Bool { result == .succeeded }

    /// The outcome in a few words for an agent: `succeeded`, `failed with exit status 1`,
    /// `not run: waiting for the user's approval`.
    package var summary: String {
        switch result {
        case .succeeded: "succeeded"
        case .failed(let status): "failed with exit status \(status)"
        case .couldNotStart(let reason): "did not start: \(reason)"
        case .cancelled: "stopped before it ended"
        case .keptChanges(let path):
            "not run: \(path) was changed in this workspace and is not committed (kept changes)"
        case .notApproved: "not run: waiting for the user's Allow"
        }
    }

    /// What a failed run printed, or why it did not run when it printed nothing.
    package var failureText: String {
        guard output.isEmpty else { return output }
        switch result {
        case .couldNotStart(let reason): return reason
        case .keptChanges(let path): return Self.keptChanges(path)
        case .succeeded, .failed, .cancelled, .notApproved: return ""
        }
    }

    /// Why a setup did not run over `path`, a file of `.drakkar/workspace/` changed and not committed.
    package static func keptChanges(_ path: String) -> String {
        "\(path) was changed in this workspace and is not committed; setup does not run over it."
    }

    /// The last ``outputLines`` lines of `text`, then its last ``outputBytes`` bytes, without the
    /// surrounding newlines; true when something was cut.
    package static func tail(of text: String) -> (text: String, isCut: Bool) {
        let trimmed = text.trimming(.newlines)
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        var kept = lines.count > outputLines ? lines.suffix(outputLines).joined(separator: "\n") : trimmed
        var isCut = lines.count > outputLines
        if kept.utf8.count > outputBytes {
            let bytes = Array(kept.utf8.suffix(outputBytes))
            // Start on a whole UTF-8 sequence: skip the continuation bytes of a cut one.
            let start = bytes.firstIndex { $0 & 0xC0 != 0x80 } ?? bytes.endIndex
            // The suffix of valid UTF-8 from a sequence's start is valid UTF-8.
            kept = String(bytes: bytes[start...], encoding: .utf8) ?? ""
            isCut = true
        }
        return (kept, isCut)
    }
}

/// The teardown of a workspace that was then deleted: its runs went with it, this one stays with its project.
package struct RemovedWorkspaceRun: Sendable, Hashable, Codable {
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    package var workspace: String
    package var run: WorkspaceCommandRun

    package init(workspace: String, run: WorkspaceCommandRun) {
        self.workspace = workspace
        self.run = run
    }
}

/// The last setup, teardown and full setup Drakkar ran in one workspace.
package struct WorkspaceLastRuns: Sendable, Hashable, Codable {
    package var setup: WorkspaceCommandRun?
    package var teardown: WorkspaceCommandRun?
    package var fullSetup: WorkspaceCommandRun?

    package init(
        setup: WorkspaceCommandRun? = nil,
        teardown: WorkspaceCommandRun? = nil,
        fullSetup: WorkspaceCommandRun? = nil
    ) {
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
    }

    /// When the latest of the runs started; `.distantPast` without any.
    package var latest: Date {
        [setup?.started, teardown?.started, fullSetup?.started].compactMap(\.self).max() ?? .distantPast
    }
}
