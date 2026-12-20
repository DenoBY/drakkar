import DrakkarModel
import DrakkarServices
import Foundation

/// One repository of a copy of a folder of several repositories: a project in the folder's main checkout,
/// or its worktree in one of the folder's workspaces.
///
/// Review and Commit name the copy's files from the copy's folder, `web/src/a.ts`: the same path in two
/// projects is two files, and git runs in ``folder`` with the path behind ``prefix``.
package struct CopyProject: Sendable, Hashable {
    /// The project's name, its folder's: `web`.
    package var name: String
    /// Where its files' paths start in the copy: `web/`, empty for the root's own repository.
    package var prefix: String
    /// The project's folder in the copy, where its git runs.
    package var folder: URL
    /// The project's main checkout: its branches, origin and main branch are read there.
    package var root: URL
    /// The ref a workspace's worktree of the project was made from; `nil` in the main checkout.
    package var base: String?

    package init(name: String, prefix: String, folder: URL, root: URL, base: String? = nil) {
        self.name = name
        self.prefix = prefix
        self.folder = folder
        self.root = root
        self.base = base
    }

    /// Returns the path of a file of the copy inside the project: `src/a.ts` for `web/src/a.ts`.
    package func path(of path: String) -> String {
        String(path.dropFirst(prefix.count))
    }

    /// Returns a change git told in the project with its paths from the copy's folder.
    package func prefixed(_ change: FileChange) -> FileChange {
        guard !prefix.isEmpty else { return change }
        var change = change
        change.path = prefix + change.path
        change.oldPath = change.oldPath.map { prefix + $0 }
        return change
    }

    /// Returns the project of `projects` a file of the copy is in: the one whose folder holds it, else the
    /// root's own; `nil` when no project holds it.
    package static func project(of path: String, in projects: [CopyProject]) -> CopyProject? {
        projects.first { !$0.prefix.isEmpty && path.hasPrefix($0.prefix) } ?? projects.first { $0.prefix.isEmpty }
    }

    /// Splits files of the copy by the project that holds each, in the order of `projects`; files no project
    /// holds are left out.
    ///
    /// - Returns: Each project with files, with their paths inside it.
    package static func split(_ paths: [String], in projects: [CopyProject]) -> [(
        project: CopyProject, paths: [String]
    )] {
        var byPrefix: [String: [String]] = [:]
        for path in paths {
            guard let project = project(of: path, in: projects) else { continue }
            byPrefix[project.prefix, default: []].append(project.path(of: path))
        }
        return projects.compactMap { project in byPrefix[project.prefix].map { (project, $0) } }
    }
}

extension ProjectStore {
    /// The repositories of a copy of a folder of several: each project of the main checkout, each project's
    /// worktree in a workspace of the folder, or each project's copy in a subagent's copy of one, the root's
    /// own first; empty for any other copy and any other project.
    package func projects(of copy: WorkspaceModel) -> [CopyProject] {
        guard owner == nil, case .multiRepo = repository else { return [] }
        let projects = repository.projects
        if copy.isMain {
            return projects.map { project in
                CopyProject(
                    name: project.name,
                    prefix: project.isRoot ? "" : project.name + "/",
                    folder: project.path,
                    root: project.path
                )
            }
        }
        if let copy = agentCopies.groupCopy(of: copy) { return Self.projects(of: copy, among: projects) }
        guard let group = groups.workspaceGroup(of: copy) else { return [] }
        let order = projects.map { PathKey.normalized($0.path) }
        let folder = PathKey.normalized(group.folder)
        let members = group.members.map { member in
            let key = PathKey.normalized(member.project)
            let isRoot = PathKey.normalized(member.worktree) == folder
            let name = projects.first { PathKey.normalized($0.path) == key }?.name ?? member.project.lastPathComponent
            return (
                index: order.firstIndex(of: key) ?? order.count,
                project: CopyProject(
                    name: name,
                    prefix: isRoot ? "" : member.worktree.standardizedFileURL.lastPathComponent + "/",
                    folder: member.worktree,
                    root: member.project,
                    base: member.base
                )
            )
        }
        return members.sorted { $0.index < $1.index }.map(\.project)
    }

    /// The repositories of a subagent's copy of a workspace of several: each project's copy in the copy's
    /// folder, the root's own first, each from the workspace's branch.
    private static func projects(of copy: GroupCopy, among projects: [RootProject]) -> [CopyProject] {
        let order = projects.map { PathKey.normalized($0.path) }
        let folder = PathKey.normalized(copy.folder)
        let parts = copy.parts.map { part in
            let root = part.store.model.project.root
            let key = PathKey.normalized(root)
            let isRoot = PathKey.normalized(part.copy.path) == folder
            return (
                index: order.firstIndex(of: key) ?? order.count,
                project: CopyProject(
                    name: projects.first { PathKey.normalized($0.path) == key }?.name ?? root.lastPathComponent,
                    prefix: isRoot ? "" : part.copy.path.standardizedFileURL.lastPathComponent + "/",
                    folder: part.copy.path,
                    root: root,
                    base: copy.group.branch
                )
            )
        }
        return parts.sorted { $0.index < $1.index }.map(\.project)
    }

    /// The store that reads the repository of `project`: the folder's own for the root, its member for the
    /// others; `nil` while that member is not made.
    package func store(of project: CopyProject) -> ProjectStore? {
        let key = PathKey.normalized(project.root)
        return rootRepositories.first { PathKey.normalized($0.project.path) == key }?.store
    }

    /// Reads git's status of one project of `copy`; the root's own leaves out the other projects' folders
    /// and the links a workspace keeps to the root's files, which are no one's work.
    ///
    /// - Parameters:
    ///   - project: One of ``projects(of:)``.
    ///   - copy: The copy the project is in.
    ///   - projects: Every project of the copy.
    /// - Returns: The status, its paths inside the project.
    /// - Throws: When git cannot read the project's folder.
    func status(of project: CopyProject, in copy: WorkspaceModel, among projects: [CopyProject]) async throws
        -> StatusSnapshot
    {
        var status = try await services.git.status(in: project.folder)
        guard project.prefix.isEmpty else { return status }
        let nested = projects.map(\.prefix).filter { !$0.isEmpty }
        status = status.excluding(nested: nested)
        // A root that tracks a project's folder sees its worktree as a changed entry of its own.
        status.changes.removeAll { change in nested.contains { PathKey.isWithin(change.path, $0) } }
        if let group = groups.workspaceGroup(of: copy) {
            let untracked = status.changes.filter { $0.kind == .untracked }.map(\.path)
            let links = await services.worktrees.rootLinks(among: untracked, in: copy.path, root: group.root)
            status.changes.removeAll { $0.kind == .untracked && links.contains($0.path) }
        }
        return status
    }
}
