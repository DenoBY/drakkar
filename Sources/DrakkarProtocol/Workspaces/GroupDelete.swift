import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A Delete of a workspace of several repositories: every project's worktree by the rules of its own repository, then
/// the folder, into one trash batch.
package struct GroupDeleteRequest: Codable, Hashable, Sendable {
    /// The workspace's record, as the host keeps it.
    package var group: UUID
    /// The pane of the agent that asks; empty for the user.
    package var caller: String
    /// What only the client knows of the workspace and its projects.
    package var told: GroupDeleteTold
    /// The folder of a subagent's copy of the workspace, which the Delete takes in its place; `nil` for the workspace.
    ///
    /// The copy of every project in it goes, each measured against the worktree it was made from, and the record
    /// stays. Only the user deletes a copy.
    package var copy: URL?

    package init(group: UUID, caller: String, told: GroupDeleteTold, copy: URL? = nil) {
        self.group = group
        self.caller = caller
        self.told = told
        self.copy = copy
    }
}

/// What the client that asks for the Delete of a workspace of several repositories knows and the host does not.
package struct GroupDeleteTold: Codable, Hashable, Sendable {
    /// The workspace's name in notices: `login-form`.
    package var name: String
    /// What Settings say of the branches of a deleted workspace.
    package var branchChoice: BranchChoice
    /// The tokens of the client's agents: a process outside its tabs that carries one was left behind by one of them.
    package var agentTokens: [String]
    /// True when the folder of several repositories is a repository itself: its folder holds no files of its own
    /// then.
    package var rootIsRepository: Bool
    /// The projects of the folder of several repositories, which its links to the root's files leave out.
    package var rootProjects: [URL]
    /// The folder's teardown command and approvals, which links its files again when the folder stays.
    package var rootPreferences: ProjectPreferences
    /// What the client knows of each project's worktree, by project.
    package var members: [Member]

    /// What the client knows of one project's worktree.
    package struct Member: Codable, Hashable, Sendable {
        /// Root of the project's main checkout.
        package var project: URL
        /// Where the project's workspaces live; `nil` for the one the host knows.
        package var layout: WorktreeLayout?
        /// The project's teardown command and approvals.
        package var preferences: ProjectPreferences
        /// A tip of its branch known to be in its base, such as one a squash took; `nil` for none.
        package var mergedTip: String?
        /// The worktree's name in Drakkar's tools, kept with its teardown in the run log; `nil` for none.
        package var toolName: String?
        /// The first line of each setup the client runs in the project's workspaces, by normalized path.
        package var runningSetups: [String: String]
        /// Normalized paths of the project's workspaces whose full setup the client runs.
        package var runningFullSetups: [String]
        /// Normalized paths of the folders the client's tabs of the project are open in.
        package var tabFolders: [String]

        package init(
            project: URL,
            layout: WorktreeLayout?,
            preferences: ProjectPreferences,
            mergedTip: String? = nil,
            toolName: String? = nil,
            runningSetups: [String: String] = [:],
            runningFullSetups: [String] = [],
            tabFolders: [String] = []
        ) {
            self.project = project
            self.layout = layout
            self.preferences = preferences
            self.mergedTip = mergedTip
            self.toolName = toolName
            self.runningSetups = runningSetups
            self.runningFullSetups = runningFullSetups
            self.tabFolders = tabFolders
        }
    }

    package init(
        name: String,
        branchChoice: BranchChoice,
        agentTokens: [String] = [],
        rootIsRepository: Bool,
        rootProjects: [URL],
        rootPreferences: ProjectPreferences,
        members: [Member]
    ) {
        self.name = name
        self.branchChoice = branchChoice
        self.agentTokens = agentTokens
        self.rootIsRepository = rootIsRepository
        self.rootProjects = rootProjects
        self.rootPreferences = rootPreferences
        self.members = members
    }

    /// What the client knows of the worktree of the project at `project`, `nil` when it told nothing.
    package func member(of project: URL) -> Member? {
        let key = PathKey.normalized(project)
        return members.first { PathKey.normalized($0.project) == key }
    }
}

/// What the Delete dialog of a workspace of several repositories shows, as the host read it for
/// `workspace.groupDelete.facts`: the window adds the agents of its tabs.
package struct GroupDeleteDialogFacts: Codable, Hashable, Sendable {
    package var read: GroupRemovalRead
    /// The workspace's record the host read it for.
    package var group: WorkspaceGroup
    /// What Delete does unless the user picks otherwise: the branches as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// Names what was read (``key(of:)``): the confirmed Delete carries it with what the dialog showed.
    package var key: String

    package init(read: GroupRemovalRead, group: WorkspaceGroup, defaultChoice: RemovalChoice) {
        self.read = read
        self.group = group
        self.defaultChoice = defaultChoice
        // One that does not encode matches none: ``key(of:)`` gives none for it.
        key = Self.key(of: read) ?? ""
    }

    /// The key of what a dialog shows: the digest of what the Delete read; `nil` when it does not encode.
    package static func key(of read: GroupRemovalRead) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(read) else { return nil }
        return SHA256Digest.hex(of: data)
    }
}

/// The answer to `workspace.groupDelete.facts`.
package enum GroupDeleteFactsAnswer: Codable, Hashable, Sendable {
    case facts(GroupDeleteDialogFacts)
    /// The host could not read what the Delete takes, for this reason.
    case refused(DeleteRefusal)
}

/// What the user, or the client for an agent, agreed to of a workspace of several repositories: the Delete runs only
/// while every project is no riskier than what was shown.
package struct GroupDeleteConfirmation: Codable, Hashable, Sendable {
    /// The key of the facts shown (``GroupDeleteDialogFacts/key``).
    package var key: String
    /// What was shown.
    package var read: GroupRemovalRead
    /// What the user confirmed and what happens to the branches; it applies to every project.
    package var choice: RemovalChoice

    package init(key: String, read: GroupRemovalRead, choice: RemovalChoice) {
        self.key = key
        self.read = read
        self.choice = choice
    }
}

/// The params of `workspace.groupDelete`.
package struct GroupDeleteParams: Codable, Hashable, Sendable {
    package var request: GroupDeleteRequest
    /// Names this Delete in the ask before its folders go (``DeleteRetiring/delete``).
    package var id: UUID
    /// How long the client offers Undo, in seconds, no longer than the host's own; `nil` for the host's.
    package var undoSeconds: Double?
    /// What the user agreed to; `nil` for an agent's Delete, which asks no one and refuses what the dialog would ask
    /// about.
    package var confirmed: GroupDeleteConfirmation?

    package init(
        request: GroupDeleteRequest,
        id: UUID,
        undoSeconds: Double? = nil,
        confirmed: GroupDeleteConfirmation? = nil
    ) {
        self.request = request
        self.id = id
        self.undoSeconds = undoSeconds
        self.confirmed = confirmed
    }
}

/// What a Delete of a workspace of several repositories removed: each project's worktree in order, then the folder.
package struct GroupRemoval: Codable, Hashable, Sendable {
    /// The trash batch every project's folders went to: one Undo brings the whole workspace back.
    package var batch: UUID
    /// What each project's removal did, the root's own last when it ran.
    package var parts: [Part]
    /// What became of the folder once the projects' removals ran.
    package var folder: Folder
    /// The workspace's record as the host keeps it now; `nil` once it is forgotten.
    package var group: WorkspaceGroup?
    /// Every project the Delete read, the root's own last, whether its removal ran or not.
    package var projects: [URL]
    /// Files in the folder of a root without git that no project holds: they stay, and keep the folder.
    package var keptFiles: [String]

    /// One project's removal.
    package struct Part: Codable, Hashable, Sendable {
        package var projectRoot: URL
        /// The branch its work was measured against.
        package var base: String
        package var result: RemovalResult
        /// True for the root's own worktree, the folder itself.
        package var isRoot: Bool

        package init(projectRoot: URL, base: String, result: RemovalResult, isRoot: Bool) {
            self.projectRoot = projectRoot
            self.base = base
            self.result = result
            self.isRoot = isRoot
        }

        /// The repository's folder name, such as `frontend`.
        package var repository: String { projectRoot.standardizedFileURL.lastPathComponent }
    }

    /// What became of the folder.
    package enum Folder: Codable, Hashable, Sendable {
        /// A project stayed: the folder was not touched.
        case kept
        /// The links to the root's files could not go, for this reason: the folder stays.
        case notUnlinked(String)
        /// Without git in the root: whether the folder went once nothing else was left in it.
        case emptied(gone: Bool)
        /// Without git in the root: Drakkar's own files there or the folder could not go, for this reason.
        case failed(String)
        /// The root's own worktree went by its plan, the last of ``GroupRemoval/parts``: the folder went with it unless
        /// that removal stopped.
        case root
    }

    package init(
        batch: UUID,
        parts: [Part],
        folder: Folder,
        group: WorkspaceGroup?,
        projects: [URL] = [],
        keptFiles: [String] = []
    ) {
        self.batch = batch
        self.parts = parts
        self.folder = folder
        self.group = group
        self.projects = projects
        self.keptFiles = keptFiles
    }

    /// True when the folder stays: a project stayed, or the folder could not go.
    package var folderStays: Bool {
        switch folder {
        case .kept, .notUnlinked, .failed: true
        case .emptied(let gone): !gone
        case .root: parts.last?.result.failedToRemove ?? true
        }
    }

    /// Every removal's steps and trashed folders as one result, as a client that knows no workspaces of several
    /// repositories reads it.
    package var combined: RemovalResult {
        var result = RemovalResult()
        for part in parts {
            result.steps += part.result.steps
            result.skipped += part.result.skipped
            result.trashed += part.result.trashed
        }
        return result
    }
}

/// The answer to `workspace.groupDelete`.
package struct GroupDeleteDone: Codable, Hashable, Sendable {
    /// What the Delete did.
    package enum Outcome: Codable, Hashable, Sendable {
        /// The removals ran: what each did and what became of the folder.
        case removed(GroupRemoval)
        /// The caller's own workspace: it goes once the caller's turn is over.
        case deferred
        /// Nothing went, for this reason.
        case kept(DeleteRefusal)
    }

    package var outcome: Outcome
    /// The branch that stays in every project, as Settings say; `nil` when it goes, or the Delete ended before it
    /// read it.
    package var keptBranch: String?
    /// What a confirmed Delete waits for the user to see: what the host reads now, nothing ran.
    package var approval: GroupDeleteApproval?

    package init(outcome: Outcome, keptBranch: String? = nil, approval: GroupDeleteApproval? = nil) {
        self.outcome = outcome
        self.keptBranch = keptBranch
        self.approval = approval
    }
}

/// What got riskier since a confirmed Delete of a workspace of several repositories was shown: nothing ran.
package struct GroupDeleteApproval: Codable, Hashable, Sendable {
    /// What the host reads now.
    package var facts: GroupDeleteDialogFacts
    /// What got riskier.
    package var change: String

    package init(facts: GroupDeleteDialogFacts, change: String) {
        self.facts = facts
        self.change = change
    }
}

extension AgentGroupDelete {
    /// Takes what the removal did: every project gone, or those that went apart from those that stay with the folder,
    /// for `reason`.
    package mutating func take(_ removal: GroupRemoval, stays reason: @autoclosure () -> String) {
        let names = removal.projects.map { $0.standardizedFileURL.lastPathComponent }
        guard let rest = removal.group else {
            deleted = names
            outcome = .deleted
            return
        }
        let stayed = Set(rest.members.map { PathKey.normalized($0.project) })
        kept = removal.projects.filter { stayed.contains(PathKey.normalized($0)) }
            .map { $0.standardizedFileURL.lastPathComponent }
        deleted = names.filter { !kept.contains($0) }
        outcome = deleted.isEmpty ? .refused(reason()) : .partly(reason())
    }
}
