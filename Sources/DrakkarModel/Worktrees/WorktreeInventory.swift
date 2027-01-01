#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The worktrees of one repository, classified, with what lies inside what.
package struct Inventory: Sendable, Hashable, Codable {
    /// Every worktree, the main checkout first; paths have symlinks resolved and end with `/`.
    package var entries: [ClassifiedWorktree]
    /// Paths of the worktrees nested in a worktree, relative to it, keyed by its path.
    ///
    /// Only worktrees that hold others have an entry. An agent's own copies may live in the main checkout
    /// whichever workspace they belong to, so the main checkout's status and file tree exclude them.
    package var nestedByCopy: [URL: [String]]
    /// The gitdir (`.git/worktrees/<id>/`) of each linked worktree, keyed by its path.
    package var gitdirs: [URL: URL]
    /// When each linked worktree was added, by the creation date of its gitdir, keyed by its path.
    package var madeAt: [URL: Date]

    package init(
        entries: [ClassifiedWorktree],
        nestedByCopy: [URL: [String]] = [:],
        gitdirs: [URL: URL] = [:],
        madeAt: [URL: Date] = [:]
    ) {
        self.entries = entries
        self.nestedByCopy = nestedByCopy
        self.gitdirs = gitdirs
        self.madeAt = madeAt
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decodeEach(ClassifiedWorktree.self, forKey: .entries)
        nestedByCopy = try container.decode([URL: [String]].self, forKey: .nestedByCopy)
        gitdirs = try container.decode([URL: URL].self, forKey: .gitdirs)
        madeAt = try container.decode([URL: Date].self, forKey: .madeAt)
    }
}

/// Lists and classifies the worktrees of a repository on its machine, and forgets one whose folder is gone.
package protocol WorktreeInventory: Sendable {
    /// Returns the classified worktrees of the repository.
    ///
    /// - Parameters:
    ///   - repository: Any worktree of the repository.
    ///   - inRepositoryFolder: The folder inside the repository with in-repository workspaces.
    ///   - drakkarRoot: The workspace root, `nil` while workspaces live in the repository.
    /// - Returns: The worktrees with their kinds, parents, nesting and gitdirs.
    /// - Throws: `GitError` when git cannot list the worktrees or find the common dir; when the machine cannot be
    ///   asked, its error.
    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory

    /// Returns the workspaces of a project laid out as `layout`, as its machine lists them: a host follows the
    /// project from then on and tells when they change.
    ///
    /// - Throws: As ``inventory(of:inRepositoryFolder:drakkarRoot:)``.
    func workspaces(of project: URL, layout: WorktreeLayout) async throws -> Inventory

    /// Lets go of a project ``workspaces(of:layout:)`` listed, as when it closed: its machine stops following it.
    func unfollow(_ project: URL) async

    /// Deletes git's entry of a worktree whose folder is gone, given the entry's gitdir
    /// (`<common dir>/worktrees/<id>/`).
    ///
    /// The "Forget" action for a missing worktree: unlike `git worktree prune`, it drops one entry, locked or not,
    /// and leaves every other alone.
    ///
    /// - Throws: ``WorktreeEntryError``; nothing is deleted unless the entry's `gitdir` file names a path that does
    ///   not exist. When the machine cannot be asked, its error: nothing is deleted then either.
    func forgetEntry(gitdir: URL) async throws
}

/// Why a worktree entry was not dropped.
package enum WorktreeEntryError: Error, Sendable, Hashable, Codable {
    /// The id is not one folder name, so it could point outside `<common dir>/worktrees`.
    case invalidID(String)
    case entryNotFound(id: String)
    /// The entry has no readable `gitdir` file, so whether its worktree exists is unknown.
    case unreadableGitdir(id: String)
    /// The worktree the entry points to is still there; `git worktree remove` is the way to go.
    case worktreeExists(path: String)
    case removeFailed(path: String, reason: String)
}

extension WorktreeEntryError: UserFacingError {
    package var sentence: String {
        switch self {
        case .invalidID(let id): "\(id) is not the name of a worktree entry."
        case .entryNotFound(let id): "git has no worktree entry \(id)."
        case .unreadableGitdir(let id): "The worktree entry \(id) does not say where its folder is."
        case .worktreeExists(let path): "\(path) is still there: remove the worktree instead."
        case .removeFailed(let path, let reason): "\(path) could not be removed: \(reason)"
        }
    }
}

/// What an agent's adapter reads about the process behind a lock it wrote and the copies it makes: the
/// worktree inventory and occupancy ask it by ``AgentLock/agent``.
package protocol AgentCopyProbe: Sendable {
    /// Returns whether the process that took `lock` still runs.
    ///
    /// - Parameter lock: A lock the agent wrote.
    /// - Returns: False only when the holder is surely gone; true when it cannot be told.
    func isHolderAlive(_ lock: AgentLock) async -> Bool

    /// Returns the working folder of the live process that holds `lock`, which tells the worktree the copy
    /// was made for; `nil` when the holder is gone or did not say.
    func holderFolder(of lock: AgentLock) -> URL?

    /// Returns the commit the agent made a copy from, read from the copy's gitdir; `nil` when it wrote none.
    func copyBase(gitdir: URL) -> String?
}

extension WorktreeInventory {
    /// The project's worktrees read as ``inventory(of:inRepositoryFolder:drakkarRoot:)`` reads them, for an inventory
    /// that follows nothing.
    package func workspaces(of project: URL, layout: WorktreeLayout) async throws -> Inventory {
        try await inventory(of: project, inRepositoryFolder: layout.inRepositoryFolder, drakkarRoot: layout.root)
    }

    /// An inventory that follows nothing has nothing to let go of.
    package func unfollow(_ project: URL) async {}
}
