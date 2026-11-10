import DrakkarModel
import DrakkarProtocol
import Foundation

/// A Delete of its own workspace an agent asked for, which this Mac's host keeps for the end of the agent's turn: what
/// the window knew at the ask.
struct DeferredInHost {
    var workspace: WorkspaceModel
    /// The workspace's tabs at the ask: one opened since is the user's new work, which stays.
    var tabs: Set<UUID>
    /// The branch its Merge goes into, which the notice of a branch that stays names.
    var target: String
    /// The folders whose tabs the window retired for the Delete, under its trash batch, once it did: they are being
    /// removed until the outcome comes, and get their agents back if they stay.
    var retired: (batch: UUID, folders: [URL])?
}

// This Mac's host runs the Delete an agent asked for of its own workspace once the agent's turn is over
// (``ReviewStore/deleteForAgent(_:caller:)``). Before the folders go it asks the window, which retires their tabs or
// keeps the workspace for what only it knows; then it tells how the Delete ended, and the window shows it.
extension AppStore {
    /// This Mac's host as its Deletes are asked for and followed.
    var hostDeletes: HostWorkspaceDeletes {
        HostWorkspaceDeletes(client: machines.thisMac.client)
    }

    /// Tells this Mac's host the workspaces the Review dialogs are open about.
    func tellDialogs() {
        var dialogs: [String: String] = [:]
        for store in allStores {
            guard let open = store.review?.openDialog else { continue }
            dialogs[PathKey.normalized(open.workspace.path)] = open.name
        }
        agentPlacements.tell(dialogs: dialogs)
    }

    /// Follows what this Mac's host tells of its Deletes and its trash.
    func listenForHostDeletes() {
        let news = hostDeletes.news()
        tasks.append(
            Task { [weak self] in
                for await told in news {
                    guard let self else { return }
                    switch told {
                    // Answered at once, in its own task: the host waits for it while the outcome of an earlier
                    // Delete is shown.
                    case .delete(.retiring(let retiring)): Task { await self.answer(retiring) }
                    case .delete(.ended(let ended)): await self.take(ended)
                    case .purged(let purge): self.trash.took(purge)
                    }
                }
            }
        )
    }

    /// Answers the host before the folders of a Delete go: retires their tabs, or keeps the workspace for what only
    /// the window knows.
    private func answer(_ retiring: DeleteRetiring) async {
        let kept = keeps(retiring)
        if kept == nil, let project = projectOrMember(at: retiring.project) {
            let keys = Set(retiring.folders.map(PathKey.normalized))
            // Being removed now: a Merge, Delete or setup of it waits for the outcome (``take(_:)``).
            if project.review?.deferredInHost[retiring.caller] != nil {
                project.finishingByUser.insert(PathKey.normalized(retiring.workspace))
                project.removingWorktrees.formUnion(keys)
                project.review?.deferredInHost[retiring.caller]?.retired = (retiring.batch, retiring.folders)
            }
            // Agents must not keep running in folders that are about to disappear; their last screens stay.
            project.retireTabs(at: keys, mergedInto: nil, batch: retiring.batch)
            if let review = project.review {
                for copy in project.copies where keys.contains(PathKey.normalized(copy.path)) {
                    if review.target === copy { review.pick(project.main) }
                    review.forget(copyAt: copy.path)
                }
            }
        }
        await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, kept: kept))
    }

    /// Why the window keeps the workspace of `retiring` from the Delete: what the user started there since the ask, a
    /// Merge or Delete of it under way, unsent review notes, a setup that runs there; `nil` when it may go.
    private func keeps(_ retiring: DeleteRetiring) -> String? {
        guard let project = projectOrMember(at: retiring.project), let review = project.review,
            let workspace = project.workspace(at: retiring.workspace)
        else { return nil }
        let key = PathKey.normalized(workspace.path)
        if review.isRunning || project.finishingByUser.contains(key) {
            return "It is being merged or removed right now."
        }
        let asked = review.deferredInHost[retiring.caller]
        let waiting = DeferredDelete(
            workspace: workspace,
            facts: nil,
            tabs: asked?.tabs ?? Set(project.tabs(for: workspace).map(\.id)),
            merged: false
        )
        if let reason = review.keepsAfterTurn(waiting, paneID: retiring.caller) { return reason }
        // A tab in a copy inside it is another agent's work, which only the Delete dialog agrees to close.
        let tabbed = Set(project.tabs.map { PathKey.normalized($0.workspacePath) })
        if let copy = retiring.folders.first(where: {
            PathKey.normalized($0) != key && tabbed.contains(PathKey.normalized($0))
        }) {
            return "\(copy.lastPathComponent) is open in a tab. Delete it from Review to confirm."
        }
        let notes = review.notes(of: workspace).count
        if notes > 0 {
            return "It has " + ReviewNaming.plural(notes, "unsent review note", "unsent review notes") + "."
        }
        if retiring.folders.contains(where: { project.runsCommand(at: $0) }) {
            return "Its setup is running. Try again once it ends."
        }
        return nil
    }

    /// Shows how a Delete the host ran at the end of an agent's turn ended, as the window's own did: a plain success
    /// says nothing, the strip under the agent's last answer says it.
    func take(_ ended: DeleteEnded) async {
        guard let project = projectOrMember(at: ended.project), let review = project.review else { return }
        let asked = review.deferredInHost.removeValue(forKey: ended.caller)
        if let retired = asked?.retired {
            project.finishingByUser.remove(PathKey.normalized(ended.workspace))
            project.removingWorktrees.subtract(retired.folders.map(PathKey.normalized))
        }
        let workspace = project.workspace(at: ended.workspace)
        // Carried before the folder went or the workspace stayed, as the window's own Delete carried with its notice.
        if let carried = ended.carried {
            project.showCarry(carried.carry, of: ended.workspace, name: ended.name, base: carried.base)
        }
        switch ended.outcome {
        case .kept(let refusal):
            // Kept after its tabs retired: its agents are stopped agents there again.
            if let retired = asked?.retired { await restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // It went meanwhile, or its tab with it: nothing to tell.
            guard workspace != nil else { return }
            review.showKept(ended.name, refusal)
        case .removed(let result, let batch):
            trash.keepElsewhere(result.trashed, batch: batch)
            project.noteRemoval(result)
            // The branch the host measured the work against at the end, as the branch that stays was kept for it.
            let target = ended.target ?? asked?.target ?? project.main.branch ?? "HEAD"
            review.notice = nil
            let gone = review.report(result, name: ended.name, target: target, undo: nil)
            if gone, case .deleted(let title, let detail, let teardownFailed, let output, _)? = review.notice {
                let plain = !teardownFailed && detail.isEmpty
                review.notice =
                    plain
                    ? nil
                    : .deleted(title: title, detail: detail, teardownFailed: teardownFailed, output: output, undo: nil)
            }
            if gone {
                let undo = trash.keeps(batch) ? batch : nil
                project.noteWorkspaceDeleted(at: PathKey.normalized(ended.workspace), batch: undo, wasMerged: false)
            }
            await project.refreshGit()
            // A folder that stayed keeps its agents, stopped.
            await restoreRetiredTabs(batch: batch, in: ended.folders)
            if review.target != nil { review.reload() }
        }
    }
}
