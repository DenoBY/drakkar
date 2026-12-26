import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct WorkspaceFolders {
    private let roots: [String]
    private let places: [String]

    init(worktreesRoot: URL?) {
        roots = worktreesRoot.map { Array(Set([PathKey.plain($0), PathKey.real($0)])) } ?? []
        let agents = AgentDefinitions.known.registry.all.flatMap(\.worktrees.pathRules)
        places =
            ["/.worktrees/"]
            + agents.compactMap { rule in
                switch rule {
                case .insideWorktree(let folder), .underHome(let folder): "/\(folder)/"
                case .besideRepository: nil
                }
            }
    }

    func hold(_ path: String) -> Bool {
        places.contains(where: path.contains) || roots.contains { PathKey.isStrictlyInside(path, $0) }
    }
}
