import Foundation

/// A folder opened in Drakkar: one project tab in the title bar.
package struct Project: Sendable, Hashable, Codable, Identifiable {
    package var id: URL { root }
    /// Folder of the main checkout.
    package var root: URL
    /// Name shown in the project tab and on Welcome.
    package var name: String
    /// Welcome group the project belongs to, `nil` for ungrouped.
    package var group: String?

    package init(root: URL, name: String? = nil, group: String? = nil) {
        self.root = root
        self.name = name ?? root.lastPathComponent
        self.group = group
    }
}

/// A working copy of a project: the user's own branch or a git worktree.
package struct Workspace: Sendable, Hashable, Codable, Identifiable {
    package var id: URL { path }
    /// `ws-N` for worktrees, the branch name for the main checkout.
    package var name: String
    package var path: URL
    /// Local branch checked out here, `nil` when HEAD is detached.
    package var branch: String?
    /// True for the main checkout (YOUR BRANCH in the sidebar).
    package var isMain: Bool

    package init(name: String, path: URL, branch: String?, isMain: Bool) {
        self.name = name
        self.path = path
        self.branch = branch
        self.isMain = isMain
    }
}

/// Program running in a pane.
package enum AgentKind: String, Sendable, Hashable, Codable {
    case claude
    case shell

    /// The name Drakkar's interface gives it: `claude`.
    package var name: String { rawValue }

    /// The mark before its name in Drakkar's interface: `✻` for claude, `❯` for a shell.
    package var mark: String {
        switch self {
        case .claude: "✻"
        case .shell: "❯"
        }
    }
}

/// State of an agent as shown by the status dot and word.
package enum AgentStatus: Sendable, Hashable, Codable {
    case idle
    case working
    case needsYou
    /// The agent ended its turn (`Stop`) while this many of its background subagents and these other
    /// background tasks still run, and this many workspaces it created still work:
    /// `waiting · 2 agents · 1 shell · 1 workspace`, no notice yet.
    case waiting(agents: Int, tasks: BackgroundTaskCounts = BackgroundTaskCounts(), workspaces: Int = 0)
    case done
    case error
    case exited(code: Int32)
    case notFound
    case stopped

    /// Rank used to roll several statuses into one dot: error > needs you > working > waiting > done.
    package var rollupRank: Int {
        switch self {
        case .error, .exited, .notFound: 5
        case .needsYou: 4
        case .working: 3
        case .waiting: 2
        case .done: 1
        case .idle, .stopped: 0
        }
    }

    /// The most important status among `statuses`, `idle` for none.
    package static func rollup(_ statuses: some Sequence<AgentStatus>) -> AgentStatus {
        statuses.max { $0.rollupRank < $1.rollupRank } ?? .idle
    }
}
