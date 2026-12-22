import DrakkarModel
import Foundation

/// Find in files in a copy of several repositories: each project with its own index, its paths behind its folder.
extension FileSearch {
    /// Finds the lines that match in a copy: in each repository with its index, its paths behind its folder,
    /// and in the root's files outside them without one; in a workspace of several, in the root's files its
    /// folder links to too.
    func searchProjects(_ request: TextSearchRequest, in copy: URL, limit: Int) async throws -> [GrepLine] {
        guard let delegate else { return [] }
        // Ignored files are searched, so nothing but this keeps the hidden worktrees' folders out.
        var request = request
        request.leftOut += delegate.hiddenPaths(of: copy).sorted()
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
        let isRepository = project.model.repository.isGit
        let names = try await files.entries(of: copy).filter { $0.link != nil }.map(\.name)
        let linked = await project.model.services.worktrees.rootLinks(among: names, in: copy, root: group.root)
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
        let repositories = delegate?.repositories(of: copy) ?? []
        guard repositories.contains(where: { !$0.prefix.isEmpty }) else {
            return try await files.search(request, in: copy, isRepository: !repositories.isEmpty, limit: limit)
        }
        let nested = repositories.filter { !$0.prefix.isEmpty }
        let ownIsRepository = repositories.contains { $0.prefix.isEmpty }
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

    /// The folder on this Mac `url` names relative to the copy at `root`, without a trailing `/`: empty for the root
    /// itself, `nil` outside it.
    package nonisolated static func folder(_ url: URL, in root: URL) -> String? {
        PathKey.relative(PathKey.normalized(url), to: PathKey.normalized(root))
    }
}
