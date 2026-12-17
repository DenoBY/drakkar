import DrakkarModel

/// What this Mac's window shows of the workspaces of the caller's project, which only it has: the rows of its
/// sidebar with their tabs, strips and Review's marks, and the workspaces it is still creating.
///
/// The engine's answers about a workspace the window shows take these over what it knows itself.
package struct WorkspaceRowsFacts: Codable, Hashable, Sendable {
    /// The main checkout, the workspaces, the agents' copies and the other worktrees, in the order of the sidebar, then
    /// the worktrees of the projects of a folder of several repositories.
    package var rows: [Row]
    /// The workspaces the window is still creating, in the order of the sidebar.
    package var creating: [Creating]
    /// The names, lowercased, the window chose for agents' workspaces it is about to create.
    package var reservedNames: [String]
    /// The branches of the workspaces the window creates, before git has made them.
    package var reservedBranches: [String]

    /// The row of the main checkout or of a worktree.
    package struct Row: Codable, Hashable, Sendable {
        /// Its folder, normalized.
        package var path: String
        /// The second line of the row, such as `needs you · 2 tabs` or `No tab open · click to open`.
        package var note: String
        /// What the agents of its tabs roll up to; `nil` when none of them runs.
        package var agent: AgentStatus?
        /// What the agent its tabs show asks or does, such as the tool it runs.
        package var agentDetail: String?
        package var setup: WorkspaceToolFacts.Setup
        /// The end of the output the Setup failed strip shows.
        package var setupError: String?
        package var fullSetup: WorkspaceToolFacts.FullSetup?
        /// Whether Review marked it merged.
        package var merged: Bool
        /// What the window does to the folder beside which no setup runs; `nil` for neither.
        package var busy: Busy?

        package init(
            path: String,
            note: String,
            agent: AgentStatus?,
            agentDetail: String?,
            setup: WorkspaceToolFacts.Setup,
            setupError: String?,
            fullSetup: WorkspaceToolFacts.FullSetup?,
            merged: Bool,
            busy: Busy? = nil
        ) {
            self.path = path
            self.note = note
            self.agent = agent
            self.agentDetail = agentDetail
            self.setup = setup
            self.setupError = setupError
            self.fullSetup = fullSetup
            self.merged = merged
            self.busy = busy
        }
    }

    /// What the window does to a folder beside which no setup runs.
    package enum Busy: String, Codable, Hashable, Sendable {
        /// It still makes it: files are copied or its first setup runs.
        case creating
        case deleting
    }

    /// A workspace the window is still creating: its files are copied or its setup runs.
    package struct Creating: Codable, Hashable, Sendable {
        /// Its name in Drakkar's tools.
        package var name: String
        package var createdBy: WorkspaceCreator
        /// The files copied into it so far; `nil` before the first count.
        package var copiedFiles: Int?

        package init(name: String, createdBy: WorkspaceCreator, copiedFiles: Int?) {
            self.name = name
            self.createdBy = createdBy
            self.copiedFiles = copiedFiles
        }
    }

    package init(rows: [Row], creating: [Creating], reservedNames: [String] = [], reservedBranches: [String] = []) {
        self.rows = rows
        self.creating = creating
        self.reservedNames = reservedNames
        self.reservedBranches = reservedBranches
    }

    /// The row of the folder at the normalized path `key`; `nil` for one the window does not show.
    package func row(at key: String) -> Row? {
        rows.first { $0.path == key }
    }

    /// Where the row of the folder at the normalized path `key` stands in the sidebar; `nil` for one the window does
    /// not show.
    package func order(of key: String) -> Int? {
        rows.firstIndex { $0.path == key }
    }
}
