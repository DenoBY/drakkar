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
    let isClean: Bool
}

extension ProjectStore {
    // MARK: - Merged children

    /// Checks soon whether the agents' child workspaces that `refreshed` touches are merged into their
    /// parents: `refreshed` itself, its children, and for the main checkout the workspaces that merge
    /// into it.
    ///
    /// A child its agent asked for (``WorkspaceModel/createdBy``) whose branch moved since it was made
    /// and is now wholly in its parent's branch shows "merged". When it is also clean and its agent does
    /// not work, Drakkar removes it as Delete would, with Undo (SEC-5's exception to GIT-3).
    func scheduleMergeChecks(after refreshed: [WorkspaceModel]) {
        let candidates = refreshed.flatMap(mergeCandidates(after:))
        guard !candidates.isEmpty else { return }
        pendingMergeChecks.formUnion(candidates.map { PathKey.normalized($0.path) })
        guard mergeCheckTask == nil else { return }
        mergeCheckTask = Task { [weak self] in
            while let self, !self.pendingMergeChecks.isEmpty {
                let keys = self.pendingMergeChecks
                self.pendingMergeChecks = []
                for key in keys {
                    // Re-check after await: an earlier check may have removed it.
                    guard let child = self.workspaces.first(where: { PathKey.normalized($0.path) == key }) else {
                        continue
                    }
                    await self.checkMerged(child)
                }
            }
            self?.mergeCheckTask = nil
        }
    }

    /// The agents' children whose merge `copy` changing may decide.
    private func mergeCandidates(after copy: WorkspaceModel) -> [WorkspaceModel] {
        if copy.isMain {
            return workspaces.filter { $0.createdBy == .agent && !mergeTarget(of: $0).isParent }
        }
        let own = copy.createdBy == .agent && copy.isWorkspace ? [copy] : []
        return own + children(of: copy).filter { $0.createdBy == .agent }
    }

    /// True when an agent in a tab of `workspace` works or waits for an answer.
    func agentWorks(in workspace: WorkspaceModel) -> Bool {
        tabs(for: workspace).contains(where: \.isBusy)
    }

    /// Marks an agent's child workspace merged when its branch is wholly in its parent's, and removes it
    /// when nothing there can be lost.
    private func checkMerged(_ child: WorkspaceModel) async {
        guard child.createdBy == .agent, child.isWorkspace, child.availability == .present, child.branch != nil,
            !finishingByUser.contains(PathKey.normalized(child.path))
        else { return }
        let link = app?.link(of: child)
        var halves: [MergedHalf] = []
        var anyMoved = false
        for (store, model) in mergeHalves(of: child, link: link) {
            guard let (half, moved) = await store.mergedHalf(model) else { return }
            halves.append(half)
            anyMoved = anyMoved || moved
        }
        // A branch that never moved holds nothing to merge: a child whose agent has not committed yet.
        guard anyMoved, !halves.isEmpty else { return }
        for half in halves where half.workspace.mergedTip != half.head {
            half.workspace.markMerged(tip: half.head)
        }
        guard halves.allSatisfy(\.isClean), !halves.contains(where: { $0.store.agentWorks(in: $0.workspace) }) else {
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

    /// Reads whether the branch of `workspace` is wholly in its parent's and whether it moved since it
    /// was made; `nil` when it is not in the parent's branch or git fails.
    private func mergedHalf(_ workspace: WorkspaceModel) async -> (MergedHalf, moved: Bool)? {
        guard let branch = workspace.branch else { return nil }
        let target = mergeTarget(of: workspace)
        let git = services.git
        let root = project.root
        do {
            // The commits ahead of the parent, as the row counts them; none means it is in the parent's branch.
            let ahead = try await git.commitCount("\(target.branch)..\(branch)", in: root)
            // Re-check after await: the workspace may have been removed meanwhile.
            guard workspaces.contains(where: { $0 === workspace }) else { return nil }
            if mergeTarget(of: workspace) == target { workspace.update(commitsAhead: ahead) }
            guard ahead == 0 else { return nil }
            let moved = try await git.branchMoved(branch, in: root)
            let inside = inventory.map { nested(in: $0, of: workspace.path) } ?? []
            let status = try await git.status(in: workspace.path).excluding(nested: inside)
            guard let head = status.head, workspaces.contains(where: { $0 === workspace }) else { return nil }
            workspace.update(uncommitted: status.changes.count)
            let half = MergedHalf(
                store: self,
                workspace: workspace,
                branch: branch,
                target: target,
                head: head,
                isClean: status.changes.isEmpty
            )
            return (half, moved)
        } catch {
            Self.log.error("Checking a merged child failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Removes a merged child as Delete does: teardown, its tabs, its folders to the trash, its branch
    /// at the purge while it still points at the merged tip; a notice offers Undo.
    ///
    /// Everything is read again first; when a half got commits or changes, its agent started working
    /// or anything holds its folder, nothing is removed.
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
        // Re-check after await: the agents may have started working, the link or the parents changed, or
        // the user started a Merge or Delete of it in Review.
        guard
            plans.allSatisfy({ plan in
                plan.0.store.workspaces.contains { $0 === plan.0.workspace }
                    && !plan.0.store.agentWorks(in: plan.0.workspace)
                    && !plan.0.store.finishingByUser.contains(PathKey.normalized(plan.0.workspace.path))
                    && plan.0.store.mergeTarget(of: plan.0.workspace) == plan.0.target
            }),
            app.link(of: child)?.id == link?.id
        else { return }
        for half in halves {
            for tab in half.store.tabs(for: half.workspace) {
                half.store.removeTab(tab)
            }
        }
        if let link { await app.unlink(link.id) }
        // One batch for every half: one Undo brings the whole child back.
        let batch = UUID()
        var removed = true
        for (half, steps) in plans {
            let store = half.store
            let result = await store.services.worktrees.remove(
                plan: steps,
                in: store.project.root,
                preferences: app.preferences(for: store.project.root),
                trash: TrashRequest(root: store.worktreeLayout?.root, batch: batch)
            )
            app.trash.keep(result.trashed, batch: batch, link: link)
            removed = removed && !result.stopped
            await store.refreshGit()
        }
        let name = child.name
        let into = halves[0].target.name
        if removed {
            notice = .removedMerged(
                title: "\(name) merged into \(into) · removed",
                undo: DeleteUndo(batch: batch, name: name)
            )
        } else {
            notice = .failure(title: "\(name) merged into \(into) · not removed", detail: "Delete it from Review.")
        }
    }

    /// Reads `half` again as Delete would and returns the steps that remove it, `nil` when it changed
    /// since the check or anything there needs the user.
    private func removalSteps(of half: MergedHalf) async -> [RemovalStep]? {
        let context = RemovalContext(project: self, base: half.target.branch)
        var snapshot: RemovalSnapshot
        do {
            snapshot = try await context.snapshot(of: half.workspace.path, mergedTip: nil)
        } catch {
            Self.log.error("Reading a merged child failed: \(String(describing: error), privacy: .private)")
            return nil
        }
        // Only the child itself goes: a copy nested in it holds someone's work.
        guard snapshot.members.count == 1, let member = snapshot.targetMember, member.uncommitted.isEmpty,
            member.head == half.head, member.mergedIntoBase, member.uniqueCommits == 0, member.busy.isEmpty,
            member.branch == half.branch
        else { return nil }
        // Its tip is in the parent's branch, but `branch -d` at the purge asks the main checkout's HEAD
        // and would keep it; the purge deletes it only while it still points at this tip.
        snapshot.squashedAtTip = true
        guard case .success(.steps(let steps)) = snapshot.plan(RemovalChoice(deleteBranch: .ifMerged)) else {
            return nil
        }
        return steps
    }

    /// Undo on the notice of a merged child Drakkar removed: brings its folders back.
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
