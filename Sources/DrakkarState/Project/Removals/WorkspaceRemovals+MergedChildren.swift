import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension WorkspaceRemovals {
    // MARK: - Merged children

    /// Checks soon whether the agents' child workspaces that `refreshed` touches are merged into their
    /// parents: `refreshed` itself, its children, and for the main checkout the workspaces that merge
    /// into it.
    ///
    /// A child its agent asked for (``WorkspaceModel/createdBy``) whose branch got commits of its own
    /// and is now wholly in its parent's branch, or whose changes are there, shows "merged". When it is
    /// also clean, on its own branch and its tabs hold only agents that do not work, this Mac's host removes
    /// it as Delete would, with Undo (SEC-5's exception to GIT-3); once the user brought it back from the
    /// trash, it stays. The host reads git and runs the removal (``HostDeletes/hostDeletes``); the window tells
    /// what only it knows and shows what was found.
    func scheduleMergeChecks(after refreshed: [WorkspaceModel]) {
        // A project's worktrees and branches decide the workspaces of its folder, which the folder's store checks.
        owner?.scheduleGroupMergeChecks(after: refreshed)
        queueMergeChecks(of: refreshed.flatMap(mergeCandidates(after:)))
    }

    /// Checks soon the agents' workspaces of this folder of several repositories whose merge a member's
    /// `refreshed` worktrees or main checkout may decide.
    private func scheduleGroupMergeChecks(after refreshed: [WorkspaceModel]) {
        let rows = refreshed.flatMap { copy -> [WorkspaceModel] in
            if copy.isMain {
                return model.workspaces.filter { isMergeCandidate($0) && delegate?.mergeParent(of: $0) == nil }
            }
            guard let row = groups.groupWorkspace(withMemberAt: copy.path) else { return [] }
            return ([row] + model.children(of: row)).filter(isMergeCandidate)
        }
        queueMergeChecks(of: rows)
    }

    private func queueMergeChecks(of candidates: [WorkspaceModel]) {
        queueMergeChecks(candidates.map { PathKey.normalized($0.path) })
    }

    /// Checks the agent's child whose normalized path is `key`, if it is still listed.
    func checkMerged(childAt key: String) async {
        // Re-check after await: an earlier check may have removed it.
        guard let child = model.workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        await checkMerged(child)
    }

    /// Notes that the merge checks in line ran: what they found may free the Inbox's points.
    func mergeChecksEnded() {
        app?.inbox.noteAgentStatusChanged()
    }

    /// The agents' children whose merge `copy` changing may decide.
    private func mergeCandidates(after copy: WorkspaceModel) -> [WorkspaceModel] {
        if copy.isMain {
            return model.workspaces.filter { isMergeCandidate($0) && delegate?.mergeTarget(of: $0).isParent == false }
        }
        let own = isMergeCandidate(copy) ? [copy] : []
        return own + model.children(of: copy).filter(isMergeCandidate)
    }

    /// True for an agent's workspace whose merge this store checks.
    ///
    /// A workspace of a folder of several repositories is checked whole by the folder's store: one
    /// project's worktree removed alone would leave the workspace without that project.
    private func isMergeCandidate(_ workspace: WorkspaceModel) -> Bool {
        guard workspace.createdBy == .agent else { return false }
        return workspace.groupID == nil ? workspace.isWorkspace : groups.workspaceGroup(of: workspace) != nil
    }

    /// True when the tabs of `workspace` hold only what Drakkar may close by itself: agents that
    /// neither work nor wait for an answer, and processes that already ended.
    ///
    /// A shell may run the user's command, which nothing here can see, so one keeps the child.
    func onlyIdleAgents(in workspace: WorkspaceModel) -> Bool {
        model.tabs(for: workspace).allSatisfy { tab in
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
        guard let delegate, let review = delegate.openReview(), child.createdBy == .agent,
            child.availability == .present, !finishingByUser.contains(key)
        else { return }
        let group = groups.workspaceGroup(of: child)
        // A project's worktree of a workspace of several repositories goes only with the whole workspace.
        guard group != nil || (child.isWorkspace && child.groupID == nil && child.branch != nil) else { return }
        let request: MergedChildrenRequest
        do {
            if let group {
                // A project its store does not list yet is unknown: nothing is decided without it.
                let members = delegate.groupMembers(of: child)
                guard !members.isEmpty, members.count == group.members.count,
                    !members.contains(where: {
                        $0.store.removals.finishingByUser.contains(PathKey.normalized($0.worktree.path))
                    })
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
            guard let hostDeletes = delegate.hostDeletes else { return }
            answer = try await hostDeletes.mergedChildren(request)
        } catch {
            Self.log.error("Checking a merged child failed", error: error)
            return
        }
        take(answer, of: child, group: group)
    }

    /// The ask of the check of an agent's child of one repository, with what only the window knows of it.
    private func mergeCheck(of child: WorkspaceModel, review: ReviewStore) async throws -> MergedChildrenRequest {
        let delete = try await review.finish.deleteRequest(of: child, caller: "")
        let key = PathKey.normalized(child.path)
        let hold = removalHold(of: child, folders: [child.path], checking: [.finishing, .running, .onlyIdleAgents])
        let told = MergedChildTold(
            workspace: child.path,
            told: delete.told,
            idle: hold == nil,
            seenAhead: child.wasAhead ? [key] : []
        )
        return MergedChildrenRequest(project: model.project.root, layout: delete.layout, children: [told])
    }

    /// The ask of the check of an agent's workspace of this folder of several repositories, with what only the window
    /// knows of it.
    private func groupMergeCheck(
        of row: WorkspaceModel,
        group: WorkspaceGroup,
        members: [GroupMember],
        review: ReviewStore
    ) async throws -> MergedChildrenRequest {
        guard let app, let delegate else { throw CancellationError() }
        let delete = try await review.groupFinish.groupDeleteRequest(of: row, group: group, caller: "")
        let hold = removalHold(
            of: row,
            folders: [row.path] + members.map(\.worktree.path),
            group: group.id,
            checking: [.reviewBusy, .finishing, .running, .onlyIdleAgents]
        )
        let told = MergedChildTold(
            workspace: row.path,
            told: DeleteTold(
                name: row.name,
                toolName: delegate.toolName(of: row),
                mergedTip: nil,
                agentFilesBaseName: nil,
                preferences: app.preferencesApp.preferences(for: model.project.root),
                branchChoice: app.settings.defaultBranchChoice
            ),
            group: delete,
            idle: hold == nil,
            seenAhead: members.filter(\.worktree.wasAhead).map { PathKey.normalized($0.worktree.path) }
        )
        return MergedChildrenRequest(project: model.project.root, layout: watch.worktreeLayout, children: [told])
    }

    /// Marks what the host found merged, and that it saw ahead: the row says "merged", and Backlog moves the task on.
    private func take(_ answer: MergedChildrenAnswer, of child: WorkspaceModel, group: WorkspaceGroup?) {
        let models = app?.allModels ?? [model]
        let copy = { (key: String) -> WorkspaceModel? in
            models.lazy.compactMap { model in model.copies.first { PathKey.normalized($0.path) == key } }.first
        }
        for (key, ahead) in answer.ahead where ahead > 0 {
            copy(key)?.noteCommitsAhead()
        }
        if group == nil {
            let key = PathKey.normalized(child.path)
            child.notCarried = answer.merged.first { PathKey.normalized($0.worktree) == key }?.notCarried
        }
        for merged in answer.merged {
            guard let worktree = copy(PathKey.normalized(merged.worktree)), worktree.mergedTip != merged.tip else {
                continue
            }
            worktree.markMerged(tip: merged.tip, commit: merged.commit)
            if group == nil { delegate?.noteMergedInBacklog(worktree, commit: merged.commit, wholeGroup: false) }
        }
        guard group != nil, let first = answer.merged.first, model.workspaces.contains(where: { $0 === child }) else {
            return
        }
        delegate?.noteMergedInBacklog(child, commit: first.commit, wholeGroup: true)
    }

    /// Why the window keeps an agent's merged child when the host asks before its folders go; `nil` when it may go:
    /// it is still listed on the same target, its tabs hold only idle agents, and no setup, Merge or Delete runs there.
    func keepsMergedChild(_ workspace: WorkspaceModel, _ retiring: DeleteRetiring, into: MergeTarget)
        -> DeleteRefusal?
    {
        if retiring.group == nil, delegate?.mergeTarget(of: workspace).branch != into.branch {
            return DeleteRefusal(.targetChanged, of: workspace.name)
        }
        return removalHold(
            of: workspace,
            folders: retiring.folders,
            group: retiring.group,
            checking: [.reviewBusy, .finishing, .running, .onlyIdleAgents, .unsaved]
        )
        .map { DeleteRefusal($0, of: workspace.name) }
    }

    /// Undo on the notice of a merged child Drakkar removed, or of Clean up: brings the folders back.
    package func undoMergedRemoval(_ undo: DeleteUndo) async {
        guard let app else { return }
        guard let failures = await app.undoDelete(undo.batch) else {
            delegate?.notice = .failure(
                title: "\(undo.name) not restored",
                detail: "Undo lasts 2 minutes; the folder is erased for good."
            )
            return
        }
        guard !failures.isEmpty else { return }
        delegate?.notice = Self.notRestored(undo.name, failures)
    }

    static func notRestored(_ name: String, _ failures: [RestoreFailure]) -> ProjectNotice {
        .failure(
            title: "\(name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }
}
