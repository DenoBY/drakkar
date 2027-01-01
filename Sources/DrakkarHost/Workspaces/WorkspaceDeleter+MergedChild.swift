import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// An agent's child workspace whose branch is wholly in its parent's goes by itself, as its Delete would, with Undo:
// the engine reads what it merges into, whether the branch got work of its own, and then the removal as a Delete reads
// it, strictly — only the child itself, clean, on its own branch, with nothing busy there and no agent-file edits left
// behind.
extension WorkspaceDeleter {
    /// A worktree of an agent's child found wholly in where it merges.
    struct MergedRead: Sendable {
        /// The Delete that removes it.
        var request: WorkspaceDeleteRequest
        /// The branch made for it, which it is on.
        var branch: String
        /// Where its work goes.
        var destination: Destination
        /// The commit its branch is at.
        var head: String
        /// The commit of the target that holds it: `head`, or the one that has its changes when only they are there.
        var mergeCommit: String
        var isClean: Bool
        /// True when `branch` is the one its marker names, and the one checked out there.
        var isOwnBranch: Bool

        /// True when the target has its changes but not all its commits: the removal deletes its branch with `-D` at
        /// `head`, verified again at the purge.
        var changesOnly: Bool { mergeCommit != head }
    }

    /// What a check of one worktree of an agent's child found.
    struct MergeCheck: Sendable {
        /// The commits it has outside where it merges; `nil` when they could not be read.
        var ahead: Int?
        /// The worktree, when it is wholly in where it merges.
        var merged: MergedRead?
        /// True when its branch got work of its own since it was made: without, it holds nothing to merge.
        var ownWork = false
    }

    /// Reads whether the target of the worktree `request` names holds its branch — its commits or at least their
    /// changes — and whether the branch got commits of its own since it was made.
    ///
    /// - Parameters:
    ///   - request: The worktree, as its Delete names it.
    ///   - branch: The branch git lists it on.
    ///   - markerBranch: The branch its marker says was made for it.
    ///   - seenAhead: True when a check saw it ahead of its target before: a fast-forward merge of it is its own work.
    /// - Returns: What was found; nothing merged when git fails.
    func checkMerged(_ request: WorkspaceDeleteRequest, branch: String, markerBranch: String?, seenAhead: Bool) async
        -> MergeCheck
    {
        var found = MergeCheck()
        let root = request.project
        do {
            let destination = try await destination(of: request)
            let target = destination.target.branch
            // The commits ahead of the target, as the row counts them; none means it is in the target's history.
            let hold = try await ParentHold.read(of: branch, in: target, root: root, git: git)
            found.ahead = hold.missing
            guard hold.holdsAll else { return found }
            var ownWork = seenAhead || hold.missing > 0
            if !ownWork { ownWork = try await ParentHold.hasOwnCommits(branch, besides: target, root: root, git: git) }
            found.ownWork = ownWork
            let status = try await git.status(in: request.workspace).excluding(
                nested: try await nestedCopies(of: request)
            )
            guard let head = status.head else { return found }
            // Asked again at the commit read now: the branch may have moved since, such as by a commit that made the
            // own work above.
            let held = try await ParentHold.read(of: head, in: target, root: root, git: git)
            guard held.holdsAll else { return found }
            var mergeCommit = head
            if case .changes(_, let targetTip) = held { mergeCommit = targetTip }
            // The tip found merged is the one its agent files carry from, and its branch goes at.
            var merged = request
            merged.told.mergedTip = head
            found.merged = MergedRead(
                request: merged,
                branch: branch,
                destination: destination,
                head: head,
                mergeCommit: mergeCommit,
                isClean: status.changes.isEmpty,
                isOwnBranch: status.branch == branch && markerBranch == branch
            )
        } catch {
            log.error("Checking a merged child failed", error: error)
        }
        return found
    }

    /// Reads the merged worktree again as its Delete would and returns the removal, `nil` when it changed since the
    /// check or anything there needs the user.
    ///
    /// Only the worktree itself goes, on its own branch: a copy nested in it holds someone's work, and a branch checked
    /// out there may be the user's.
    ///
    /// - Parameters:
    ///   - merged: The worktree as the check found it.
    ///   - tabs: The normalized paths of the folders tabs are open in.
    /// - Returns: What the removal read with its steps.
    func mergedRemoval(_ merged: MergedRead, tabs: Set<String>) async -> Checked? {
        var snapshot: RemovalSnapshot
        do {
            // At a tip whose changes only are in the target, the snapshot counts it merged there.
            let mergedTip = merged.changesOnly ? merged.head : nil
            snapshot = try await read(
                merged.request,
                base: merged.destination.target.branch,
                mergedTip: mergedTip,
                tabs: tabs
            )
        } catch {
            log.error("Reading a merged child failed", error: error)
            return nil
        }
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == merged.head, member.mergedIntoBase, member.uniqueCommits == 0, member.busy.isEmpty,
            member.branch == merged.branch, merged.isOwnBranch,
            snapshot.worktrees.first(where: { $0.worktree.path == member.path })?.marker?.branch == merged.branch
        else { return nil }
        // Its tip is in the target, but `branch -d` at the purge asks the main checkout's HEAD and would keep it; the
        // purge deletes it only while it still points at this tip and the target still holds it.
        snapshot.squashedAtTip = true
        let choice = RemovalChoice(deleteBranch: merged.request.told.branchChoice)
        guard case .success(.steps(let steps)) = snapshot.plan(choice) else { return nil }
        return Checked(
            snapshot: snapshot,
            choice: choice,
            steps: steps,
            keptBranch: choice.deleteBranch == .keep ? merged.branch : nil,
            destination: merged.destination
        )
    }

    /// Carries the merged worktree's synced agent files to where it merges, adding what went to `carried`, and returns
    /// the edits left that no carry took, or `.unreadable` when the check could not tell: git holds none of them, so
    /// they keep it. `nil` when nothing keeps it.
    ///
    /// Without a record, files that differ from the target's keep it: nothing tells whose edits they are.
    func agentFilesHold(_ merged: MergedRead, carried: inout CarriedAgentFiles?) async -> AgentFileEdits? {
        let workspace = merged.request.workspace
        var open: [AgentFileConflict] = []
        if let base = merged.destination.agentFilesBase {
            switch await agentFiles.check(workspace, base: base, mergedTip: merged.head) {
            case .failed, .elsewhere:
                return .unreadable
            case .unchanged(let conflicts):
                open = conflicts
            case .carried(let carry):
                carried = CarriedAgentFiles(
                    carry: carried.map { $0.carry.followed(by: carry) } ?? carry,
                    base: base.folder
                )
                open = carry.conflicts
            case .notSynced:
                return await differsWithoutRecord(merged.request, from: base.folder) ? .unreadable : nil
            case .unreadRecord:
                break
            }
        }
        let edits = await AgentFileEdits.uncarried(at: workspace, in: agentFiles)
        if edits.keepsCopy { return edits }
        return open.isEmpty ? nil : .edited(open.map(\.path))
    }

    /// True when a project's worktree of a merged workspace of several repositories has no synced-files record and its
    /// synced files differ from those of where it merges, or could not be compared: its removal by itself carries none.
    func unrecordedFilesKeep(_ merged: MergedRead) async -> Bool {
        guard let base = merged.destination.agentFilesBase,
            await agentFiles.record(of: merged.request.workspace) == nil
        else { return false }
        return await differsWithoutRecord(merged.request, from: base.folder)
    }

    /// True when the synced files of a worktree without a record differ from those of `base`, or could not be
    /// compared: no carry takes them, and its folder going would lose them.
    ///
    /// The roots are the project's synced ones now, as a new workspace would get them.
    private func differsWithoutRecord(_ request: WorkspaceDeleteRequest, from base: URL) async -> Bool {
        let files = await settings.files(of: request.project, copyListFiles: agents.copyListFiles)
        let roots = ProjectWorkspaceSettings.read(files, preferences: request.told.preferences, agents: agents)
            .syncedRoots
        do {
            let paths = try await agentFiles.unrecordedDifferences(of: request.workspace, from: base, roots: roots)
            guard !paths.isEmpty else { return false }
            log.info(
                "A merged child stays: its synced files without a record differ from its target's",
                detail: paths.joined(separator: ", ")
            )
            return true
        } catch {
            log.error("Comparing a merged child's synced files failed", error: error)
            return true
        }
    }

    /// Removes a merged worktree read by ``mergedRemoval(_:tabs:)`` as its Delete does; what went before a step stopped
    /// comes back from the trash, as nothing of a merged child is left half removed.
    ///
    /// - Returns: What the removal did, or why it stays, and what could not come back after a stop.
    func removeMerged(
        _ checked: Checked,
        of merged: MergedRead,
        agents: Agents,
        carried: inout CarriedAgentFiles?,
        retire: @Sendable (_ folders: [URL], _ batch: UUID) async -> DeleteRefusal?
    ) async -> (outcome: DeleteEnded.Outcome, notRestored: [RestoreFailure]?) {
        let outcome = await execute(checked, of: merged.request, agents: agents, carried: &carried, retire: retire)
        guard case .removed(let result, _) = outcome, result.stopped else { return (outcome, nil) }
        let failures = await trash.restore(result.trashed)
        return (outcome, failures.isEmpty ? nil : failures)
    }
}
