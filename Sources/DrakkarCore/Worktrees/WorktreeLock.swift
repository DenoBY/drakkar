import Foundation

/// Who holds a worktree lock, read from the reason given to `git worktree lock --reason`.
package enum WorktreeLock: Sendable, Hashable {
    /// What a Claude Code lock protects.
    package enum ClaudeHolder: String, Sendable, Hashable {
        /// A subagent's isolated worktree.
        case agent
        /// A worktree made by `claude --worktree`.
        case session
    }

    /// A lock Claude Code took while its process runs; `start` is its `ps -o lstart=` time, when given.
    case claude(holder: ClaudeHolder, name: String, pid: Int, start: String?)
    /// A lock Drakkar took; the text after `drakkar `.
    case drakkar(String)
    /// Any other lock; empty for a lock without a reason.
    case other(String)

    /// The word that starts every lock reason Drakkar writes.
    package static let drakkarPrefix = "drakkar"

    /// Reads a lock reason.
    package init(reason: String) {
        // Claude Code writes `claude agent <name> (pid 123 start <lstart>)` and the session form;
        // `start` lets a reused pid be told apart from the process that took the lock.
        let claudeLock = #/claude (agent|session) (.{1,255}) \(pid (\d{1,10})(?: start (.{1,255}))?\)/#
        if let match = reason.wholeMatch(of: claudeLock), let pid = Int(match.output.3) {
            let holder: ClaudeHolder = match.output.1 == "agent" ? .agent : .session
            self = .claude(
                holder: holder,
                name: String(match.output.2),
                pid: pid,
                start: match.output.4.map(String.init)
            )
        } else if reason == Self.drakkarPrefix {
            self = .drakkar("")
        } else if reason.hasPrefix(Self.drakkarPrefix + " ") {
            self = .drakkar(String(reason.dropFirst(Self.drakkarPrefix.count + 1)))
        } else {
            self = .other(reason)
        }
    }

    /// Returns the reason Drakkar passes to `git worktree lock --reason`.
    package static func drakkarReason(_ detail: String) -> String {
        detail.isEmpty ? drakkarPrefix : "\(drakkarPrefix) \(detail)"
    }
}
