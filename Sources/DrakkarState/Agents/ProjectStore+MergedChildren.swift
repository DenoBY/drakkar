import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// An agent's merged child this Mac's host is removing, whose tabs the window retired at its ask.
struct RemovingMerged {
    /// Its name in the notice.
    var name: String
    /// The name of where it merged, as the window names it.
    var into: String
    /// The trash batch of the removal.
    var batch: UUID
    /// The folders whose tabs retired for it.
    var folders: [URL]
    /// The record of the workspace of several repositories, with its row; `nil` for any other workspace.
    var group: (record: WorkspaceGroup, row: WorkspaceModel)?
}

extension ProjectStore {
    // MARK: - Merged children

    /// Checks soon whether the agents' child workspaces that `refreshed` touches are merged into their
    /// parents: `refreshed` itself, its children, and for the main checkout the workspaces that merge
    /// into it.
    ///
    /// A child its agent asked for (``WorkspaceModel/createdBy``) whose branch got commits of its own
    /// and is now wholly in its parent's branch, or whose changes are there, shows "merged". When it is
    /// also clean, on its own branch and its tabs hold only agents that do not work, this Mac's host removes
    /// it as Delete would, with Undo (SEC-5's exception to GIT-3); once the user brought it back from the
    /// trash, it stays. The host reads git and runs the removal (``AppStore/hostDeletes``); the window tells
    /// what only it knows and shows what was found.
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
        guard !isClosed, !candidates.isEmpty else { return }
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

    /// Asks this Mac's host whether an agent's child workspace is merged, telling what only the window knows, and
    /// marks what it found; the host removes the child when it may go and tells how that ended.
    private func checkMerged(_ child: WorkspaceModel) async {
        let key = PathKey.normalized(child.path)
        guard let app, let review = review ?? app.reviews?.store(for: self), child.createdBy == .agent,
            child.availability == .present, !finishingByUser.contains(key)
        else { return }
        let group = workspaceGroup(of: child)
        // A project's worktree of a workspace of several repositories goes only with the whole workspace.
        guard group != nil || (child.isWorkspace && child.groupID == nil && child.branch != nil) else { return }
        let request: MergedChildrenRequest
        do {
            if let group {
                // A project its store does not list yet is unknown: nothing is decided without it.
                let members = groupMembers(of: child)
                guard !members.isEmpty, members.count == group.members.count,
                    !members.contains(where: { $0.store.finishingByUser.contains(PathKey.normalized($0.worktree.path)) }
                    )
                else { return }
                request = try await groupMergeCheck(of: child, group: group, members: members, review: review)
            } else {
                request = try await mergeCheck(of: child, review: review)
            }
        } catch {
            Self.log.error("Checking a merged child failed", error: error)
            return
        }
        let answer: MergedChildrenAnswer
        do {
            answer = try await app.hostDeletes(of: self).mergedChildren(request)
        } catch {
            Self.log.error("Checking a merged child failed", error: error)
            return
        }
        take(answer, of: child, group: group)
    }

    /// The ask of the check of an agent's child of one repository, with what only the window knows of it.
    private func mergeCheck(of child: WorkspaceModel, review: ReviewStore) async throws -> MergedChildrenRequest {
        let delete = try await review.deleteRequest(of: child, caller: "")
        let key = PathKey.normalized(child.path)
        let told = MergedChildTold(
            workspace: child.path,
            told: delete.told,
            idle: onlyIdleAgents(in: child) && !runsCommand(at: child.path) && !finishingByUser.contains(key),
            seenAhead: child.wasAhead ? [key] : []
        )
        return MergedChildrenRequest(project: project.root, layout: delete.layout, children: [told])
    }

    /// The ask of the check of an agent's workspace of this folder of several repositories, with what only the window
    /// knows of it.
    private func groupMergeCheck(
        of row: WorkspaceModel,
        group: WorkspaceGroup,
        members: [GroupMember],
        review: ReviewStore
    ) async throws -> MergedChildrenRequest {
        guard let app else { throw CancellationError() }
        let delete = try await review.groupDeleteRequest(of: row, group: group, caller: "")
        let key = PathKey.normalized(row.path)
        let folders = [row.path] + members.map(\.worktree.path)
        let busy =
            review.isRunning || finishingByUser.contains(key) || isAddingProject(to: group.id)
            || folders.contains { folder in app.allStores.contains { $0.runsCommand(at: folder) } }
        let told = MergedChildTold(
            workspace: row.path,
            told: DeleteTold(
                name: row.name,
                toolName: toolName(of: row),
                mergedTip: nil,
                agentFilesBaseName: nil,
                preferences: app.preferences(for: project.root),
                branchChoice: app.settings.defaultBranchChoice
            ),
            group: delete,
            idle: onlyIdleAgents(in: row) && !busy,
            seenAhead: members.filter(\.worktree.wasAhead).map { PathKey.normalized($0.worktree.path) }
        )
        return MergedChildrenRequest(project: project.root, layout: worktreeLayout, children: [told])
    }

    /// Marks what the host found merged, and that it saw ahead: the row says "merged", and Backlog moves the task on.
    private func take(_ answer: MergedChildrenAnswer, of child: WorkspaceModel, group: WorkspaceGroup?) {
        let stores = app?.allStores ?? [self]
        let model = { (key: String) -> WorkspaceModel? in
            stores.lazy.compactMap { store in store.copies.first { PathKey.normalized($0.path) == key } }.first
        }
        for (key, ahead) in answer.ahead where ahead > 0 {
            model(key)?.noteCommitsAhead()
        }
        for merged in answer.merged {
            guard let worktree = model(PathKey.normalized(merged.worktree)), worktree.mergedTip != merged.tip else {
                continue
            }
            worktree.markMerged(tip: merged.tip, commit: merged.commit)
            if group == nil { noteMergedInBacklog(worktree, commit: merged.commit) }
        }
        guard group != nil, let first = answer.merged.first, workspaces.contains(where: { $0 === child }) else {
            return
        }
        noteMergedInBacklog(child, commit: first.commit, wholeGroup: true)
    }

    /// Why the window keeps an agent's merged child when the host asks before its folders go; `nil` when it may go:
    /// it is still listed on the same target, its tabs hold only idle agents, and no setup, Merge or Delete runs there.
    func keepsMergedChild(_ workspace: WorkspaceModel, _ retiring: DeleteRetiring, into: MergeTarget) -> String? {
        let key = PathKey.normalized(workspace.path)
        if finishingByUser.contains(key) || review?.isRunning == true {
            return "It is being merged or removed right now."
        }
        if retiring.group == nil, mergeTarget(of: workspace).branch != into.branch {
            return "Where it merges changed meanwhile."
        }
        if let group = retiring.group, isAddingProject(to: group) {
            return "A project is being added to it. Try again once that is done."
        }
        guard onlyIdleAgents(in: workspace) else { return "An agent in it is working, or a tab holds a shell." }
        if let reason = app?.unsavedRefusal(at: Set(retiring.folders.map(PathKey.normalized))) { return reason }
        let stores = app?.allStores ?? [self]
        if retiring.folders.contains(where: { folder in stores.contains { $0.runsCommand(at: folder) } }) {
            return "Its setup is running. Try again once it ends."
        }
        return nil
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

    static func notRestored(_ name: String, _ failures: [RestoreFailure]) -> ProjectNotice {
        .failure(
            title: "\(name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }
}

// This Mac's host removes an agent's merged child once the window agreed at its ask before the folders go
// (``AppStore/answer(_:)``): the window retires the tabs, and shows how it ended with Undo.
extension AppStore {
    /// Answers the host before the folders of a merged child go: retires their tabs, or keeps it for what only the
    /// window knows.
    func answerMergedChild(_ retiring: DeleteRetiring, into: MergeTarget) async {
        // A project the window has not open holds no tab of it.
        guard let project = projectOrMember(at: retiring.project) else {
            return await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
        }
        var kept: String? = "It is no longer listed."
        if let workspace = project.workspace(at: retiring.workspace) {
            kept = project.keepsMergedChild(workspace, retiring, into: into)
            if kept == nil {
                let key = PathKey.normalized(workspace.path)
                let target = project.mergeTarget(of: workspace)
                let record = retiring.group.flatMap { id in workspaceGroups.first { $0.id == id } }
                // Being removed now: a Merge or Delete of it waits for the outcome.
                project.finishingByUser.insert(key)
                project.removingMerged[key] = RemovingMerged(
                    name: workspace.name,
                    // A workspace of several repositories goes into each project's own target: the host's names it.
                    into: retiring.group == nil ? target.name : into.name,
                    batch: retiring.batch,
                    folders: retiring.folders,
                    group: record.map { ($0, workspace) }
                )
                if retiring.group == nil {
                    project.retireTabs(at: [key], batch: retiring.batch)
                } else {
                    retireGroup(Set(retiring.folders.map(PathKey.normalized)), batch: retiring.batch)
                }
            }
        }
        await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, kept: kept))
    }

    /// Shows how the host's removal of a merged child ended, once the window retired its tabs: the notice with Undo,
    /// or, when a step stopped it and the host brought it back, why it stays.
    func takeMerged(_ ended: DeleteEnded) async {
        guard let project = projectOrMember(at: ended.project) else { return }
        // Carried before the folder went or the child stayed, as the window's own check carried with its notice.
        if let carried = ended.carried {
            project.showCarry(carried.carry, of: ended.workspace, name: ended.name, base: carried.base)
        }
        let key = PathKey.normalized(ended.workspace)
        // Kept before the ask, or by another client: nothing of it was retired here.
        guard let asked = project.removingMerged.removeValue(forKey: key) else { return }
        project.finishingByUser.remove(key)
        guard case .removed(let result, let batch) = ended.outcome else {
            // Kept after its tabs retired: its agents are stopped agents there again.
            await restoreRetiredTabs(batch: asked.batch, in: asked.folders)
            return
        }
        if let group = asked.group, let removal = ended.group {
            return await takeMergedGroup(removal, of: group.row, record: group.record, asked: asked, in: project)
        }
        let undo = DeleteUndo(batch: batch, name: asked.name)
        if !result.stopped {
            trash.keepElsewhere(result.trashed, batch: batch)
            project.noteWorkspaceDeleted(at: key, batch: trash.keeps(batch) ? batch : nil, wasMerged: true)
            project.review?.forgetRemoved(result)
        }
        await project.refreshGit()
        guard result.stopped else {
            project.notice = .removedMerged(
                title: "\(asked.name) merged into \(asked.into) · removed",
                into: asked.into,
                undo: undo
            )
            return
        }
        // The host brought back what went before the stop.
        if let failures = ended.notRestored, !failures.isEmpty {
            project.notice = ProjectStore.notRestored(asked.name, failures)
        } else {
            project.notice = .failure(
                title: "\(asked.name) merged into \(asked.into) · not removed",
                detail: "Delete it from Review."
            )
        }
        // It is back, or never went: its agents stay, stopped.
        await restoreRetiredTabs(batch: batch, in: asked.folders)
    }

    /// Shows how the host's removal of a merged workspace of several repositories ended: Review's notice of the Delete
    /// is the removal's own, this project's notice tells it instead.
    private func takeMergedGroup(
        _ removal: GroupRemoval,
        of row: WorkspaceModel,
        record: WorkspaceGroup,
        asked: RemovingMerged,
        in project: ProjectStore
    ) async {
        guard let review = project.review ?? reviews?.store(for: project) else { return }
        let told = await review.holdingNotices {
            let shown = review.notice
            await review.show(removal, of: row, group: record, retired: asked.folders)
            let told = review.notice
            review.notice = shown
            return told
        }
        let title = "\(asked.name) merged into \(asked.into) · removed"
        if removal.group != nil {
            project.notice = .failure(
                title: "\(asked.name) merged into \(asked.into) · not removed",
                detail: "Delete it from Review."
            )
        } else if case .deleted(_, _, _, _, let undo?)? = told {
            project.notice = .removedMerged(title: title, into: asked.into, undo: undo)
        } else {
            project.notice = .done(title: title, detail: "")
        }
    }
}
