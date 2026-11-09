import DrakkarModel
import DrakkarServices
import Foundation

/// An agent's child workspace found merged, or one project's worktree of such a workspace of a folder of
/// several repositories.
private struct MergedWorktree {
    let store: ProjectStore
    let workspace: WorkspaceModel
    let branch: String
    /// The branch it went into: its parent's.
    let target: MergeTarget
    /// The commit its branch is at, the one found in `target`.
    let head: String
    /// The commit of `target` that holds it: `head` itself, or the one that has its changes when only
    /// they are there (a squash or a cherry-pick).
    let mergeCommit: String
    /// True when `target` has its changes but not all its commits: then the removal deletes its branch
    /// with `-D` at `head`, verified again at the purge.
    var changesOnly: Bool { mergeCommit != head }
    let isClean: Bool
    /// True when `branch` is the one made for the child, as its marker names it; only that one may go.
    let isOwnBranch: Bool
}

extension ProjectStore {
    // MARK: - Merged children

    /// Checks soon whether the agents' child workspaces that `refreshed` touches are merged into their
    /// parents: `refreshed` itself, its children, and for the main checkout the workspaces that merge
    /// into it.
    ///
    /// A child its agent asked for (``WorkspaceModel/createdBy``) whose branch got commits of its own
    /// and is now wholly in its parent's branch, or whose changes are there (``hold(of:in:)``), shows
    /// "merged". When it is also clean, on its own branch
    /// and its tabs hold only agents that do not work, Drakkar removes it as Delete would, with Undo
    /// (SEC-5's exception to GIT-3); once the user brought it back from the trash, it stays.
    func scheduleMergeChecks(after refreshed: [WorkspaceModel]) {
        // A project's worktrees and branches decide the workspaces of its folder, which the folder's store checks.
        owner?.scheduleGroupMergeChecks(after: refreshed)
        queueMergeChecks(refreshed.flatMap(mergeCandidates(after:)))
    }

    /// Checks soon the agents' workspaces of this folder of several repositories whose merge a member's
    /// `refreshed` worktrees or main checkout may decide.
    private func scheduleGroupMergeChecks(after refreshed: [WorkspaceModel]) {
        let rows = refreshed.flatMap { copy -> [WorkspaceModel] in
            if copy.isMain { return workspaces.filter { isMergeCandidate($0) && mergeParent(of: $0) == nil } }
            guard let row = groupWorkspace(withMemberAt: copy.path) else { return [] }
            return ([row] + children(of: row)).filter(isMergeCandidate)
        }
        queueMergeChecks(rows)
    }

    private func queueMergeChecks(_ candidates: [WorkspaceModel]) {
        guard !candidates.isEmpty else { return }
        pendingMergeChecks.formUnion(candidates.map { PathKey.normalized($0.path) })
        guard mergeCheckTask == nil else { return }
        // Holds the store only while one child is checked; closing the project cancels it.
        mergeCheckTask = Task { [weak self] in
            while !Task.isCancelled, let child = self?.nextMergeCheck() {
                await self?.checkMerged(child)
            }
            guard !Task.isCancelled else { return }
            self?.mergeCheckTask = nil
            self?.app?.inbox.noteAgentStatusChanged()
        }
    }

    /// Takes the next pending child that is still listed; `nil` when none is left.
    private func nextMergeCheck() -> WorkspaceModel? {
        while let key = pendingMergeChecks.popFirst() {
            // Re-check after await: an earlier check may have removed it.
            if let child = workspaces.first(where: { PathKey.normalized($0.path) == key }) { return child }
        }
        return nil
    }

    /// The agents' children whose merge `copy` changing may decide.
    private func mergeCandidates(after copy: WorkspaceModel) -> [WorkspaceModel] {
        if copy.isMain {
            return workspaces.filter { isMergeCandidate($0) && !mergeTarget(of: $0).isParent }
        }
        let own = isMergeCandidate(copy) ? [copy] : []
        return own + children(of: copy).filter(isMergeCandidate)
    }

    /// True for an agent's workspace whose merge this store checks.
    ///
    /// A workspace of a folder of several repositories is checked whole by the folder's store: one
    /// project's worktree removed alone would leave the workspace without that project.
    private func isMergeCandidate(_ workspace: WorkspaceModel) -> Bool {
        guard workspace.createdBy == .agent else { return false }
        return workspace.groupID == nil ? workspace.isWorkspace : workspaceGroup(of: workspace) != nil
    }

    /// True when the tabs of `workspace` hold only what Drakkar may close by itself: agents that
    /// neither work nor wait for an answer, and processes that already ended.
    ///
    /// A shell may run the user's command, which nothing here can see, so one keeps the child.
    func onlyIdleAgents(in workspace: WorkspaceModel) -> Bool {
        tabs(for: workspace).allSatisfy { tab in
            tab.orderedPanes.allSatisfy { pane in
                // An agent whose terminal was refused is not busy, yet its task still waits for Retry.
                pane.exit != nil || (pane.kind.isAgent && pane.isRunning && !pane.displayStatus.isBusy)
            }
        }
    }

    /// Marks an agent's child workspace merged when its branch is wholly in its parent's, and removes it
    /// when nothing there can be lost.
    private func checkMerged(_ child: WorkspaceModel) async {
        if workspaceGroup(of: child) != nil {
            await checkMergedGroup(child)
            return
        }
        // A project's worktree of a workspace of several repositories goes only with the whole workspace.
        guard child.createdBy == .agent, child.isWorkspace, child.groupID == nil, child.availability == .present,
            child.branch != nil, !finishingByUser.contains(PathKey.normalized(child.path))
        else { return }
        guard let (merged, ownWork) = await mergedWorktree(child) else { return }
        // A branch without commits of its own holds nothing to merge: a child whose agent has not
        // committed yet, or one only synced with its parent or renamed.
        guard ownWork else { return }
        if child.mergedTip != merged.head {
            child.markMerged(tip: merged.head, commit: merged.mergeCommit)
            noteMergedInBacklog(child, commit: merged.mergeCommit)
        }
        guard merged.isClean, merged.isOwnBranch, onlyIdleAgents(in: child), !child.cameBackFromTrash else { return }
        await removeMerged(merged)
    }

    /// The branch made for `workspace`, as its marker names it; `nil` before the inventory lists it.
    private func ownBranch(of workspace: WorkspaceModel) -> String? {
        let key = PathKey.normalized(workspace.path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }?.marker?.branch
    }

    /// Reads whether the parent's branch holds the branch of `workspace`, its commits or at least their
    /// changes, and whether it got commits of its own since it was made; `nil` when the parent's branch
    /// lacks some of it or git fails.
    private func mergedWorktree(_ workspace: WorkspaceModel) async -> (MergedWorktree, ownWork: Bool)? {
        guard let branch = workspace.branch else { return nil }
        let target = mergeTarget(of: workspace)
        let git = services.git
        do {
            // The commits ahead of the parent, as the row counts them; none means it is in the parent's branch.
            let hold = try await hold(of: branch, in: target.branch)
            let ahead = hold.missing
            // Re-check after await: the workspace may have been removed meanwhile.
            guard workspaces.contains(where: { $0 === workspace }) else { return nil }
            if mergeTarget(of: workspace) == target {
                workspace.update(commitsAhead: ahead)
                if ahead > 0 { workspace.noteCommitsAhead() }
            }
            guard hold.holdsAll else { return nil }
            var ownWork = workspace.wasAhead
            if !ownWork { ownWork = try await hasOwnCommits(branch, besides: target.branch) }
            let inside = inventory.map { nested(in: $0, of: workspace.path) } ?? []
            let status = try await git.status(in: workspace.path).excluding(nested: inside)
            guard let head = status.head, workspaces.contains(where: { $0 === workspace }) else { return nil }
            workspace.update(uncommitted: status.changes.count)
            // Asked again at the commit read now: the branch may have moved since, such as by a commit that made
            // the own work above.
            let held = try await self.hold(of: head, in: target.branch)
            guard held.holdsAll, workspaces.contains(where: { $0 === workspace }) else { return nil }
            var mergeCommit = head
            if case .changes(_, let targetTip) = held { mergeCommit = targetTip }
            let merged = MergedWorktree(
                store: self,
                workspace: workspace,
                branch: branch,
                target: target,
                head: head,
                mergeCommit: mergeCommit,
                isClean: status.changes.isEmpty,
                isOwnBranch: status.branch == branch && ownBranch(of: workspace) == branch
            )
            return (merged, ownWork)
        } catch {
            Self.log.error("Checking a merged child failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Returns true when `branch` pointed, after it was made, at a commit `target` never pointed at.
    ///
    /// Such a commit was made on the branch; a sync with `target` or a rename only moves it to `target`'s
    /// tips. A commit `target` took by a fast-forward is one it pointed at too, so a single commit merged
    /// that way counts only once a check saw the branch ahead (``WorkspaceModel/wasAhead``).
    private func hasOwnCommits(_ branch: String, besides target: String) async throws -> Bool {
        let git = services.git
        let root = project.root
        // Newest first; the oldest entry is the branch's creation.
        let tips = try await git.reflogTips(of: branch, in: root).dropLast()
        guard !tips.isEmpty else { return false }
        let targetTips = Set(try await git.reflogTips(of: target, in: root))
        return tips.contains { !targetTips.contains($0) }
    }

    /// Removes a merged child as Delete does: teardown, its tabs retired, its folder to the trash, its branch
    /// at the purge while it still points at the merged tip and the parent's branch still holds it; a
    /// notice offers Undo.
    ///
    /// Everything is read again first; when it got commits or changes, holds agent-file edits not carried
    /// to its parent, its agent started working, a shell or the user's Merge or Delete holds it, or anything
    /// holds its folder, nothing is removed. From the last check on, the child counts as finishing, so a
    /// Merge or Delete of it waits.
    private func removeMerged(_ merged: MergedWorktree) async {
        let key = PathKey.normalized(merged.workspace.path)
        guard let app, !removingMergedChildren.contains(key) else { return }
        removingMergedChildren.insert(key)
        defer { removingMergedChildren.remove(key) }
        guard let steps = await removalSteps(of: merged) else { return }
        // Its merged agent files go to the parent before the folder does; git holds none of them, so edits a
        // carry did not take keep the child.
        if await agentFilesKeep(merged.workspace) { return }
        // Re-check after await: the agents may have started working, the parent changed, the user started a
        // Merge or Delete of it in Review, or the project closed.
        guard !Task.isCancelled, merged.mayStillGo else { return }
        await trash(merged, steps: steps, app: app)
    }

    /// Claims a merged child that passed every check, retires its tabs (their agents keep their last
    /// screens) and moves it to the trash; what went before a stop comes back.
    private func trash(_ merged: MergedWorktree, steps: [RemovalStep], app: AppStore) async {
        let child = merged.workspace
        let key = PathKey.normalized(child.path)
        let into = merged.target.name
        // No await since the last check: nothing of the user's has claimed it yet.
        finishingByUser.insert(key)
        defer { finishingByUser.remove(key) }
        let batch = UUID()
        // No await from the check to the removal: tabs retire only once the removal starts.
        retireTabs(at: [key], mergedInto: merged.target, batch: batch)
        let result = await removeWorktrees(
            plan: steps,
            preferences: app.preferences(for: project.root),
            trash: TrashRequest(root: worktreeLayout?.root, batch: batch, mergedInto: merged.target.branch)
        )
        app.trash.keep(result.trashed, batch: batch)
        if !result.stopped {
            noteWorkspaceDeleted(at: key, batch: app.trash.holds(batch) ? batch : nil, wasMerged: true)
        }
        await refreshGit()
        let undo = DeleteUndo(batch: batch, name: child.name)
        guard result.stopped else {
            notice = .removedMerged(title: "\(child.name) merged into \(into) · removed", into: into, undo: undo)
            return
        }
        // Nothing in the batch: nothing went to the trash.
        if let failures = await app.undoDelete(undo.batch), !failures.isEmpty {
            notice = Self.notRestored(undo.name, failures)
        } else {
            notice = .failure(
                title: "\(child.name) merged into \(into) · not removed",
                detail: "Delete it from Review."
            )
        }
        // It is back, or never went: its agents stay, stopped.
        await app.restoreRetiredTabs(batch: batch, in: [child.path])
    }

    /// Reads `merged` again as Delete would and returns the steps that remove it, `nil` when it changed
    /// since the check or anything there needs the user.
    private func removalSteps(of merged: MergedWorktree) async -> [RemovalStep]? {
        let context = RemovalContext(project: self, base: merged.target.branch)
        var snapshot: RemovalSnapshot
        do {
            // At a tip whose changes only are in the parent's branch, the snapshot counts it merged there.
            let mergedTip = merged.changesOnly ? merged.head : nil
            snapshot = try await context.snapshot(of: merged.workspace.path, mergedTip: mergedTip)
        } catch {
            Self.log.error("Reading a merged child failed: \(String(describing: error), privacy: .private)")
            return nil
        }
        // Only the child itself goes, on its own branch: a copy nested in it holds someone's work, and a
        // branch checked out there may be the user's.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == merged.head, member.mergedIntoBase, member.uniqueCommits == 0, member.busy.isEmpty,
            member.branch == merged.branch, merged.isOwnBranch, ownBranch(of: merged.workspace) == merged.branch
        else { return nil }
        // Its tip is in the parent's branch, but `branch -d` at the purge asks the main checkout's HEAD
        // and would keep it; the purge deletes it only while it still points at this tip and the parent's
        // branch still holds it.
        snapshot.squashedAtTip = true
        guard case .success(.steps(let steps)) = snapshot.plan(RemovalChoice(deleteBranch: .ifMerged)) else {
            return nil
        }
        return steps
    }

    // MARK: - Workspaces of several repositories

    /// Marks the projects of an agent's workspace of this folder of several repositories merged when each
    /// is wholly in its target, and removes the workspace when every project is clean on its own branch and
    /// its tabs hold only idle agents.
    ///
    /// It goes whole, as the agent's Delete does: one project's worktree removed alone would leave the
    /// workspace without it.
    private func checkMergedGroup(_ row: WorkspaceModel) async {
        let key = PathKey.normalized(row.path)
        guard row.createdBy == .agent, row.availability == .present, !finishingByUser.contains(key),
            let group = workspaceGroup(of: row)
        else { return }
        let members = groupMembers(of: row)
        // A project its store does not list yet is unknown: nothing is decided without it.
        guard !members.isEmpty, members.count == group.members.count else { return }
        var worktrees: [MergedWorktree] = []
        var anyOwnWork = false
        for member in members {
            guard !member.store.finishingByUser.contains(PathKey.normalized(member.worktree.path)),
                let (merged, ownWork) = await member.store.mergedWorktree(member.worktree)
            else { return }
            worktrees.append(merged)
            anyOwnWork = anyOwnWork || ownWork
        }
        // A project without commits of its own is in its target from the start; one with them decides.
        guard anyOwnWork else { return }
        for merged in worktrees where merged.workspace.mergedTip != merged.head {
            merged.workspace.markMerged(tip: merged.head, commit: merged.mergeCommit)
        }
        noteMergedInBacklog(row, commit: worktrees.lazy.compactMap(\.mergeCommit).first, wholeGroup: true)
        guard worktrees.allSatisfy({ $0.isClean && $0.isOwnBranch && !$0.workspace.cameBackFromTrash }),
            onlyIdleAgents(in: row)
        else { return }
        await removeMergedGroup(row, into: worktrees[0].target)
    }

    /// Removes a merged workspace of several repositories by the agent's Delete: every project read again,
    /// and work, a setup or anything Delete would ask about keeps it; a notice offers Undo.
    private func removeMergedGroup(_ row: WorkspaceModel, into target: MergeTarget) async {
        let key = PathKey.normalized(row.path)
        guard let review = review ?? app?.reviews?.store(for: self), !removingMergedChildren.contains(key) else {
            return
        }
        removingMergedChildren.insert(key)
        defer { removingMergedChildren.remove(key) }
        guard case .success(let facts) = await review.checkedGroupDelete(of: row) else { return }
        // Re-check after await: the agents may have started working, or the user started a Merge or Delete.
        guard !Task.isCancelled, workspaces.contains(where: { $0 === row }), onlyIdleAgents(in: row),
            !finishingByUser.contains(key), !review.isRunning
        else { return }
        // Review's notice is the removal's own: this project's notice tells it instead.
        let told = await review.holdingNotices {
            let shown = review.notice
            await review.runGroupDelete(facts, choice: facts.defaultChoice)
            let told = review.notice
            review.notice = shown
            return told
        }
        let into = target.name
        guard app?.workspaceGroups.contains(where: { $0.id == facts.group.id }) != true else {
            notice = .failure(title: "\(row.name) merged into \(into) · not removed", detail: "Delete it from Review.")
            return
        }
        let title = "\(row.name) merged into \(into) · removed"
        if case .deleted(_, _, _, _, let undo?)? = told {
            notice = .removedMerged(title: title, into: into, undo: undo)
        } else {
            notice = .done(title: title, detail: "")
        }
    }

    /// Undo on the notice of a merged child Drakkar removed, or of Clean up: brings the folders back.
    package func undoMergedRemoval(_ undo: DeleteUndo) async {
        guard let app else { return }
        guard let failures = await app.undoDelete(undo.batch) else {
            notice = .failure(
                title: "\(undo.name) not restored",
                detail: "Undo lasts 2 minutes; the folder is erased for good."
            )
            return
        }
        guard !failures.isEmpty else { return }
        notice = Self.notRestored(undo.name, failures)
    }

    private static func notRestored(_ name: String, _ failures: [RestoreFailure]) -> ProjectNotice {
        .failure(
            title: "\(name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }
}

@MainActor
extension MergedWorktree {
    /// True when the worktree may still go as checked: it stays idle and no Merge or Delete of the user's
    /// is on it.
    var mayStillGo: Bool {
        staysIdle && !store.finishingByUser.contains(PathKey.normalized(workspace.path))
    }

    /// True when the worktree is still listed on the same parent, its tabs hold only agents that do not
    /// work, and no setup or other removal runs in it.
    var staysIdle: Bool {
        store.workspaces.contains { $0 === workspace } && store.mergeTarget(of: workspace) == target
            && store.onlyIdleAgents(in: workspace) && !store.runsCommand(at: workspace.path)
    }
}
