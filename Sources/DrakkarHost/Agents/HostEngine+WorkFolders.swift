import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension Inventory {
    func works(_ agents: Set<AgentWorkFolders>, in entry: ClassifiedWorktree) -> Bool {
        guard entry.marker == nil, entry.kind != .main else { return false }
        let path = entry.worktree.path
        let nested = WorkspaceMerger.nested(in: self, of: path)
        return agents.contains { $0.work(in: path, outside: nested) }
    }
}

extension HostEngine {
    static let worktreeWorkKind = "worktrees.work"

    private var workFolders: Set<AgentWorkFolders> { Set(openTurns.values.map(\.workFolders)) }

    func workFoldersMoved(of agentID: String, from before: AgentWorkFolders, to after: AgentWorkFolders) {
        guard before != after, isFollowed(.workspaces), let place = places.workspace(of: agentID) else { return }
        let project = place.project
        let others = openTurns.filter { $0.key != agentID }.values.map(\.workFolders)
        guard turns.worked.moved(in: project, from: Set(others + [before])) else { return }
        background.run { [weak self] in await self?.tellWorkedWorktrees(ofProjectAt: project) }
    }

    private func tellWorkedWorktrees(ofProjectAt project: String) async {
        while let before = turns.worked.next(in: project) {
            guard await changesWorkedWorktrees(ofProjectAt: project, from: before, to: workFolders) else { continue }
            publish(.changed(.workspaces, kind: Self.worktreeWorkKind, origin: nil), key: project)
        }
    }

    private func changesWorkedWorktrees(
        ofProjectAt project: String,
        from before: Set<AgentWorkFolders>,
        to after: Set<AgentWorkFolders>
    ) async -> Bool {
        let root = URL(filePath: project, directoryHint: .isDirectory)
        let key = PathKey.normalized(root)
        let members = await groups.load().filter { PathKey.normalized($0.root) == key }.flatMap(\.members)
        for root in Set([root] + members.map(\.project)) {
            var listed = await lists.current(of: root)
            if listed == nil { listed = await lists.marked(of: root) }
            guard let listed else { continue }
            if listed.entries.contains(where: { listed.works(before, in: $0) != listed.works(after, in: $0) }) {
                return true
            }
        }
        return false
    }
}
