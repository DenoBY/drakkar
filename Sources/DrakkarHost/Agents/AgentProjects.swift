import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a machine makes of the folders each of its agents tells it worked in.
extension [AgentProject] {
    /// Each folder once, however its sessions spell it, most recently active first.
    func merged() -> [AgentProject] {
        var byFolder: [String: AgentProject] = [:]
        for project in self {
            let key = PathKey.normalized(project.folder)
            if byFolder[key] == nil { byFolder[key] = project } else { byFolder[key]?.add(project) }
        }
        return byFolder.values.sorted { $0.lastActivity > $1.lastActivity }
    }

    /// The folders to open as projects: they still exist and are no copy of a repository, neither a workspace of
    /// Drakkar, those under the configured `worktreesRoot` included, nor an agent's own.
    func toOpen(worktreesRoot: URL?) -> [AgentProject] {
        let root = worktreesRoot.map(Self.spellings(of:)) ?? []
        let markers = Self.copyMarkers
        return filter { project in
            let path = project.folder.path(percentEncoded: false)
            return !markers.contains(where: path.contains)
                && !root.contains { PathKey.isStrictlyInside(path, $0) }
                && DiskFiles.kind(of: project.folder) == .folder
        }
    }

    /// The agents with sessions in `folders` or deeper, in the order of ``AgentKind/agents``.
    func agents(in folders: [URL]) -> [AgentKind] {
        let roots = folders.flatMap(Self.spellings(of:))
        let inside = filter { project in
            Self.spellings(of: project.folder).contains { path in roots.contains { PathKey.isWithin(path, $0) } }
        }
        let found = Set(inside.flatMap(\.work).map(\.agent))
        return AgentKind.agents.filter(found.contains)
    }

    /// What the path of a copy holds: Drakkar's folder for workspaces inside a repository, and those of the agents.
    private static var copyMarkers: [String] {
        let agents: [String] = AgentDefinitions.known.all.flatMap(\.profile.worktrees.pathRules).compactMap { rule in
            switch rule {
            case .insideWorktree(let folder), .underHome(let folder): folder
            case .besideRepository: nil
            }
        }
        return ([".worktrees"] + agents).map { "/\($0)/" }
    }

    /// The path of `folder` as given and resolved.
    private static func spellings(of folder: URL) -> [String] {
        [String](Set([PathKey.plain(folder), PathKey.real(folder)]))
    }
}
