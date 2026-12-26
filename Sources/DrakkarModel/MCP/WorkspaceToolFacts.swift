#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The facts of a workspace that `list_workspaces`, `workspace_status` and `workspace_info` give, in the words the
/// Mac's window and the engine of a server share.
package enum WorkspaceToolFacts {
    /// `working`, `needs you`, `done`, `limit` (the usage limit), `idle`, `error` or `not running`: the state of the
    /// agents of a workspace whose statuses roll up to `status`, `nil` when none of them runs.
    package static func agentState(_ status: AgentStatus?) -> String {
        guard let status else { return notRunning }
        switch status.category {
        // Its turn is over, but its background subagents or the workspaces it created still work.
        case .working, .waiting: return AgentStatus.Category.working.word
        case .failure: return status == .error ? status.category.word : notRunning
        case .idle, .done, .limit, .needsYou: return status.category.word
        }
    }

    private static let notRunning = "not running"

    /// `result`: the outcome of a workspace's last report, its text and when its usage limit starts over.
    package static func result(_ report: WorkspaceReport) -> JSONValue {
        var result: [String: JSONValue] = [
            "outcome": .string(report.outcome.rawValue), "report": .string(report.text ?? ""),
        ]
        if let resetsAt = report.resetsAt { result["resets_at"] = time(resetsAt) }
        return .object(result)
    }

    /// `session`, and `session_address` when it has one of its own: how to message the session of an agent.
    package static func session(_ address: AgentSessionAddress) -> [String: JSONValue] {
        var object: [String: JSONValue] = ["session": .string(address.name ?? address.recipient)]
        if address.recipient != address.name { object["session_address"] = .string(address.recipient) }
        return object
    }

    /// `2026-11-07T20:20:00+01:00`: a time for the agent, in local time with its offset.
    package static func time(_ date: Date) -> JSONValue {
        .string(date.formatted(Date.ISO8601FormatStyle(timeZone: .current)))
    }

    /// The end of a setup's output, enough to see why it failed.
    package static func lastLines(of output: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).suffix(20).joined(separator: "\n")
    }

    /// The failed setups of a workspace's projects, each under its name when there are several, in the order given.
    ///
    /// Each project is cut on its own, so every failure stays in the text, however long the first one's output.
    ///
    /// - Parameters:
    ///   - failures: The projects and their runs; `nil` for one that did not run, as when its worktree went.
    ///   - text: What a run shows; by default the end of what it printed, or why it did not run.
    /// - Returns: The text.
    package static func setupFailures(
        _ failures: [(project: String, run: WorkspaceCommandRun?)],
        each text: (WorkspaceCommandRun) -> String = { lastLines(of: $0.failureText) }
    ) -> String {
        let texts = failures.map { ($0.project, $0.run.map(text) ?? "") }
        guard texts.count > 1 else { return texts.first?.1 ?? "" }
        return texts.map { "\($0.0):\n\($0.1)" }.joined(separator: "\n\n")
    }

    /// `3 files, +10 -2`: a workspace's changes as `workspace_status` gives them.
    package static func diff(files: Int, additions: Int, deletions: Int) -> String {
        "\(plural(files, "file")), +\(additions) -\(deletions)"
    }

    /// `setup`: where a workspace's setup stands.
    package enum Setup: String, Codable, Sendable, Hashable {
        /// It waits for the user's answer to "Run this setup?".
        case waitingForApproval = "waiting_for_approval"
        case running
        case failed
        /// The user stopped it.
        case stopped
        /// The user answered "Run this setup?" with Skip.
        case skipped
        /// A setup appeared after the workspace was made without one.
        case notRun = "not_run"
        case ok

        /// How the run `run` of a workspace's setup ended.
        package init(endOf run: WorkspaceCommandRun) {
            switch run.result {
            case .succeeded: self = .ok
            case .failed, .couldNotStart, .keptChanges: self = .failed
            case .cancelled: self = .stopped
            case .notApproved: self = .skipped
            }
        }
    }

    /// `full_setup`: a workspace's full setup while it runs, or once it failed or the user stopped it.
    package enum FullSetup: String, Codable, Sendable, Hashable {
        case running
        case failed
        case stopped

        /// How the run `run` of a workspace's full setup ended; `nil` for one that passed or was not run.
        package init?(endOf run: WorkspaceCommandRun) {
            switch run.result {
            case .failed, .couldNotStart, .keptChanges: self = .failed
            case .cancelled: self = .stopped
            case .succeeded, .notApproved: return nil
            }
        }
    }

    /// What `workspace_status` says of a workspace still being made: its files are copied or its setup runs, and its
    /// agent has not started.
    ///
    /// - Parameters:
    ///   - name: Its name in Drakkar's tools.
    ///   - createdBy: Who asked for it.
    ///   - copiedFiles: The files copied into it so far; `nil` before the first count.
    /// - Returns: The object `workspace_status` answers with.
    package static func creating(_ name: String, createdBy: WorkspaceCreator, copiedFiles: Int?) -> JSONValue {
        var object: [String: JSONValue] = [
            "workspace": .string(name),
            "status": "setting_up",
            "created_by": .string(createdBy.rawValue),
            "agent": .string(agentState(nil)),
            "setup": .string(Setup.running.rawValue),
            "merged": false,
        ]
        if let copiedFiles { object["copied_files"] = .number(Double(copiedFiles)) }
        return .object(object)
    }
}
