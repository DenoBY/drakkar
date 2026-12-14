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
        let projects = project.repository.projects
        guard !projects.isEmpty, copy == project.main.path else {
            return project.repository.isGit ? [CopyRepository(folder: copy, prefix: "")] : []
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

    /// Lists a copy of several repositories: each by git, its paths behind its folder, and, when the root is
    /// no repository itself, the root's other files from disk.
    func listProjects(_ repositories: [CopyRepository], in copy: URL) async throws -> FileListing {
        let files = filesServices.files
        let excluded = excludedFolders
        let nested = repositories.map(\.prefix).filter { !$0.isEmpty }
        var listings: [(prefix: String, listing: FileListing)] = []
        try await withThrowingTaskGroup(of: (String, FileListing).self) { group in
            for repository in repositories {
                group.addTask {
                    let listing = try await files.list(in: repository.folder, isRepository: true, excluded: excluded)
                    return (repository.prefix, listing)
                }
            }
            if !repositories.contains(where: { $0.prefix.isEmpty }) {
                // Drakkar's notes in a workspace's folder without git are no one's files.
                let names = Set(nested.map { String($0.dropLast()) } + [PlainRootCopies.notesName])
                group.addTask { ("", try await files.list(in: copy, leavingOut: names, excluded: excluded)) }
            }
            for try await (prefix, listing) in group {
                listings.append((prefix, listing))
            }
        }
        var all = FileListing(files: [], ignored: [])
        for (prefix, listing) in listings.sorted(by: { $0.prefix < $1.prefix }) {
            // The root's own git sees the projects in it as folders it does not track, or ignores.
            let outside = { (path: String) in prefix.isEmpty ? !nested.contains { PathKey.isWithin(path, $0) } : true }
            all.files += listing.files.filter(outside).map { prefix + $0 }
            all.ignored += listing.ignored.filter(outside).map { prefix + $0 }
        }
        all.files.sort()
        all.ignored.sort()
        return all
    }

    /// Reads git's status of each repository of a copy of several, its paths behind its folder.
    ///
    /// - Returns: The marks of all of them, the root's commit and stop when it is a repository, and the
    ///   projects' commits; `nil` when a status failed, so the tree keeps the colours it had.
    func statusOfProjects(_ repositories: [CopyRepository]) async -> ProjectsStatus? {
        let git = services.git
        let nested = repositories.map(\.prefix).filter { !$0.isEmpty }
        var status = ProjectsStatus()
        do {
            try await withThrowingTaskGroup(of: (String, StatusSnapshot, [String: Int]).self) { group in
                for repository in repositories {
                    group.addTask {
                        let snapshot = try await git.status(in: repository.folder)
                        let deletions = await Self.deletedLines(of: snapshot, in: repository.folder, git: git)
                        return (repository.prefix, snapshot, deletions)
                    }
                }
                for try await (prefix, snapshot, deletions) in group {
                    for (path, mark) in Self.marks(snapshot)
                    where !prefix.isEmpty || !nested.contains(where: { PathKey.isWithin(path, $0) }) {
                        status.marks[prefix + path] = mark
                        if let lines = deletions[path] { status.deletions[prefix + path] = lines }
                    }
                    if prefix.isEmpty {
                        status.head = snapshot.head
                        status.rootSnapshot = snapshot
                    } else if let head = snapshot.head {
                        status.heads[prefix] = head
                    }
                }
            }
        } catch {
            if !Task.isCancelled {
                Self.log.error("Status of a project failed", error: error)
            }
            return nil
        }
        return status
    }

    /// What git's status says of a copy of several repositories.
    struct ProjectsStatus {
        var marks: [String: GitMark] = [:]
        /// The lines each deleted file had, by path in the folder.
        var deletions: [String: Int] = [:]
        /// The root repository's commit; `nil` when the root is none.
        var head: String?
        /// The root repository's status, for a stop with unmerged files.
        var rootSnapshot: StatusSnapshot?
        /// The projects' commits, by prefix.
        var heads: [String: String] = [:]
    }

    /// Finds the lines that match in a copy: in each repository with its index, its paths behind its folder,
    /// and in the root's files outside them without one; in a workspace of several, in the root's files its
    /// folder links to too.
    func searchProjects(_ request: TextSearchRequest, in copy: URL, limit: Int) async throws -> [GrepLine] {
        // Ignored files are searched, so nothing but this keeps the hidden worktrees' folders out.
        var request = request
        request.leftOut += hiddenPaths(of: copy).sorted()
        let found = try await searchRepositories(request, in: copy, limit: limit)
        guard found.count < limit else { return found }
        // A file found in the folder itself is not read again through a link.
        let seen = Set(found.map(\.path))
        let linked = try await searchRootLinks(request, in: copy, limit: limit - found.count)
        return found + linked.filter { !seen.contains($0.path) }
    }

    /// Finds the lines that match in the root's files the folder of a workspace of several repositories links to.
    ///
    /// Git does not follow those links: they are searched in the folder of several itself, without the index as
    /// the root's own files are, their paths as in the workspace's folder; linked excluded folders only when the
    /// search reads excluded ones. Empty for any other copy.
    private func searchRootLinks(_ request: TextSearchRequest, in copy: URL, limit: Int) async throws -> [GrepLine] {
        let key = PathKey.normalized(copy)
        guard limit > 0, let project,
            let group = project.workspaceGroups.first(where: { PathKey.normalized($0.folder) == key })
        else { return [] }
        let isRepository = project.repository.isGit
        let files = filesServices.files
        let names = try await files.entries(of: copy).filter { $0.link != nil }.map(\.name)
        let linked = await project.services.worktrees.rootLinks(among: names, in: copy, root: group.root)
        guard !linked.isEmpty else { return [] }
        if let folder = request.folder, let first = folder.split(separator: "/").first,
            !linked.contains(String(first))
        {
            return []
        }
        // Everything of the root but the linked entries is left out: its projects, the agents' files, the location.
        var inner = request
        let rootNames = try await files.entries(of: group.root).map(\.name) + NoisePaths.alwaysHidden
        // The linked paths are the root's own, so the copy's hidden ones stay out there too.
        inner.leftOut = Array(Set(rootNames).subtracting(linked)).sorted() + request.leftOut
        return try await files.search(inner, in: group.root, isRepository: isRepository, limit: limit)
    }

    /// Finds the lines that match in each repository of a copy and in the root's own files outside them.
    private func searchRepositories(_ request: TextSearchRequest, in copy: URL, limit: Int) async throws -> [GrepLine] {
        let repositories = repositories(of: copy)
        let files = filesServices.files
        guard repositories.contains(where: { !$0.prefix.isEmpty }) else {
            return try await files.search(request, in: copy, isRepository: !repositories.isEmpty, limit: limit)
        }
        let nested = repositories.filter { !$0.prefix.isEmpty }
        let ownIsRepository = repositories.contains { $0.prefix.isEmpty }
        // The root's own files first, searched by its git when it is a repository, from disk otherwise.
        var searches: [(folder: CopyRepository, request: TextSearchRequest)] = []
        if var own = Self.rootRequest(request, nested: nested.map(\.prefix)) {
            // Drakkar's notes in a workspace's folder without git are no one's files.
            if !ownIsRepository { own.leftOut.append(PlainRootCopies.notesName) }
            searches.append((CopyRepository(folder: copy, prefix: ""), own))
        }
        for repository in nested {
            guard let inner = Self.request(request, inside: repository.prefix) else { continue }
            searches.append((repository, inner))
        }
        var lines: [GrepLine] = []
        for (folder, request) in searches where lines.count < limit {
            let found = try await files.search(
                request,
                in: folder.folder,
                isRepository: !folder.prefix.isEmpty || ownIsRepository,
                limit: limit - lines.count
            )
            lines += found.map { line in
                var line = line
                line.path = folder.prefix + line.path
                return line
            }
        }
        return lines
    }

    /// The search of the root's own files: the projects left out; `nil` when the request's folder is in one.
    nonisolated static func rootRequest(_ request: TextSearchRequest, nested: [String]) -> TextSearchRequest? {
        if let folder = request.folder, nested.contains(where: { PathKey.isWithin(folder, $0) }) { return nil }
        var own = request
        own.leftOut += nested.map { String($0.dropLast()) }
        return own
    }

    /// The search of the project behind `prefix`, its folder and left-out folders made the project's own; `nil`
    /// when the request's folder is outside it.
    nonisolated static func request(_ request: TextSearchRequest, inside prefix: String) -> TextSearchRequest? {
        var inner = request
        inner.leftOut = request.leftOut.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        guard let folder = request.folder else { return inner }
        let path = folder.hasSuffix("/") ? folder : folder + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = String(path.dropFirst(prefix.count))
        inner.folder = rest.isEmpty ? nil : String(rest.dropLast())
        return inner
    }
}
