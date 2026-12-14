#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A folder opened in Drakkar: one project tab in the title bar.
package struct Project: Sendable, Hashable, Codable, Identifiable {
    package var id: URL { root }
    /// The project's id on every machine, which its places there carry.
    package var projectId: ProjectID
    /// Folder of the main checkout: the project's place on this Mac, or on ``rootHost`` for a project that lives only
    /// on a server.
    package var root: URL
    /// The server ``root`` is on, for a project opened from a server's folder that has no place on this Mac; `nil`
    /// for a project of this Mac.
    package var rootHost: HostID?
    /// Name shown in the project tab and on Welcome.
    package var name: String
    /// Welcome group the project belongs to, `nil` for ungrouped.
    package var group: String?
    /// When the user last opened it, `nil` when not known.
    package var lastOpened: Date?
    /// The project's places on the servers but ``rootHost``, one per machine at most; the place of ``root`` is not
    /// among them.
    package var places: [ProjectPlace]
    /// The machine a workspace of the project was last created on, which New workspace offers when nothing in the
    /// window names one; `nil` before any.
    package var lastWorkspaceHost: HostID?

    /// Creates a project of the folder `root` on this Mac.
    ///
    /// - Parameters:
    ///   - root: Its folder on this Mac.
    ///   - name: Its name; `nil` gives the folder's.
    ///   - group: Its Welcome group.
    ///   - lastOpened: When the user last opened it.
    ///   - projectId: Its id; `nil` gives the one of a project first opened at `root`.
    ///   - places: Its places on the servers.
    ///   - rootHost: The server `root` is on; `nil` for this Mac.
    package init(
        root: URL,
        name: String? = nil,
        group: String? = nil,
        lastOpened: Date? = nil,
        projectId: ProjectID? = nil,
        places: [ProjectPlace] = [],
        rootHost: HostID? = nil
    ) {
        self.projectId = projectId ?? ProjectID(firstOpenedAt: root)
        self.root = root
        self.rootHost = rootHost
        self.name = name ?? root.lastPathComponent
        self.group = group
        self.lastOpened = lastOpened
        self.places = places
    }

    /// Every place of the project: the one at ``root`` first, this Mac's unless the project lives only on servers,
    /// then the servers' in the order they were added.
    ///
    /// - Parameter thisMac: This Mac's host id.
    /// - Returns: The places, the root's first.
    package func allPlaces(thisMac: HostID) -> [ProjectPlace] {
        let first = rootHost ?? thisMac
        return [ProjectPlace(hostId: first, path: root)] + places.filter { $0.hostId != first }
    }

    /// True for a project with no place on this Mac, opened from a server's folder.
    package var livesOnServers: Bool {
        rootHost != nil
    }

    /// The project's place on the machine `hostId`, `nil` when it has none there.
    ///
    /// - Parameters:
    ///   - hostId: The machine.
    ///   - thisMac: This Mac's host id.
    /// - Returns: The place.
    package func place(on hostId: HostID, thisMac: HostID) -> ProjectPlace? {
        allPlaces(thisMac: thisMac).first { $0.hostId == hostId }
    }

    private enum CodingKeys: String, CodingKey {
        case projectId = "id"
        case root, name, group, lastOpened, places, lastWorkspaceHost, rootHost
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(URL.self, forKey: .root)
        name = try container.decode(String.self, forKey: .name)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        lastOpened = try container.decodeIfPresent(Date.self, forKey: .lastOpened)
        projectId = try container.decode(ProjectID.self, forKey: .projectId)
        // A place this Drakkar cannot read loses only itself; a second one on a machine is dropped.
        var seen = Set<HostID>()
        places = (try container.decodeEachIfPresent(ProjectPlace.self, forKey: .places) ?? [])
            .filter { seen.insert($0.hostId).inserted }
        lastWorkspaceHost = try? container.decodeIfPresent(HostID.self, forKey: .lastWorkspaceHost)
        rootHost = try container.decodeIfPresent(HostID.self, forKey: .rootHost)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(projectId, forKey: .projectId)
        try container.encode(root, forKey: .root)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(lastOpened, forKey: .lastOpened)
        if !places.isEmpty { try container.encode(places, forKey: .places) }
        try container.encodeIfPresent(lastWorkspaceHost, forKey: .lastWorkspaceHost)
        try container.encodeIfPresent(rootHost, forKey: .rootHost)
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

    /// Returns whether the program keeps the variable `name` for itself.
    ///
    /// A value of it from elsewhere would change how the program signs in, works or reaches the network. A shell keeps
    /// none.
    package func ownsVariable(_ name: String) -> Bool {
        switch self {
        case .claude: ClaudeHeadlessEnvironment.isOwn(name)
        case .shell: false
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

    /// What a status counts as where several statuses are summed up into one dot or word, from the least important
    /// to the most: error, exited and not found are one failure; stopped is idle.
    package enum Category: Sendable, Hashable, Comparable {
        case idle
        case done
        case limit
        case waiting
        case working
        case needsYou
        case failure

        /// `idle`, `done`, `limit`, `waiting`, `working`, `needs you` or `error`.
        package var word: String {
            switch self {
            case .idle: "idle"
            case .done: "done"
            case .limit: "limit"
            case .waiting: "waiting"
            case .working: "working"
            case .needsYou: "needs you"
            case .failure: "error"
            }
        }
    }

    package var category: Category {
        switch self {
        case .idle, .stopped: .idle
        case .working: .working
        case .needsYou: .needsYou
        case .waiting: .waiting
        case .done: .done
        case .limit: .limit
        case .error, .exited, .notFound: .failure
        }
    }

    /// True for the red states: error, exited, not found.
    package var isFailure: Bool {
        category == .failure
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

    /// The status of the most important category among `statuses`, `idle` for none.
    package static func rollup(_ statuses: some Sequence<AgentStatus>) -> AgentStatus {
        statuses.max { $0.category < $1.category } ?? .idle
    }
}
