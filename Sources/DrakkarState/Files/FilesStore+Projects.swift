import DrakkarModel
import DrakkarServices
import Foundation

/// A repository inside a copy: the copy's own, or a project of a folder of several.
struct CopyRepository: Sendable, Hashable {
    var folder: URL
    /// Where its paths start in the copy: `web/`, empty for the copy's own repository.
    var prefix: String
}

/// Where a file of a copy stands in git: the repository that holds it and its path there.
struct RepositoryPlace: Sendable, Hashable {
    var repository: CopyRepository
    /// The file's path in the repository.
    var path: String
}

/// The copies of a folder of several repositories: each project is listed, coloured and searched by its
/// own git, its paths behind the project's folder; the root's files outside them are read from disk.
extension FilesStore {
    /// The repositories of a copy: its own when it is one, then, in the main checkout of a folder of several,
    /// each project in it, and in a workspace of one each project's worktree; empty for a plain folder.
    func repositories(of copy: URL) -> [CopyRepository] {
        guard let project else { return [] }
        let key = PathKey.normalized(copy)
        if let group = project.workspaceGroups.first(where: { PathKey.normalized($0.folder) == key }) {
            return group.members.map { member in
                let name = member.worktree.standardizedFileURL.lastPathComponent
                return PathKey.normalized(member.worktree) == key
                    ? CopyRepository(folder: copy, prefix: "")
                    : CopyRepository(
                        folder: copy.appending(path: name, directoryHint: .isDirectory),
                        prefix: name + "/"
                    )
            }
            .sorted { $0.prefix < $1.prefix }
        }
        let projects = project.model.repository.projects
        guard !projects.isEmpty, copy == project.model.main.path else {
            return project.model.repository.isGit ? [CopyRepository(folder: copy, prefix: "")] : []
        }
        return projects.map { project in
            project.isRoot
                ? CopyRepository(folder: copy, prefix: "")
                : CopyRepository(
                    folder: copy.appending(path: project.name, directoryHint: .isDirectory),
                    prefix: project.name + "/"
                )
        }
    }

    /// Where the repositories nested in `copy` start (`web/`): excluded folders count from each of them as
    /// from the copy's root.
    package func nestedRoots(of copy: URL) -> [String] {
        repositories(of: copy).map(\.prefix).filter { !$0.isEmpty }
    }

    /// The project of a workspace of several that `place` is in; `nil` for a copy that is no such workspace.
    func groupMember(of place: RepositoryPlace, in copy: URL) -> WorkspaceGroup.Member? {
        let key = PathKey.normalized(copy)
        guard let group = project?.workspaceGroups.first(where: { PathKey.normalized($0.folder) == key }) else {
            return nil
        }
        let name = String(place.repository.prefix.dropLast())
        return group.members.first { member in
            name.isEmpty
                ? PathKey.normalized(member.worktree) == key
                : member.worktree.standardizedFileURL.lastPathComponent == name
                    && PathKey.normalized(member.worktree) != key
        }
    }

    /// The repository of a file of `copy` and its path there; `nil` for a file outside every repository.
    func place(of path: String, in copy: URL) -> RepositoryPlace? {
        let repositories = repositories(of: copy)
        if let nested = repositories.first(where: { !$0.prefix.isEmpty && path.hasPrefix($0.prefix) }) {
            return RepositoryPlace(repository: nested, path: String(path.dropFirst(nested.prefix.count)))
        }
        return repositories.first { $0.prefix.isEmpty }.map { RepositoryPlace(repository: $0, path: path) }
    }

    /// True when git knows the repository a file of `copy` is in: Open in Review and the gutter work for it.
    package func isInRepository(_ path: String, in copy: URL) -> Bool {
        place(of: path, in: copy) != nil
    }
}
