import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

// This Mac's host removes an agent's merged child once the window agreed at its ask before the folders go
// (``HostDeletes/answer(_:)``): the window retires the tabs, and shows how it ended with Undo.
extension HostDeletes {
    /// Answers the host before the folders of a merged child go: retires their tabs, or keeps it for what only the
    /// window knows.
    func answerMergedChild(_ retiring: DeleteRetiring, into: MergeTarget) async {
        // A project the window has not open holds no tab of it.
        guard let project = appWindows.projectOrMember(at: retiring.project) else {
            return await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
        }
        var kept: DeleteRefusal? = DeleteRefusal(.gone, of: retiring.name)
        if let workspace = project.workspace(at: retiring.workspace) {
            kept = project.removals.keepsMergedChild(workspace, retiring, into: into)
            if kept == nil {
                let key = PathKey.normalized(workspace.path)
                let target = project.mergeTarget(of: workspace)
                let record = retiring.group.flatMap { id in workspaceGroups.all.first { $0.id == id } }
                // Being removed now: a Merge or Delete of it waits for the outcome.
                project.removals.finishingByUser.insert(key)
                project.removals.removingMerged[key] = RemovingMerged(
                    name: workspace.name,
                    // A workspace of several repositories goes into each project's own target: the host's names it.
                    into: retiring.group == nil ? target.name : into.name,
                    batch: retiring.batch,
                    folders: retiring.folders,
                    group: record.map { ($0, workspace) }
                )
                if retiring.group == nil {
                    project.tabState.retireTabs(at: [key], batch: retiring.batch)
                } else {
                    retireGroup(Set(retiring.folders.map(PathKey.normalized)), batch: retiring.batch)
                }
            }
        }
        await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, refusal: kept))
    }

    /// Shows how the host's removal of a merged child ended, once the window retired its tabs: the notice with Undo,
    /// or, when a step stopped it and the host brought it back, why it stays.
    func takeMerged(_ ended: DeleteEnded) async {
        guard let project = appWindows.projectOrMember(at: ended.project) else { return }
        // Carried before the folder went or the child stayed, as the window's own check carried with its notice.
        if let carried = ended.carried {
            project.agentCopies.showCarry(carried.carry, of: ended.workspace, name: ended.name, base: carried.base)
        }
        let key = PathKey.normalized(ended.workspace)
        // Kept before the ask, or by another client: nothing of it was retired here.
        guard let asked = project.removals.removingMerged.removeValue(forKey: key) else { return }
        project.removals.finishingByUser.remove(key)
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
            workspaceTrash.trash.keepElsewhere(result.trashed, batch: batch)
            project.noteWorkspaceDeleted(
                at: key,
                batch: workspaceTrash.trash.keeps(batch) ? batch : nil,
                wasMerged: true
            )
            project.review?.forgetRemoved(result)
            // Nothing in the trash: no Undo or purge of the batch ever comes for the agents' tabs it closed.
            if !workspaceTrash.trash.keeps(batch) { forgetRetiredTabs(of: batch) }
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
            project.notice = WorkspaceRemovals.notRestored(
                asked.name,
                UndoneDelete(failures: failures, isWhole: false).reason
            )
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
        guard let review = project.review ?? delegate?.reviews?.store(for: project) else { return }
        let told = await review.holdingNotices {
            let shown = review.notice
            await review.groupFinish.show(
                removal,
                of: row,
                group: record,
                retired: asked.folders,
                byAgent: true
            )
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
