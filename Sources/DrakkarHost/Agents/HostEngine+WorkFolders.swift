import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension Inventory {
    func works(_ folders: Set<String>, in entry: ClassifiedWorktree) -> Bool {
        guard entry.marker == nil, entry.kind != .main else { return false }
        let path = entry.worktree.path
        return AgentWorkFolders.anyLies(folders, in: path, outside: WorkspaceMerger.nested(in: self, of: path))
    }
}

extension HostEngine {
    static let worktreeWorkKind = "worktrees.work"

    func workFoldersMoved(of agentID: String, from before: AgentWorkFolders, to after: AgentWorkFolders) {
        let (before, after) = (before.all, after.all)
        guard before != after, let place = places.workspace(of: agentID) else { return }
        background.run { [weak self] in
            guard let self, await self.changesWorkedWorktrees(ofProjectAt: place.project, from: before, to: after)
            else { return }
            await self.publish(.changed(.workspaces, kind: Self.worktreeWorkKind, origin: nil), key: place.project)
        }
    }

    private func changesWorkedWorktrees(ofProjectAt project: String, from before: Set<String>, to after: Set<String>)
        async -> Bool
    {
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
