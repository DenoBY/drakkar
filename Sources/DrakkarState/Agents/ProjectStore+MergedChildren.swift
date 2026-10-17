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
        let candidates = refreshed.flatMap(mergeCandidates(after:))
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
            return workspaces.filter { $0.createdBy == .agent && !mergeTarget(of: $0).isParent }
        }
        let own = copy.createdBy == .agent && copy.isWorkspace ? [copy] : []
        return own + children(of: copy).filter { $0.createdBy == .agent }
    }

    /// True when the tabs of `workspace` hold only what Drakkar may close by itself: agents that
    /// neither work nor wait for an answer, and processes that already ended.
    ///
    /// A shell may run the user's command, which nothing here can see, so one keeps the child.
    func onlyIdleAgents(in workspace: WorkspaceModel) -> Bool {
        tabs(for: workspace).allSatisfy { tab in
            tab.orderedPanes.allSatisfy { pane in
                pane.exit != nil || (pane.kind == .claude && !pane.displayStatus.isBusy)
            }
        }
    }

    /// Marks an agent's child workspace merged when its branch is wholly in its parent's, and removes it
    /// when nothing there can be lost.
    private func checkMerged(_ child: WorkspaceModel) async {
        guard child.createdBy == .agent, child.isWorkspace, child.availability == .present, child.branch != nil,
            !finishingByUser.contains(PathKey.normalized(child.path))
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

    /// Removes a merged child as Delete does: teardown, its tabs, its folders to the trash, its branch
    /// at the purge while it still points at the merged tip and the parent's branch still holds it; a
    /// notice offers Undo.
    ///
    /// Everything is read again first; when a half got commits or changes, its agent started working,
    /// a shell or the user's Merge or Delete holds it, or anything holds its folder, nothing is removed.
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
        // Re-check after await: the agents may have started working, the link or the parents changed, the
        // user started a Merge or Delete of it in Review, or the project closed.
        guard !Task.isCancelled, plans.allSatisfy({ $0.0.mayStillGo }), app.link(of: child)?.id == link?.id
        else { return }
        await trash(child, plans: plans, link: link, app: app)
    }

    /// Claims the halves of a merged child that passed every check, closes their tabs and moves them
    /// to the trash under one batch.
    ///
    /// A linked child is unlinked first, as Delete both does, and linked again when none of it went.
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
        for half in halves {
            for tab in half.store.tabs(for: half.workspace) {
                half.store.removeTab(tab)
            }
        }
        if let link {
            await app.unlink(link.id)
            // Re-check after await: a tab may have opened in the child, or an agent started there.
            guard halves.allSatisfy(\.stayedClosed) else {
                await app.relink(link)
                notice = notRemoved
                return
            }
        }
        // One batch for every half: one Undo brings the whole child back.
        let batch = UUID()
        var gone = 0
        var stayed: String?
        for (half, steps) in plans {
            let store = half.store
            let result = await store.services.worktrees.remove(
                plan: steps,
                in: store.project.root,
                preferences: app.preferences(for: store.project.root),
                trash: TrashRequest(root: store.worktreeLayout?.root, batch: batch, mergedInto: half.target.branch)
            )
            app.trash.keep(result.trashed, batch: batch, link: link)
            store.noteWorkspaceRemoved()
            await store.refreshGit()
            // The other half stays too: a pair loses at most one half to a stop.
            if result.stopped {
                stayed = Self.stayedNote(of: half, result: result)
                break
            }
            gone += 1
        }
        if gone == 0, let link { await app.relink(link) }
        notice = Self.mergedRemovalNotice(
            child: child.name,
            into: into,
            gone: gone,
            stayed: stayed,
            undo: DeleteUndo(batch: batch, name: child.name)
        )
    }

    /// The notice of a merged child's removal: removed with Undo, not removed, or, for a linked child
    /// whose second half stopped, removed in part with Undo of the half that went.
    ///
    /// - Parameters:
    ///   - child: The child's name.
    ///   - into: The name of the branch it merged into.
    ///   - gone: How many halves went before one stopped, or all of them.
    ///   - stayed: Why the half that stopped stays; `nil` when none stopped.
    ///   - undo: Undo of the batch the halves that went are in.
    /// - Returns: The notice; it offers Undo whenever a half went.
    static func mergedRemovalNotice(
        child: String,
        into: String,
        gone: Int,
        stayed: String?,
        undo: DeleteUndo
    ) -> ProjectNotice {
        guard let stayed else {
            return .removedMerged(title: "\(child) merged into \(into) · removed", detail: nil, undo: undo)
        }
        guard gone > 0 else {
            return .failure(title: "\(child) merged into \(into) · not removed", detail: "Delete it from Review.")
        }
        return .removedMerged(title: "\(child) merged into \(into) · removed in part", detail: stayed, undo: undo)
    }

    /// Why the linked half `half` stays after its removal stopped: its repository and git's reason.
    private static func stayedNote(of half: MergedHalf, result: RemovalResult) -> String {
        let reason = result.steps.last(where: \.failed).flatMap { step -> String? in
            if case .failed(let reason) = step.outcome { return reason }
            return nil
        }
        let stays = "Its copy in \(half.store.project.name) stays"
        return reason.map { "\(stays): \($0). Delete it from Review." } ?? "\(stays). Delete it from Review."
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
        notice = .failure(
            title: "\(undo.name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }
}

@MainActor
extension MergedHalf {
    /// True when the half may still go as checked: listed on the same parent, its tabs holding only
    /// agents that do not work, and no Merge or Delete of the user's on it.
    var mayStillGo: Bool {
        isListed && store.onlyIdleAgents(in: workspace)
            && !store.finishingByUser.contains(PathKey.normalized(workspace.path))
    }

    /// True when the half, its tabs closed, is still listed on the same parent and no tab opened again.
    var stayedClosed: Bool {
        isListed && store.tabs(for: workspace).isEmpty
    }

    private var isListed: Bool {
        store.workspaces.contains { $0 === workspace } && store.mergeTarget(of: workspace) == target
    }
}
