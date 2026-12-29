import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    /// The repositories of a copy of a folder of several: each project of the main checkout, each project's
    /// worktree in a workspace of the folder, or each project's copy in a subagent's copy of one, the root's
    /// own first; empty for any other copy and any other project.
    package func projects(of copy: WorkspaceModel) -> [CopyProject] {
        guard owner == nil, case .multiRepo = repository else { return [] }
        let projects = repository.projects
        let named = projects.map { (name: $0.name, path: $0.path) }
        if copy.isMain {
            let root = projects.first(where: \.isRoot)?.path
            return CopyProject.ofMain(named, root: root)
        }
        if let copy = agentCopies.groupCopy(of: copy) { return Self.projects(of: copy, among: projects) }
        guard let group = groups.workspaceGroup(of: copy) else { return [] }
        return CopyProject.of(group, named: named)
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
        status = project.own(status, among: projects)
        if let group = groups.workspaceGroup(of: copy) {
            let untracked = status.changes.filter { $0.kind == .untracked }.map(\.path)
            let links = await services.worktrees.rootLinks(among: untracked, in: copy.path, root: group.root)
            status.changes.removeAll { $0.kind == .untracked && links.contains($0.path) }
        }
        return status
    }
}
