import DrakkarModel
import DrakkarProtocol
import Foundation

// The user's Delete of a workspace reads and runs on this Mac's host: the dialog shows what the host reads, adding
// what only the window knows, and the Delete the user confirms runs only while what it removes got no riskier since
// the dialog showed it. The window retires the tabs when the host asks before the folders go
// (``HostDeletes/listen()``) and shows how it ended, with Undo. An agent's copy and an external worktree go
// the same way.
extension ReviewFinish {
    /// Why the window keeps a workspace from a Delete the user confirmed whose dialog closed before the host asked.
    ///
    /// Closed or changed before the host asks before the folders go, the Delete is not the user's any more. Never
    /// shown.
    static let dialogClosed = "The Delete dialog closed before its Delete started."

    /// Opens the Delete dialog of a workspace with what this Mac's host reads of it.
    ///
    /// - Parameters:
    ///   - workspace: The workspace to delete.
    ///   - unsavedFailure: Why the dialog's Save left files unsaved, which the dialog shows under them.
    func beginDeleteInHost(_ workspace: WorkspaceModel, unsavedFailure: String? = nil) async {
        guard let project, let app else { return }
        // The window's own check of the synced agent files there first, as before every Delete dialog: it carries
        // what was merged, with its notice, and keeps what the rows and Review show of them up to date.
        let key = PathKey.normalized(workspace.path)
        for copy in project.copies {
            let folder = PathKey.normalized(copy.path)
            if PathKey.isWithin(folder, key) { await project.finishAgentFiles.syncAgentFiles(of: copy) }
        }
        let answer: DeleteFactsAnswer
        do {
            let request = try await deleteRequest(of: workspace, caller: "")
            answer = try await app.deletes.hostDeletes(on: project.services).facts(request)
        } catch {
            notice = .failure(title: "\(workspace.name) not deleted", detail: ErrorText.of(error))
            return
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return }
        switch answer {
        case .facts(let read):
            showCarried(read.carried, of: workspace)
            guard var facts = deleteFacts(read, of: workspace) else { return }
            if !facts.unsavedFiles.isEmpty { facts.unsavedFailure = unsavedFailure }
            show(.delete(facts))
        case .refused(let refusal):
            notice = .failure(title: "\(workspace.name) not deleted", detail: refusal.notice)
        }
    }

    /// Deletes the workspace of the open Delete dialog through this Mac's host as the user chose: the host reads
    /// everything again and runs the Delete only while it is no riskier than `facts`; otherwise nothing is removed and
    /// the dialog shows the new state.
    ///
    /// - Parameters:
    ///   - facts: What the dialog shows.
    ///   - key: The key of what the host read for it.
    ///   - choice: What the user confirmed and what happens to the branch.
    func runDeleteInHost(_ facts: DeleteFacts, key: String, choice: RemovalChoice) async {
        guard let project, let app else { return }
        let generation = dialogGeneration
        let workspace = facts.workspace
        let path = PathKey.normalized(workspace.path)
        guard project.finishRemovals.finishingByUser.insert(path).inserted else {
            notice = Self.busyNotice(workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishRemovals.finishingByUser.remove(path)
        }
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: "")
        } catch {
            _ = closeDialog(ifStill: generation)
            notice = .failure(title: "\(workspace.name) not deleted", detail: ErrorText.of(error))
            return
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(workspace) else { return }
        let id = UUID()
        askedInHost.insert(id)
        deletingInHost[id] = DeletingInHost(
            workspace: workspace,
            dialog: generation,
            shown: facts,
            agreedUnsaved: Set(facts.unsavedFiles.map(\.id))
        )
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        let confirmed = DeleteConfirmation(
            key: key,
            snapshot: facts.snapshot,
            lostAgentFiles: facts.lostAgentFiles,
            choice: choice
        )
        let done: DeleteDone
        do {
            done = try await app.deletes.hostDeletes(on: project.services).deleteNow(
                request,
                id: id,
                undo: app.trash.undo,
                confirmed: confirmed
            )
        } catch {
            if case .notReached(let reason) = await failedInHost(id, error, name: workspace.name) {
                notice = .failure(title: "\(workspace.name) not deleted", detail: reason)
            }
            _ = closeDialog(ifStill: generation)
            return
        }
        await take(done, retired: answered(id), of: facts, ifStill: generation)
    }

    /// Shows how the Delete of the dialog `generation` that showed `facts` ended, with the host's answer `done`:
    /// the dialog again with what to approve, why the workspace stays, or what went.
    private func take(
        _ done: DeleteDone,
        retired: DeletingInHost.Retired?,
        of facts: DeleteFacts,
        ifStill generation: Int
    )
        async
    {
        guard let app else { return }
        let workspace = facts.workspace
        showCarried(done.carried, of: workspace)
        if let approval = done.approval {
            show(approval, of: workspace, ifStill: generation)
            return
        }
        switch done.outcome {
        case .kept(let refusal):
            _ = closeDialog(ifStill: generation)
            if let retired { await app.deletes.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // The dialog closed meanwhile, or the workspace went: nothing of it is shown any more.
            guard refusal.reason != Self.dialogClosed, isCurrent(workspace) else { return }
            notice = .failure(title: "\(workspace.name) not deleted", detail: refusal.notice)
        case .removed(let result, let batch):
            // The host asked no one before the folders went: a window that follows no news closes the dialog now.
            _ = closeDialog(ifStill: generation)
            let removed = HostRemoval(
                result: result,
                batch: batch,
                folders: done.folders,
                target: done.target ?? facts.target,
                byAgent: false
            )
            _ = await take(removed, of: workspace, retired: retired != nil)
            if target != nil { reload() }
        }
    }

    /// Shows the Delete dialog again with what the host reads now, and why nothing ran: what got riskier since the
    /// dialog showed it, or what the user has not agreed to yet.
    private func show(_ approval: DeleteApproval, of workspace: WorkspaceModel, ifStill generation: Int) {
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(workspace),
            let fresh = deleteFacts(approval.facts, of: workspace)
        else { return }
        show(.delete(fresh))
        if let change = approval.change {
            notice = .failure(title: "\(workspace.name) not deleted: it changed", detail: change)
        } else {
            notice = .failure(title: "\(workspace.name) not deleted", detail: DeleteWords.confirmFirst)
        }
    }

    /// The Delete dialog's facts of `workspace` from what this Mac's host read, with what only the window knows: its
    /// tab's agent, its unsent notes, its folder from the project's root.
    private func deleteFacts(_ read: DeleteDialogFacts, of workspace: WorkspaceModel) -> DeleteFacts? {
        guard let project, let removed = read.snapshot.targetMember else { return nil }
        let folder = PathKey.normalized(workspace.path)
        let root = PathKey.normalized(project.project.root)
        let snapshot = read.snapshot
        return DeleteFacts(
            workspace: workspace,
            branch: read.branch ?? workspace.branch,
            folder: PathKey.relative(folder, to: root).flatMap { $0.isEmpty ? nil : $0 } ?? folder,
            unsentNotes: delegate?.notebook.notes(of: workspace).count ?? 0,
            uncommitted: removed.uncommitted,
            unmergedCommits: read.unmergedCommits,
            target: read.target,
            agent: project.finishTabs.tab(for: workspace).map(\.primaryKind),
            agentBusy: project.tabs(for: workspace).contains(where: \.isBusy),
            isMerged: workspace.isMerged,
            tip: read.tip,
            removed: removed,
            children: snapshot.members.filter { !snapshot.isTarget($0) },
            teardown: snapshot.teardown,
            defaultChoice: read.defaultChoice,
            snapshot: snapshot,
            lostAgentFiles: read.lostAgentFiles,
            unsavedFiles: project.finishTabs.unsavedFiles(
                at: Set(snapshot.members.map { PathKey.normalized($0.path) }),
                nested: false
            ),
            hostKey: read.key
        )
    }

    /// Writes the files the Delete dialog lists as unsaved, then shows the dialog with what the host reads now.
    ///
    /// It writes also over a version an agent wrote, as Save of the question on closing a project does; the files are
    /// then uncommitted files there, which Undo brings back. A file not written stays listed with why.
    package func saveUnsavedFiles() async {
        guard case .delete(let facts) = dialog, !isRunning, let files = project?.unsavedDocuments else { return }
        let generation = dialogGeneration
        let listed = Set(facts.unsavedFiles.map(\.id))
        let documents = files.tabs.filter { listed.contains($0.id) }
        await files.saveOverDisk(documents)
        // Re-check after await: the dialog may have closed, or the workspace gone, meanwhile.
        guard dialogGeneration == generation, isCurrent(facts.workspace) else { return }
        let left = Set(files.unsavedTabs.map(\.id))
        let reasons = documents.filter { left.contains($0.id) }.map {
            "\($0.path) not saved: \(Self.unsavedReason($0))"
        }
        await beginDeleteInHost(facts.workspace, unsavedFailure: reasons.isEmpty ? nil : reasons.joined(separator: " "))
    }

    /// Why the editor's `document` is still not on disk after a save.
    private static func unsavedReason(_ document: EditorDocument) -> String {
        if case .unreadable(let reason) = document.conflict?.kind { return reason }
        switch document.saveState {
        case .failed(let reason): return reason
        case .offline: return "its machine does not answer."
        case .saved, .unsaved, .saving: return "it could not be written."
        }
    }

    /// Announces what the host carried of the workspace's synced agent files to their base, as a carry of the window's
    /// own.
    func showCarried(_ carried: CarriedAgentFiles?, of workspace: WorkspaceModel) {
        guard let carried else { return }
        project?.finishAgentFiles.showCarry(
            carried.carry,
            of: workspace.path,
            name: workspace.name,
            base: carried.base,
            byUser: false
        )
    }
}
