/// The area of Drakkar a log line comes from: the category of the system log on a Mac, a field of each line of the
/// log files.
package enum LogCategory: String, Sendable, CaseIterable {
    /// Launch, quit, the one Drakkar of a data folder, menus, fonts, harnesses and scenarios.
    case app
    /// The machine itself: power, notifications, updates, the login shell's environment.
    case system
    /// libghostty, panes, the shell integration, secure input, clipboard.
    case terminal
    /// The editor, Files, Markdown and the language servers.
    case editor
    /// git, Commit, Push, the Git log and Review.
    case git
    /// Projects, workspaces and their worktrees, groups of repositories, copies, synced files.
    case workspaces
    /// Agents, their starts and sessions on machines, their settings.
    case agents
    /// Transcripts and the sessions' list.
    case sessions
    /// The hook server, MCP, the agents' hooks and status lines.
    case hooks
    /// Flows, their groups, approvals and plugins.
    case flows
    /// Automations, the Inbox, connections and their secrets.
    case automations
    /// The machine list, this Mac's host, places on servers, moves and replicas.
    case machines
    /// ssh, the link to a server's host, its install and the terminals attached over it.
    case remote
    /// The host's engine, on a Mac and on a server.
    case host
    /// Drakkar's own files: settings, state, caches, preferences, Backlog.
    case storage
}

/// How much a log line matters, from the least.
package enum LogLevel: Int, Sendable, Comparable, CaseIterable {
    /// What a hot path does: off unless asked for.
    case debug
    /// A step of a lifecycle: kept in memory on a Mac, never in its log file.
    case info
    /// A change of state worth finding later: a launch, a server's link up, down or back, a handover.
    case notice
    /// An operation that failed.
    case error
    /// An invariant that broke: a state Drakkar should never be in.
    case fault

    package static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The level as the log files name it, swift-log's names: `critical` for a fault.
    package var fileName: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "critical"
        }
    }
}
