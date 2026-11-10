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
                    case .delete(.retiring(let retiring)): await self.answer(retiring)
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
    private func take(_ ended: DeleteEnded) async {
        guard let project = projectOrMember(at: ended.project), let review = project.review else { return }
        let asked = review.deferredInHost.removeValue(forKey: ended.caller)
        let workspace = project.workspace(at: ended.workspace)
        switch ended.outcome {
        case .kept(let refusal):
            // It went meanwhile, or its tab with it: nothing to tell.
            guard workspace != nil else { return }
            review.showKept(ended.name, refusal)
        case .removed(let result, let batch):
            trash.keepElsewhere(result.trashed, batch: batch)
            let target = asked?.target ?? project.main.branch ?? "HEAD"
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
