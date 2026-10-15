import Foundation

/// One workspace across several repositories: a worktree in each, on one branch, for one task.
///
/// One `claude` runs in the primary member's worktree and reaches the others through `--add-dir`.
package struct WorkspaceLink: Sendable, Hashable, Codable, Identifiable {
    /// The worktree of one repository in the link.
    package struct Member: Sendable, Hashable, Codable {
        /// Main checkout of the member's project.
        package var projectRoot: URL
        package var worktree: URL
        /// The ref the member's branch was made from; its Review and PR compare against it.
        package var base: String

        package init(projectRoot: URL, worktree: URL, base: String) {
            self.projectRoot = projectRoot
            self.worktree = worktree
            self.base = base
        }
    }

    package var id: UUID
    /// The `ws-N` name the members share; also their folder `links/<name>`.
    package var name: String
    /// Branch checked out in every member.
    package var branch: String
    /// Project root of the member whose worktree `claude` starts in.
    package var primary: URL
    /// Every member, the primary one included.
    package var members: [Member]
    /// Ids of the Claude sessions that ran in the link.
    package var sessions: [String]

    package init(
        id: UUID = UUID(),
        name: String,
        branch: String,
        primary: URL,
        members: [Member],
        sessions: [String] = []
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.primary = primary
        self.members = members
        self.sessions = sessions
    }

    /// Returns the member whose worktree is `worktree`, `nil` when the folder is not in the link.
    package func member(at worktree: URL) -> Member? {
        let key = WorktreeClassifier.directoryPath(worktree)
        return members.first { WorktreeClassifier.directoryPath($0.worktree) == key }
    }

    /// Returns the members whose worktree is not `worktree`, in link order.
    package func others(than worktree: URL) -> [Member] {
        let key = WorktreeClassifier.directoryPath(worktree)
        return members.filter { WorktreeClassifier.directoryPath($0.worktree) != key }
    }

    /// Returns the variables a pane in `worktree` gets: the link's name and number, and the other members.
    package func environment(at worktree: URL) -> [String: String] {
        WorkspaceEnvironment.variables(name: name, linked: others(than: worktree))
    }

    /// Returns what Claude learns when a session starts in `worktree`: the other members of the task.
    ///
    /// `--add-dir` gives Claude the folders and their `CLAUDE.md`, not the fact that each is its own
    /// repository on the link's branch, so this says it.
    ///
    /// - Parameters:
    ///   - worktree: The member the session runs in.
    ///   - changedFiles: Uncommitted files by member worktree; a member without a count is told without one.
    /// - Returns: The text, `nil` when no other member is in the link.
    package func sessionContext(at worktree: URL, changedFiles: [URL: Int]) -> String? {
        let others = others(than: worktree)
        guard !others.isEmpty else { return nil }
        let lines = others.map { member in
            var facts = [
                "repository \(member.projectRoot.standardizedFileURL.lastPathComponent)",
                "branch \(branch)",
            ]
            if let count = changedFiles[member.worktree] {
                facts.append(count == 1 ? "1 file changed" : "\(count) files changed")
            }
            return "Also part of this task: \(WorkspaceEnvironment.path(of: member.worktree))"
                + " (\(facts.joined(separator: ", "))). It is a separate git repository: commit its changes there."
        }
        return (["This is a linked workspace \(name)."] + lines).joined(separator: "\n")
    }

    /// Checks that every member's worktree is still a worktree of its repository.
    ///
    /// The branch is not compared: Push renames `ws-N` before the link learns the new name.
    ///
    /// - Parameter worktrees: `git worktree list` of each member's project, keyed by project root;
    ///   a project without a list counts as having lost its member. Paths are compared standardized,
    ///   so pass them resolved the same way as the link's.
    /// - Returns: `.linked`, or `.unlinked` with the worktrees of the missing members.
    package func state(worktrees: [URL: [Worktree]]) -> LinkState {
        let lists = Dictionary(
            worktrees.map { (WorktreeClassifier.directoryPath($0.key), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let missing = members.filter { member in
            let path = WorktreeClassifier.directoryPath(member.worktree)
            let listed = lists[WorktreeClassifier.directoryPath(member.projectRoot)] ?? []
            return !listed.contains { !$0.isPrunable && WorktreeClassifier.directoryPath($0.path) == path }
        }
        return missing.isEmpty ? .linked : .unlinked(missing: missing.map(\.worktree))
    }
}

/// Whether all worktrees of a linked workspace are in place.
package enum LinkState: Sendable, Hashable {
    case linked
    /// Some members' worktrees are gone or git no longer lists them.
    case unlinked(missing: [URL])
}
