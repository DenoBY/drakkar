#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A folder opened in Drakkar: one project tab in the title bar.
package struct Project: Sendable, Hashable, Codable, Identifiable {
    package var id: URL { root }
    /// Folder of the main checkout.
    package var root: URL
    /// Name shown in the project tab and on Welcome.
    package var name: String
    /// Welcome group the project belongs to, `nil` for ungrouped.
    package var group: String?
    /// When the user last opened it, `nil` when not known.
    package var lastOpened: Date?

    package init(root: URL, name: String? = nil, group: String? = nil, lastOpened: Date? = nil) {
        self.root = root
        self.name = name ?? root.lastPathComponent
        self.group = group
        self.lastOpened = lastOpened
    }
}

extension Sequence<Project> {
    /// The projects, the last opened first; those opened at one moment or not known to keep their order,
    /// the not known ones last.
    package var lastOpenedFirst: [Project] {
        enumerated()
            .sorted { left, right in
                let leftDate = left.element.lastOpened ?? .distantPast
                let rightDate = right.element.lastOpened ?? .distantPast
                return leftDate == rightDate ? left.offset < right.offset : leftDate > rightDate
            }
            .map(\.element)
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

/// Program running in a pane: a coding agent or a plain shell.
package enum AgentKind: String, Sendable, Hashable, Codable, CaseIterable {
    case claude
    case shell

    /// The coding agents Drakkar can run, in the order its interface offers them.
    package static let agents = allCases.filter(\.isAgent)

    /// The agent a new tab or workspace starts when nothing chose another.
    package static let defaultAgent = AgentKind.claude

    /// Whether it is a coding agent, with a session, a status and hooks, rather than a shell.
    package var isAgent: Bool {
        switch self {
        case .claude: true
        case .shell: false
        }
    }

    /// The name Drakkar's interface gives it: `claude`, `shell`.
    package var name: String { rawValue }

    /// The product's name in sentences, such as `Claude Code`; `shell` for a shell.
    package var productName: String {
        switch self {
        case .claude: "Claude Code"
        case .shell: "shell"
        }
    }

    /// The mark before its name in Drakkar's interface: `✻` for claude, `❯` for a shell.
    package var mark: String {
        switch self {
        case .claude: "✻"
        case .shell: "❯"
        }
    }

    /// The page that tells how to install the agent; `nil` for a shell.
    package var installGuide: URL? {
        switch self {
        case .claude: URL(string: "https://docs.claude.com/en/docs/claude-code/setup")
        case .shell: nil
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
    /// The agent's turn ended at the usage limit of the user's subscription, which starts over at `resetsAt`;
    /// `nil` when the agent's data does not tell when.
    case limit(resetsAt: Date?)
    case error
    case exited(code: Int32)
    case notFound
    case stopped

    /// Rank used to roll several statuses into one dot: error > needs you > working > waiting > limit > done.
    package var rollupRank: Int {
        switch self {
        case .error, .exited, .notFound: 6
        case .needsYou: 5
        case .working: 4
        case .waiting: 3
        case .limit: 2
        case .done: 1
        case .idle, .stopped: 0
        }
    }

    /// True for the red states: error, exited, not found.
    package var isFailure: Bool {
        rollupRank == AgentStatus.error.rollupRank
    }

    /// True at the usage limit, whenever it starts over.
    package var isLimit: Bool {
        if case .limit = self { return true }
        return false
    }

    /// When the usage limit starts over; `nil` for other statuses and a limit with no time.
    package var limitResetsAt: Date? {
        if case .limit(let resetsAt) = self { return resetsAt }
        return nil
    }

    /// The most important status among `statuses`, `idle` for none.
    package static func rollup(_ statuses: some Sequence<AgentStatus>) -> AgentStatus {
        statuses.max { $0.rollupRank < $1.rollupRank } ?? .idle
    }
}
