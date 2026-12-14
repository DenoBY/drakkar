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

    /// `2026-11-07T20:20:00+01:00`: a time for the agent, in local time with its offset.
    package static func time(_ date: Date) -> JSONValue {
        .string(date.formatted(Date.ISO8601FormatStyle(timeZone: .current)))
    }

    /// The end of a setup's output, enough to see why it failed.
    package static func lastLines(of output: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).suffix(20).joined(separator: "\n")
    }

    /// `3 files, +10 -2`: a workspace's changes as `workspace_status` gives them.
    package static func diff(files: Int, additions: Int, deletions: Int) -> String {
        "\(files == 1 ? "1 file" : "\(files) files"), +\(additions) -\(deletions)"
    }
}
