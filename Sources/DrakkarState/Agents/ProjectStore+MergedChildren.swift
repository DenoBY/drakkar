import DrakkarCore
import DrakkarServices
import Foundation

/// One worktree of an agent's child workspace found merged: the workspace itself or, for a linked one,
/// one of its halves.
private struct MergedHalf {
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
    /// (SEC-5's exception to GIT-3).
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
            if !Task.isCancelled { self?.mergeCheckTask = nil }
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

    /// True for an agent's workspace whose merge this store checks. A workspace of a folder of several
    /// repositories is checked whole by the folder's store: one project's worktree removed alone would leave
    /// the workspace without that project.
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
                pane.exit != nil || (pane.kind == .claude && pane.isRunning && !pane.displayStatus.isBusy)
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
        // A workspace of several repositories goes only whole: one project's worktree removed alone would
        // leave the rest, or take the folder that holds them.
        guard child.createdBy == .agent, child.isWorkspace, child.groupID == nil, child.availability == .present,
            child.branch != nil, !finishingByUser.contains(PathKey.normalized(child.path))
        else { return }
        let link = app?.link(of: child)
        var halves: [MergedHalf] = []
        var anyOwnWork = false
        for (store, model) in mergeHalves(of: child, link: link) {
            guard let (half, ownWork) = await store.mergedHalf(model) else { return }
            halves.append(half)
            anyOwnWork = anyOwnWork || ownWork
        }
        // A branch without commits of its own holds nothing to merge: a child whose agent has not
        // committed yet, or one only synced with its parent or renamed.
        guard anyOwnWork, !halves.isEmpty else { return }
        for half in halves where half.workspace.mergedTip != half.head {
            half.workspace.markMerged(tip: half.head, commit: half.mergeCommit)
        }
        guard halves.allSatisfy({ $0.isClean && $0.isOwnBranch && $0.store.onlyIdleAgents(in: $0.workspace) }) else {
            return
        }
        await removeMerged(child, halves: halves, link: link)
    }

    /// The worktrees of `child` that a merge check reads, each in its open project; empty when a linked
    /// half's project is closed.
    private func mergeHalves(of child: WorkspaceModel, link: WorkspaceLink?) -> [(ProjectStore, WorkspaceModel)] {
        guard let link else { return [(self, child)] }
        var halves: [(ProjectStore, WorkspaceModel)] = [(self, child)]
        for member in link.others(than: child.path) {
            let key = PathKey.normalized(member.worktree)
            guard let store = projectStore(at: member.projectRoot),
                let model = store.workspaces.first(where: { PathKey.normalized($0.path) == key })
            else { return [] }
            halves.append((store, model))
        }
        return halves
    }

    /// The branch made for `workspace`, as its marker names it; `nil` before the inventory lists it.
    private func ownBranch(of workspace: WorkspaceModel) -> String? {
        let key = PathKey.normalized(workspace.path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }?.marker?.branch
    }

    /// Reads whether the parent's branch holds the branch of `workspace`, its commits or at least their
    /// changes, and whether it got commits of its own since it was made; `nil` when the parent's branch
    /// lacks some of it or git fails.
    private func mergedHalf(_ workspace: WorkspaceModel) async -> (MergedHalf, ownWork: Bool)? {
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
            var mergeCommit = head
            if hold != .inHistory {
                // Asked again at the commit read now: the branch may have moved since.
                guard case .changes(_, let targetTip) = try await self.hold(of: head, in: target.branch),
                    workspaces.contains(where: { $0 === workspace })
                else { return nil }
                mergeCommit = targetTip
            }
            let half = MergedHalf(
                store: self,
                workspace: workspace,
                branch: branch,
                target: target,
                head: head,
                mergeCommit: mergeCommit,
                isClean: status.changes.isEmpty,
                isOwnBranch: status.branch == branch && ownBranch(of: workspace) == branch
            )
            return (half, ownWork)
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

    /// Removes a merged child as Delete does: teardown, its tabs retired, its folders to the trash, its branch
    /// at the purge while it still points at the merged tip and the parent's branch still holds it; a
    /// notice offers Undo.
    ///
    /// Everything is read again first; when a half got commits or changes, holds agent-file edits not
    /// carried to its parent, its agent started working, a shell or the user's Merge or Delete holds it,
    /// or anything holds its folder, nothing is removed.
    /// From the last check on, the child counts as finishing, so a Merge or Delete of it waits.
    private func removeMerged(_ child: WorkspaceModel, halves: [MergedHalf], link: WorkspaceLink?) async {
        guard let app, !removingMergedChildren.contains(PathKey.normalized(child.path)) else { return }
        let key = PathKey.normalized(child.path)
        removingMergedChildren.insert(key)
        defer { removingMergedChildren.remove(key) }
        var plans: [(MergedHalf, [RemovalStep])] = []
        for half in halves {
            guard let steps = await half.store.removalSteps(of: half) else { return }
            plans.append((half, steps))
        }
        // Their merged agent files go to the parents before the folders do; git holds none of them, so
        // edits a carry did not take keep the child.
        for half in halves where await half.store.agentFilesKeep(half.workspace) { return }
        // Re-check after await: the agents may have started working, the link or the parents changed, the
        // user started a Merge or Delete of it in Review, or the project closed.
        guard !Task.isCancelled, plans.allSatisfy({ $0.0.mayStillGo }), app.link(of: child)?.id == link?.id
        else { return }
        await trash(child, plans: plans, link: link, app: app)
    }

    /// Claims the halves of a merged child that passed every check, retires their tabs (their agents keep
    /// their last screens) and moves them to the trash under one batch.
    ///
    /// A linked child is unlinked first, as Delete both does. When a half stops, the halves that went
    /// come back and the child stays linked: it reads "not removed", as when nothing went.
    private func trash(
        _ child: WorkspaceModel,
        plans: [(MergedHalf, [RemovalStep])],
        link: WorkspaceLink?,
        app: AppStore
    ) async {
        let halves = plans.map(\.0)
        let into = halves[0].target.name
        let notRemoved = ProjectNotice.failure(
            title: "\(child.name) merged into \(into) · not removed",
            detail: "Delete it from Review."
        )
        // No await since the last check: nothing of the user's has claimed a half yet.
        for half in halves {
            half.store.finishingByUser.insert(PathKey.normalized(half.workspace.path))
        }
        defer {
            for half in halves {
                half.store.finishingByUser.remove(PathKey.normalized(half.workspace.path))
            }
        }
        if let link {
            await app.unlink(link.id)
            // Re-check after await: an agent may have started working in a half, a shell opened there,
            // or its parent changed.
            guard halves.allSatisfy(\.staysIdle) else {
                await app.relink(link)
                notice = notRemoved
                return
            }
        }
        // One batch for every half: one Undo brings the whole child back.
        let batch = UUID()
        // No await from the check to the first removal: tabs retire only once the removal starts.
        for half in halves {
            half.store.retireTabs(at: [PathKey.normalized(half.workspace.path)], mergedInto: half.target, batch: batch)
        }
        var stopped = false
        for (half, steps) in plans {
            let store = half.store
            let result = await store.removeWorktrees(
                plan: steps,
                preferences: app.preferences(for: store.project.root),
                trash: TrashRequest(root: store.worktreeLayout?.root, batch: batch, mergedInto: half.target.branch)
            )
            app.trash.keep(result.trashed, batch: batch, link: link)
            await store.refreshGit()
            if result.stopped {
                stopped = true
                break
            }
        }
        let undo = DeleteUndo(batch: batch, name: child.name)
        guard stopped else {
            notice = .removedMerged(title: "\(child.name) merged into \(into) · removed", undo: undo)
            return
        }
        await restoreAfterStop(undo, link: link, app: app, notRemoved: notRemoved)
        // The halves are back, or never went: their agents stay, stopped.
        app.restoreRetiredTabs(batch: batch, in: halves.map(\.workspace.path))
    }

    /// Brings back the halves of a merged child that went before another stopped, and links it again.
    private func restoreAfterStop(_ undo: DeleteUndo, link: WorkspaceLink?, app: AppStore, notRemoved: ProjectNotice)
        async
    {
        // Nothing in the batch: no half went to the trash.
        guard let failures = await app.undoDelete(undo.batch) else {
            if let link { await app.relinkIfWhole(link) }
            notice = notRemoved
            return
        }
        notice = failures.isEmpty ? notRemoved : Self.notRestored(undo.name, failures)
    }

    /// Reads `half` again as Delete would and returns the steps that remove it, `nil` when it changed
    /// since the check or anything there needs the user.
    private func removalSteps(of half: MergedHalf) async -> [RemovalStep]? {
        let context = RemovalContext(project: self, base: half.target.branch)
        var snapshot: RemovalSnapshot
        do {
            // At a tip whose changes only are in the parent's branch, the snapshot counts it merged there.
            let mergedTip = half.changesOnly ? half.head : nil
            snapshot = try await context.snapshot(of: half.workspace.path, mergedTip: mergedTip)
        } catch {
            Self.log.error("Reading a merged child failed: \(String(describing: error), privacy: .private)")
            return nil
        }
        // Only the child itself goes, on its own branch: a copy nested in it holds someone's work, and a
        // branch checked out there may be the user's.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == half.head, member.mergedIntoBase, member.uniqueCommits == 0, member.busy.isEmpty,
            member.branch == half.branch, half.isOwnBranch, ownBranch(of: half.workspace) == half.branch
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
        var halves: [MergedHalf] = []
        var anyOwnWork = false
        for member in members {
            guard !member.store.finishingByUser.contains(PathKey.normalized(member.worktree.path)),
                let (half, ownWork) = await member.store.mergedHalf(member.worktree)
            else { return }
            halves.append(half)
            anyOwnWork = anyOwnWork || ownWork
        }
        // A project without commits of its own is in its target from the start; one with them decides.
        guard anyOwnWork else { return }
        for half in halves where half.workspace.mergedTip != half.head {
            half.workspace.markMerged(tip: half.head, commit: half.mergeCommit)
        }
        guard halves.allSatisfy({ $0.isClean && $0.isOwnBranch }), onlyIdleAgents(in: row) else { return }
        await removeMergedGroup(row, into: halves[0].target)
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
        let shown = review.notice
        await review.runGroupDelete(facts, choice: facts.defaultChoice)
        let told = review.notice
        review.notice = shown
        let into = target.name
        guard app?.workspaceGroups.contains(where: { $0.id == facts.group.id }) != true else {
            notice = .failure(title: "\(row.name) merged into \(into) · not removed", detail: "Delete it from Review.")
            return
        }
        let title = "\(row.name) merged into \(into) · removed"
        if case .deleted(_, _, _, _, let undo?)? = told {
            notice = .removedMerged(title: title, undo: undo)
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
extension MergedHalf {
    /// True when the half may still go as checked: it stays idle and no Merge or Delete of the user's
    /// is on it.
    var mayStillGo: Bool {
        staysIdle && !store.finishingByUser.contains(PathKey.normalized(workspace.path))
    }

    /// True when the half is still listed on the same parent, its tabs hold only agents that do not
    /// work, and no setup or other removal runs in it.
    var staysIdle: Bool {
        store.workspaces.contains { $0 === workspace } && store.mergeTarget(of: workspace) == target
            && store.onlyIdleAgents(in: workspace) && !store.runsCommand(at: workspace.path)
    }
}
