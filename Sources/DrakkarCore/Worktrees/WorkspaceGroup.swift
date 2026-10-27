import Foundation

/// A workspace of a folder of several repositories: one folder, one branch, a worktree of each project
/// the task needs.
///
/// The folder is `<location>/<root key>/<name>/`. A root that is a repository itself has its worktree
/// there; every other project's worktree is `<folder>/<project folder name>`. The projects left out are
/// read from the root, not copied.
package struct WorkspaceGroup: Sendable, Hashable, Codable, Identifiable {
    /// The worktree of one project in the workspace.
    package struct Member: Sendable, Hashable, Codable {
        /// Main checkout of the project: the root itself or a repository on its first level.
        package var project: URL
        package var worktree: URL
        /// The ref the member's branch was made from; its Review and PR compare against it.
        package var base: String

        package init(project: URL, worktree: URL, base: String) {
            self.project = project
            self.worktree = worktree
            self.base = base
        }
    }

    package var id: UUID
    /// The `ws-N` or typed name, which is also the folder's name.
    package var name: String
    /// Branch checked out in every member.
    package var branch: String
    /// The folder of several repositories the workspace belongs to.
    package var root: URL
    /// The workspace's folder, where its agent runs.
    package var folder: URL
    /// The projects in the workspace, in the order they were added; the root's own worktree first when
    /// the root is a repository.
    package var members: [Member]
    /// The workspace this one was made from, `nil` for the root's own checkouts.
    package var parent: URL?
    /// What the workspace was made to do.
    package var task: String?
    /// Who asked for it.
    package var createdBy: WorkspaceCreator

    package init(
        id: UUID = UUID(),
        name: String,
        branch: String,
        root: URL,
        folder: URL,
        members: [Member],
        parent: URL? = nil,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.root = root
        self.folder = folder
        self.members = members
        self.parent = parent
        self.task = task
        self.createdBy = createdBy
    }

    /// Returns the member whose worktree is `worktree`, `nil` when the folder is not one.
    package func member(at worktree: URL) -> Member? {
        let key = WorktreeClassifier.directoryPath(worktree)
        return members.first { WorktreeClassifier.directoryPath($0.worktree) == key }
    }

    /// Returns the member of the project at `project`, `nil` when the project is not in the workspace.
    package func member(of project: URL) -> Member? {
        let key = WorktreeClassifier.directoryPath(project)
        return members.first { WorktreeClassifier.directoryPath($0.project) == key }
    }

    /// Returns true for the workspace's folder and anything inside it.
    package func contains(_ path: URL) -> Bool {
        WorktreeClassifier.directoryPath(path).hasPrefix(WorktreeClassifier.directoryPath(folder))
    }

    /// Returns where the worktree of the project at `project` goes: the folder itself for the root, else
    /// `<folder>/<project folder name>`.
    package static func memberFolder(of project: URL, root: URL, in folder: URL) -> URL {
        guard WorktreeClassifier.directoryPath(project) != WorktreeClassifier.directoryPath(root) else {
            return folder
        }
        return folder.appending(path: project.standardizedFileURL.lastPathComponent, directoryHint: .isDirectory)
    }
}
