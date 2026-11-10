import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceDeleter {
    /// Where the work of a workspace a Delete takes goes, as the engine reads it from its own disk: the branch its
    /// Merge goes into, which work is measured against, and where its synced agent files go back.
    struct Destination: Sendable {
        var target: MergeTarget
        /// `nil` for a workspace whose files go nowhere.
        var agentFilesBase: AgentFilesBase?
    }

    /// Reads where the work of the workspace `request` names goes, by the window's rule (``MergeTarget/of(_:holder:)``)
    /// over the worktrees and markers of its repository: the parent workspace it was made from while that is listed
    /// and there, else the base its marker records.
    ///
    /// - Throws: ``RemovalReadError/notListed`` when git does not list the workspace; git's error.
    func destination(of request: WorkspaceDeleteRequest) async throws -> Destination {
        let entries = try await inventory.inventory(
            of: request.project,
            legacyFolder: request.layout.legacyFolder,
            drakkarRoot: request.layout.root
        ).entries
        let key = PathKey.normalized(request.workspace)
        guard let own = entries.first(where: { PathKey.normalized($0.worktree.path) == key }) else {
            throw RemovalReadError.notListed
        }
        let marker = own.marker
        let main = entries.first { $0.kind == .main }
        let mainBranch = main?.worktree.branch
        let parent = Self.listedParent(of: own, in: entries)
        var parentFacts: MergeTargetFacts.Parent?
        if let parent, !parent.worktree.isPrunable {
            parentFacts = MergeTargetFacts.Parent(
                folder: parent.worktree.path,
                workingBranch: try await workingBranch(of: parent.worktree)
            )
        }
        var mainWorkingBranch: String?
        if let main { mainWorkingBranch = try await workingBranch(of: main.worktree) }
        let recordedBase = marker?.parent == nil ? marker?.base : nil
        var localBranches: Set<String>?
        // Only a base checked out nowhere is merged into without a folder: read the branches only then.
        if let recordedBase, recordedBase != mainBranch, recordedBase != mainWorkingBranch {
            localBranches = Set(try await git.refs(in: request.project).filter { $0.kind == .local }.map(\.name))
        }
        let facts = MergeTargetFacts(
            root: request.project,
            mainBranch: mainBranch,
            mainWorkingBranch: mainWorkingBranch,
            parent: parentFacts,
            recordedBase: recordedBase,
            localBranches: localBranches
        )
        let target = MergeTarget.of(facts) { base in
            entries.first { $0.kind != .main && $0.worktree.path != own.worktree.path && $0.worktree.branch == base }
                .map { holder in
                    holder.kind.isWorkspace
                        ? holder.worktree.path.lastPathComponent : holder.worktree.path.path(percentEncoded: false)
                }
        }
        guard !own.worktree.isPrunable else { return Destination(target: target, agentFilesBase: nil) }
        let gone = parentFacts == nil ? await goneParent(of: own, listed: parent != nil, request: request) : nil
        return Destination(target: target, agentFilesBase: target.agentFilesBase(replacing: gone))
    }

    /// The branch checked out in `worktree`, or the one a rebase stopped there replays; `nil` on a detached HEAD.
    private func workingBranch(of worktree: Worktree) async throws -> String? {
        if let branch = worktree.branch { return branch }
        guard let stopped = try await git.operationInProgress(in: worktree.path, status: nil), !stopped.isMerge else {
            return nil
        }
        return stopped.branch
    }

    /// The workspace the marker of `entry` names as its parent while it is listed: by its path, and by its marker's id
    /// when the child's marker keeps it; `nil` when it is not, or the parents run in a loop.
    private static func listedParent(of entry: ClassifiedWorktree, in entries: [ClassifiedWorktree])
        -> ClassifiedWorktree?
    {
        let workspaces = entries.filter(\.kind.isWorkspace)
        let byKey = Dictionary(workspaces.map { (PathKey.normalized($0.worktree.path), $0) }) { first, _ in first }
        let ownKey = PathKey.normalized(entry.worktree.path)
        guard let declared = entry.marker?.parent.map({ PathKey.normalized(URL(filePath: $0)) }), declared != ownKey,
            let parent = byKey[declared]
        else { return nil }
        if let parentID = entry.marker?.parentID, parent.marker?.id != parentID { return nil }
        // Bounded: markers are files on disk and may name each other.
        var current: ClassifiedWorktree? = parent
        for _ in 0..<byKey.count {
            guard let step = current?.marker?.parent.map({ PathKey.normalized(URL(filePath: $0)) }) else {
                return parent
            }
            if step == ownKey { return nil }
            current = byKey[step]
        }
        return parent
    }

    /// The folder of the parent workspace `entry` was made from once that parent is gone for good, so its files go
    /// where it merges now; `nil` for one made from the main checkout, one whose parent is listed, and one whose parent
    /// is in the trash, from which an Undo may bring it back.
    private func goneParent(of entry: ClassifiedWorktree, listed: Bool, request: WorkspaceDeleteRequest) async -> URL? {
        guard !listed, let parent = entry.marker?.parent else { return nil }
        let folder = URL(filePath: parent, directoryHint: .isDirectory)
        let key = PathKey.normalized(folder)
        let trashed = await remover.trashedWorktrees(root: request.layout.root, projects: [request.project])
        guard !trashed.contains(where: { PathKey.normalized(URL(filePath: $0.originalPath)) == key }) else {
            return nil
        }
        return folder
    }
}
