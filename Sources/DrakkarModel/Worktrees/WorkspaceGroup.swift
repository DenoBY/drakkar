#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

    /// Returns the names of the workspace's projects in the order of the folder, `$DRAKKAR_PROJECTS`.
    ///
    /// - Parameter folderProjects: Every project of the folder in its order, the root's own first.
    /// - Returns: The names; a project the folder no longer has comes last, in the record's order.
    package func projectNames(in folderProjects: [URL]) -> [String] {
        Self.projectNames(of: members.map(\.project), in: folderProjects)
    }

    /// Returns the names of `projects`, each a project's main checkout, in the order of `folderProjects`;
    /// those not in it come last, in their own order.
    package static func projectNames(of projects: [URL], in folderProjects: [URL]) -> [String] {
        let place = Dictionary(
            folderProjects.enumerated().map { (WorktreeClassifier.directoryPath($1), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let ordered = projects.enumerated().sorted { lhs, rhs in
            let left = place[WorktreeClassifier.directoryPath(lhs.element)] ?? folderProjects.count + lhs.offset
            let right = place[WorktreeClassifier.directoryPath(rhs.element)] ?? folderProjects.count + rhs.offset
            return left < right
        }
        return ordered.map { $0.element.standardizedFileURL.lastPathComponent }
    }

    /// Returns true for the workspace's folder and anything inside it.
    package func contains(_ path: URL) -> Bool {
        WorktreeClassifier.directoryPath(path).hasPrefix(WorktreeClassifier.directoryPath(folder))
    }

    /// Returns what the agent learns when a session starts in the workspace's folder: its projects, each a
    /// repository of its own on the workspace's branch, the projects it reads in place, and how its
    /// subagents' copies come back.
    ///
    /// - Parameters:
    ///   - title: The name the sidebar shows for the workspace, such as `refunds-2`; its folder is told apart.
    ///   - leftOut: The main checkouts of the folder's projects the workspace does not have.
    /// - Returns: The context's lines, joined by newlines.
    package func sessionContext(title: String, leftOut: [URL]) -> String {
        let place = WorkspaceEnvironment.path(of: folder)
        let own = members.map { member in
            let name = member.project.standardizedFileURL.lastPathComponent
            return "\(name) at \(WorkspaceEnvironment.path(of: member.worktree)) (from \(member.base))"
        }
        var lines = [
            "This is workspace \(title) of \(root.standardizedFileURL.lastPathComponent), a folder of several git "
                + "repositories, at \(place). Its projects, each a separate git repository on branch \(branch): "
                + own.joined(separator: ", ") + ". Commit each project's changes in its own folder.",
            "The folder's other files link to the folder of all projects: they are read-only from here.",
        ]
        if !leftOut.isEmpty {
            let paths = leftOut.map {
                "\($0.standardizedFileURL.lastPathComponent) at \(WorkspaceEnvironment.path(of: $0))"
            }
            lines.append(
                "Not in this workspace, read in place and read-only: " + paths.joined(separator: ", ")
                    + ". To change one, add it with the add_workspace_project tool."
            )
        }
        lines.append(
            "A subagent's worktree copy of this workspace holds a copy of every project, each on the copy's own "
                + "branch: merge that branch in each project where it has commits."
        )
        return lines.joined(separator: "\n")
    }

    /// Returns the folder of the subagent's copy of a workspace that `projectCopy`, a project's copy made by
    /// the `worktree-create` hook, is in: the copy itself for the root's own, else the folder holding it.
    ///
    /// - Parameters:
    ///   - projectCopy: One project's copy.
    ///   - project: That project's main checkout, as its marker names it.
    ///   - root: The folder of several repositories.
    /// - Returns: The folder of the workspace's copy.
    package static func copyFolder(of projectCopy: URL, project: URL, root: URL) -> URL {
        guard WorktreeClassifier.directoryPath(project) != WorktreeClassifier.directoryPath(root) else {
            return projectCopy
        }
        return projectCopy.standardizedFileURL.deletingLastPathComponent()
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
