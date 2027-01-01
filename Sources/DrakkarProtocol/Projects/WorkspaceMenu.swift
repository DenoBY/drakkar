import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the Delete of a workspace takes, as a client without the machine's paths warns of it.
package struct WorkspaceDeleteFacts: Codable, Hashable, Sendable {
    package struct Repository: Codable, Hashable, Sendable {
        package var name: String
        package var branch: String?
        package var target: String
        package var isMerged: Bool
        package var uncommittedFiles: Int
        package var unmergedCommits: Int

        package init(
            name: String,
            branch: String?,
            target: String,
            isMerged: Bool,
            uncommittedFiles: Int,
            unmergedCommits: Int
        ) {
            self.name = name
            self.branch = branch
            self.target = target
            self.isMerged = isMerged
            self.uncommittedFiles = uncommittedFiles
            self.unmergedCommits = unmergedCommits
        }
    }

    package struct Agent: Codable, Hashable, Sendable {
        package var agentID: String
        /// Whether it works or waits for the user: Delete stops it.
        package var isBusy: Bool

        package init(agentID: String, isBusy: Bool) {
            self.agentID = agentID
            self.isBusy = isBusy
        }
    }

    /// The branch that stays unless the user agrees to lose it too.
    package struct UnmergedBranch: Codable, Hashable, Sendable {
        package var name: String
        package var lostCommits: Int
        /// Whether the branches of every repository go with it.
        package var isOfEveryRepository: Bool

        package init(name: String, lostCommits: Int, isOfEveryRepository: Bool) {
            self.name = name
            self.lostCommits = lostCommits
            self.isOfEveryRepository = isOfEveryRepository
        }
    }

    package static let unnamedSetup = ""

    /// Names what is shown: the Delete carries it back.
    package var key: String
    package var name: String
    package var repositories: [Repository]
    package var agents: [Agent]
    /// The setups that run there, which Delete stops, each ``unnamedSetup``: a device hears no command.
    package var setups: [String]
    package var programs: [String]
    /// The worktrees agents made inside it, which go too.
    package var agentWorktrees: Int
    /// The edits of agents' files, which git does not see, that go with it.
    package var agentFileEdits: Int
    package var unsentNotes: Int
    /// Whether the user must agree to lose work: uncommitted files, commits of no branch or edits of agents' files.
    package var losesWork: Bool
    package var unmergedBranch: UnmergedBranch?
    /// Why it cannot be deleted now, a sentence; `nil` when it can.
    package var obstacle: String?

    package init(
        key: String,
        name: String,
        repositories: [Repository],
        agents: [Agent],
        setups: [String],
        programs: [String],
        agentWorktrees: Int,
        agentFileEdits: Int,
        unsentNotes: Int,
        losesWork: Bool,
        unmergedBranch: UnmergedBranch?,
        obstacle: String?
    ) {
        self.key = key
        self.name = name
        self.repositories = repositories
        self.agents = agents
        self.setups = setups
        self.programs = programs
        self.agentWorktrees = agentWorktrees
        self.agentFileEdits = agentFileEdits
        self.unsentNotes = unsentNotes
        self.losesWork = losesWork
        self.unmergedBranch = unmergedBranch
        self.obstacle = obstacle
    }
}

package enum WorkspaceDeleteFactsAnswer: Codable, Hashable, Sendable {
    case facts(WorkspaceDeleteFacts)
    case refused(String)
}

package struct WorkspaceDeleteAgreement: Codable, Hashable, Sendable {
    package var key: String
    package var losesWork: Bool
    package var losesBranch: Bool

    package init(key: String, losesWork: Bool = false, losesBranch: Bool = false) {
        self.key = key
        self.losesWork = losesWork
        self.losesBranch = losesBranch
    }
}

package enum WorkspaceDeleteAnswer: Codable, Hashable, Sendable {
    case deleted(DeletedWorkspace)
    /// Nothing was deleted: there is more to lose than was shown, which `because` tells, or the user did not agree to
    /// all of it.
    case asksAgain(WorkspaceDeleteFacts, because: String?)
    case kept(String)
}

package struct DeletedWorkspace: Codable, Hashable, Sendable {
    /// What `projects.undoDelete` takes.
    package var id: UUID
    package var name: String
    /// How long it can be brought back; `nil` when it cannot.
    package var undoSeconds: Int?
    package var keptBranch: String?
    /// What did not go, a sentence; `nil` when all of it went.
    package var leftover: String?

    package init(id: UUID, name: String, undoSeconds: Int?, keptBranch: String?, leftover: String?) {
        self.id = id
        self.name = name
        self.undoSeconds = undoSeconds
        self.keptBranch = keptBranch
        self.leftover = leftover
    }
}

package enum WorkspaceUndoAnswer: Codable, Hashable, Sendable {
    case restored
    case notRestored([String])
    /// Its time is over, or it is back already.
    case over
}
