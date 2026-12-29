#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

extension CopyProject {
    /// The projects of the main checkout of a folder of several repositories, `root` the folder's own.
    package static func ofMain(_ projects: [(name: String, path: URL)], root: URL?) -> [CopyProject] {
        let root = root.map(PathKey.normalized)
        return projects.map { project in
            CopyProject(
                name: project.name,
                prefix: PathKey.normalized(project.path) == root ? "" : project.name + "/",
                folder: project.path,
                root: project.path
            )
        }
    }

    /// The projects of a workspace of several repositories, in the order of `projects`, its folder's.
    package static func of(_ group: WorkspaceGroup, named projects: [(name: String, path: URL)]) -> [CopyProject] {
        let order = projects.map { PathKey.normalized($0.path) }
        let folder = PathKey.normalized(group.folder)
        let members = group.members.map { member in
            let key = PathKey.normalized(member.project)
            let index = order.firstIndex(of: key)
            let isRoot = PathKey.normalized(member.worktree) == folder
            return (
                index: index ?? order.count,
                project: CopyProject(
                    name: index.map { projects[$0].name } ?? member.project.lastPathComponent,
                    prefix: isRoot ? "" : member.worktree.standardizedFileURL.lastPathComponent + "/",
                    folder: member.worktree,
                    root: member.project,
                    base: member.base
                )
            )
        }
        return members.sorted { $0.index < $1.index }.map(\.project)
    }

    /// `status` of the project's folder without what is in the other projects' folders: a root that tracks a project's
    /// folder sees its worktree as a changed entry of its own.
    package func own(_ status: StatusSnapshot, among projects: [CopyProject]) -> StatusSnapshot {
        guard prefix.isEmpty else { return status }
        var status = status.excluding(nested: projects.map(\.prefix).filter { !$0.isEmpty })
        status.changes = own(status.changes, among: projects) { $0 }
        return status
    }

    package func own<Row>(_ rows: [Row], among projects: [CopyProject], change: (Row) -> FileChange) -> [Row] {
        guard prefix.isEmpty else { return rows }
        let nested = projects.map(\.prefix).filter { !$0.isEmpty }
        return rows.filter { row in !nested.contains { PathKey.isWithin(change(row).path, $0) } }
    }
}
