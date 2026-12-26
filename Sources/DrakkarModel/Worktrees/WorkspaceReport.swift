#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How the agent of a workspace that an agent created ended or paused its work, for the agent that created it.
package struct WorkspaceReport: Sendable, Hashable, Codable {
    /// How the workspace's work ended or paused.
    package enum Outcome: String, Sendable, Hashable, Codable {
        /// Its agent finished its turn.
        case done
        /// Its agent ended its turn but waits for its background work, which wakes it: another report follows.
        case waiting
        /// Its agent ended in error, or exited.
        case error
        /// Its agent ran into the usage limit of the user's subscription; continued once it starts over, it
        /// reports again.
        case limit
        /// The user interrupted its agent mid-work; continued, it reports again.
        case interrupted
        /// Its setup failed, so its agent never ran.
        case setupFailed = "setup_failed"
        /// The workspace was deleted, by the user or a tool, before its agent reported.
        case deleted
    }

    /// The workspace's name as Drakkar's tools give it.
    package var workspace: String
    package var outcome: Outcome
    /// The agent's last message, or what failed; `nil` when there is none.
    package var text: String?
    /// When the usage limit of a ``Outcome/limit`` starts over; `nil` for other outcomes or when unknown.
    package var resetsAt: Date?

    package init(workspace: String, outcome: Outcome, text: String?, resetsAt: Date? = nil) {
        self.workspace = workspace
        self.outcome = outcome
        self.resetsAt = resetsAt
        let trimmed = text?.trimming(.whitespacesAndNewlines) ?? ""
        self.text = trimmed.isEmpty ? nil : Self.shortened(trimmed)
    }

    /// The line that opens the reports for the agent that created the workspaces.
    package static let lead =
        "Drakkar: reports of the agents of workspaces you created with create_workspaces. \(WorkspaceMessage.noAllow)"

    /// Characters of a report the agent gets; the rest is cut off.
    static let maxText = 20_000

    /// The report as the agent that created the workspace reads it: `Workspace cart finished:` and the
    /// agent's last message, with the time a usage limit starts over told against `now`.
    package func message(now: Date) -> String {
        let heading =
            switch outcome {
            case .done: "Workspace \(workspace) finished"
            case .waiting:
                "Workspace \(workspace) is not finished: its agent ended its turn but waits for its background work,"
                    + " and you get another report when it finishes"
            case .error: "Workspace \(workspace) ended in error"
            case .limit:
                "Workspace \(workspace) hit the usage limit"
                    + (resetsAt.map { "; it " + UsageText.resetPhrase($0, now: now) } ?? "")
            case .interrupted:
                "Workspace \(workspace) is not finished: the user interrupted its agent, and you get another report if"
                    + " they continue it"
            case .setupFailed: "Workspace \(workspace)'s setup failed; its agent did not run"
            case .deleted: "Workspace \(workspace) was deleted before its agent reported"
            }
        guard let text else {
            return heading + ([.waiting, .interrupted, .deleted].contains(outcome) ? "." : ", with no final message.")
        }
        return heading + ":\n" + text
    }

    /// A reply at the usage limit would run into the same limit, and an interrupted agent is the user's to continue.
    package var takesReply: Bool {
        switch outcome {
        case .done, .waiting, .error: true
        case .limit, .interrupted, .setupFailed, .deleted: false
        }
    }

    static let replyAdvice = "Don't reply only to acknowledge. If you don't know what the user wants, ask them."

    /// The text the agent that created the workspaces gets for `reports` at `now`: ``lead``, then each report;
    /// `nil` for none.
    package static func message(
        _ reports: [(report: WorkspaceReport, replyWay: AgentReplyWay?)],
        now: Date
    ) -> String? {
        guard !reports.isEmpty else { return nil }
        var parts = [lead]
        var takesReplies = false
        for (report, replyWay) in reports {
            parts.append(report.message(now: now))
            guard report.takesReply, let replyWay else { continue }
            takesReplies = true
            parts.append("To answer or correct it, \(replyWay.words).")
        }
        if takesReplies { parts.append(replyAdvice) }
        return parts.joined(separator: "\n\n")
    }

    private static func shortened(_ text: String) -> String {
        guard text.count > maxText else { return text }
        return String(text.prefix(maxText)) + "\n[… cut off by Drakkar]"
    }
}
