import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Delete of a subagent's copy of a workspace of several repositories: the copy of every project, each by the rules
// of its own repository and against the branch of the worktree it was made from, into one trash batch, then the copy's
// folder once only links are left in it. One Undo brings all of it back; the workspace's record stays.
extension WorkspaceDeleter {
    /// Reads the copy of each project of `group` in the copy at `folder`, with the worktree it was made from.
    ///
    /// That is the project's worktree in the workspace; a project whose worktree git does not list is left out.
    ///
    /// - Parameters:
    ///   - folder: The copy's folder.
    ///   - group: The workspace's record.
    ///   - layouts: Where each project's workspaces live, by normalized project path.
    /// - Returns: The copy as its Delete takes it.
    /// - Throws: git's error when a project's worktrees cannot be read.
    func groupCopy(at folder: URL, of group: WorkspaceGroup, layouts: [String: WorktreeLayout]) async throws
        -> GroupDelete.Copy
    {
        var members: [WorkspaceGroup.Member] = []
        var madeFrom: [String: URL] = [:]
        for member in group.members {
            let key = PathKey.normalized(member.project)
            guard let layout = layouts[key] else { continue }
            let entries = try await inventory.inventory(
                of: member.project,
                legacyFolder: layout.legacyFolder,
                drakkarRoot: layout.root
            ).entries
            let worktree = PathKey.normalized(member.worktree)
            guard let made = entries.first(where: { PathKey.normalized($0.worktree.path) == worktree }) else {
                continue
            }
            let copy = WorkspaceGroup.memberFolder(of: member.project, root: group.root, in: folder)
            let base = made.worktree.branch ?? made.worktree.head ?? "HEAD"
            members.append(WorkspaceGroup.Member(project: member.project, worktree: copy, base: base))
            madeFrom[key] = made.worktree.path
        }
        return GroupDelete.Copy(folder: folder, members: members, madeFrom: madeFrom)
    }

    /// Runs the plans of the Delete of a subagent's copy once the clients retired the tabs of its folders: the copy of
    /// every project in order, the root's own last, stopping at the first that does not go; then, without the root's
    /// own, the folder when only links are left in it.
    ///
    /// - Returns: What the removals did and the batch they trashed into, or why the copy stays.
    func runGroupCopy(  // swiftlint:disable:this function_parameter_count
        _ delete: GroupDelete,
        copy: GroupDelete.Copy,
        read: GroupRemovalRead,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        undo: Duration?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> String?
    ) async -> Result<(ran: GroupRan, batch: UUID), DeleteRefusal> {
        let batch = UUID()
        // The subagent runs in the folder and writes into every project: none may run while one goes.
        let folders = read.removals.flatMap(\.snapshot.members).map(\.path) + [copy.folder]
        if let kept = await retire(folders, batch) { return .failure(DeleteRefusal(reason: kept)) }
        var ran = GroupRan(parts: [], folder: .kept, kept: [])
        let rootKey = read.root.map { PathKey.normalized($0.projectRoot) }
        for (removal, steps) in zip(read.removals, plans) {
            let result = await removeCopyPart(removal, steps: steps, choice: choice, of: delete, copy, batch, undo)
            let key = PathKey.normalized(removal.projectRoot)
            ran.parts.append(
                GroupRemoval.Part(
                    projectRoot: removal.projectRoot,
                    base: removal.base,
                    result: result,
                    isRoot: key == rootKey
                )
            )
            if result.failedToRemove {
                ran.kept = delete.members.filter { PathKey.normalized($0.project) == key }
                return .success((ran, batch))
            }
        }
        guard read.root == nil else {
            ran.folder = .root
            return .success((ran, batch))
        }
        do {
            ran.folder = .emptied(gone: try await remover.removeGroupCopyFolderIfOnlyLinks(copy.folder))
        } catch {
            log.error("Removing a copy's folder failed", detail: Self.message(of: error))
            ran.folder = .failed(Self.message(of: error))
        }
        return .success((ran, batch))
    }

    /// Runs the plan of one project's copy into the trash batch `batch`, and hands what it trashed to the keeper.
    private func removeCopyPart(  // swiftlint:disable:this function_parameter_count
        _ removal: GroupRemovalPart,
        steps: [RemovalStep],
        choice: RemovalChoice,
        of delete: GroupDelete,
        _ copy: GroupDelete.Copy,
        _ batch: UUID,
        _ undo: Duration?
    ) async -> RemovalResult {
        let key = PathKey.normalized(removal.projectRoot)
        let told = delete.told.member(of: removal.projectRoot)
        _ = await stopLeftBehind(in: removal.snapshot, tokens: delete.told.agentTokens)
        let verifiedIn = removal.snapshot.forcesVerifiedTip(choice) ? removal.base : nil
        let layout = told?.layout ?? delete.layouts[key]
        let trash = TrashRequest(
            root: layout?.root,
            batch: batch,
            mergedInto: verifiedIn,
            // `-d` asks the branch of the worktree the copy was made from, as Clean up does.
            branchCheckFolder: copy.madeFrom[key],
            branchTips: removal.snapshot.branchTips
        )
        let result = await remover.remove(
            plan: steps,
            in: removal.projectRoot,
            preferences: told?.preferences ?? ProjectPreferences(root: removal.projectRoot),
            trash: trash,
            projects: nil
        )
        await self.trash.keep(result.trashed, batch: batch, undo: undo)
        return result
    }
}
