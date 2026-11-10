import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What `delete_workspace` did, for the agent's answer.
struct AgentDelete: Equatable {
    enum Outcome: Equatable {
        case deleted
        /// The caller's own workspace, which goes once the caller's turn ends.
        case deletesAfterTurn
        /// Nothing deleted, for this reason.
        case refused(String)
    }

    var outcome: Outcome
    /// The workspace's name in Drakkar's tools, such as `login-form`.
    var workspace: String
    /// The branch that stays, as Settings say: `nil` when it goes with the workspace.
    var keptBranch: String?
    /// The programs agents left running there that Delete stopped first: `ugrep (pid 812)`.
    var stopped: [String] = []
    /// Those of them still running after Delete tried to stop them.
    var stillRunning: [String] = []
}

extension ReviewStore {
    /// Deletes `workspace` for an agent's `delete_workspace` as Delete in Review does with its defaults:
    /// the folder to the trash with Undo, the branch as Settings say, every agent of its tabs retired.
    ///
    /// Nothing is merged, and no dialog asks: what the Delete dialog would ask the user to confirm
    /// refuses instead, as does a working agent, a setup that runs, uncommitted changes, commits not in
    /// the branch it merges into, or agent files not carried. What agents of this Drakkar left running
    /// there is stopped as any Delete does. The caller's own workspace goes once its turn ends
    /// (``runDeferredDelete(afterTurnOf:)``).
    ///
    /// - Parameters:
    ///   - workspace: The workspace to delete.
    ///   - caller: The id of the calling agent's pane.
    /// - Returns: What happened, for the agent's answer.
    func deleteForAgent(_ workspace: WorkspaceModel, caller: String) async -> AgentDelete {
        var report = AgentDelete(outcome: .refused(""), workspace: project?.toolName(of: workspace) ?? workspace.name)
        guard let project, canMerge(workspace) else {
            return refuse(&report, "\(workspace.name) is not a workspace: only workspaces are deleted here.")
        }
        if let reason = occupiedRefusal(of: workspace, besides: caller) { return refuse(&report, reason) }
        if let running = Self.commandRefusal(of: workspace, in: project) { return refuse(&report, running) }
        guard !isRunning else {
            return refuse(&report, "Review is running another merge, push or delete. Try again when it is done.")
        }
        let key = PathKey.normalized(workspace.path)
        guard project.finishingByUser.insert(key).inserted else {
            return refuse(&report, "It is being merged or removed right now. Try again when that is done.")
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishingByUser.remove(key)
        }
        return await deleteClaimed(workspace, caller: caller, report: report)
    }

    /// Why a setup, full setup or teardown that runs there keeps `workspace`, `nil` when none does.
    private static func commandRefusal(of workspace: WorkspaceModel, in project: ProjectStore) -> String? {
        if project.isBeingCreated(workspace) { return "\(workspace.name) is still being created." }
        if project.removingWorktrees.contains(PathKey.normalized(workspace.path)) {
            return "\(workspace.name) is being deleted already."
        }
        if project.runsFullSetup(at: workspace.path) {
            return "\(workspace.name)'s full setup is running. Try again once it ends."
        }
        if project.runsCommand(at: workspace.path) {
            return "\(workspace.name)'s setup or teardown is running. Try again once it ends."
        }
        return nil
    }

    /// Reads, checks and deletes the workspace once it is claimed for the Delete.
    private func deleteClaimed(_ workspace: WorkspaceModel, caller: String, report: AgentDelete) async -> AgentDelete {
        if isOwn(workspace, caller: caller) { return await deferInHost(workspace, caller: caller, report: report) }
        return await deleteInHost(workspace, caller: caller, report: report)
    }

    /// Has this Mac's host delete `workspace` now: it checks what the Delete would lose or stop, stops what agents
    /// left running there and removes the folders; the window retires their tabs when the host asks before they go
    /// (``AppStore/listenForHostDeletes()``) and shows how it ended, with Undo.
    private func deleteInHost(_ workspace: WorkspaceModel, caller: String, report: AgentDelete) async -> AgentDelete {
        var report = report
        guard let project, let app = project.app else { return refuse(&report, "\(workspace.name) is gone.") }
        // As a Delete after a merge: agent files carried first, then what the agent has no say over.
        if let reason = await keepsBeforeDelete(workspace, asker: .agent(caller: caller)) {
            return refuse(&report, reason)
        }
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: caller)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        // Read before anything goes: the target is the parent's branch while the parent is listed.
        let into = mergeTarget(of: workspace).branch
        let id = UUID()
        deletingInHost[id] = DeletingInHost(workspace: workspace)
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        let done: DeleteDone
        do {
            done = try await app.hostDeletes.deleteNow(request, id: id, undo: app.trash.undo)
        } catch {
            if let retired = deletingInHost.removeValue(forKey: id)?.retired {
                project.removingWorktrees.subtract(retired.marked)
                await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders)
            }
            return refuse(&report, ProjectStore.message(of: error))
        }
        let retired = deletingInHost.removeValue(forKey: id)?.retired
        if let retired { project.removingWorktrees.subtract(retired.marked) }
        report.keptBranch = done.keptBranch
        let label = { (process: StoppedProcess) in "\(process.name) (pid \(process.pid))" }
        report.stopped = done.stopped.filter { !$0.stillRunning }.map(label)
        report.stillRunning = done.stopped.filter(\.stillRunning).map(label)
        if done.stopped.contains(where: \.stillRunning) {
            let count = report.stillRunning.count
            Self.log.error("\(count, privacy: .public) processes left behind did not stop before Delete")
        }
        if let carried = done.carried {
            project.showCarry(carried.carry, of: workspace.path, name: workspace.name, base: carried.base)
        }
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // Gone from the list meanwhile: no notice of its own, as nothing of it is shown any more.
            guard refusal.reason != Self.changedMeanwhile || isCurrent(workspace) else {
                report.outcome = .refused(refusal.reason + stoppedFirst(report))
                return report
            }
            showKept(report.workspace, refusal)
            report.outcome = .refused(refusal.reason + stoppedFirst(report))
            return report
        case .removed(let result, let batch):
            // The host asked no one before the folders went: a window that follows no news retires the tabs now.
            if retired == nil {
                project.retireTabs(at: Set(done.folders.map(PathKey.normalized)), mergedInto: nil, batch: batch)
            }
            app.trash.keepElsewhere(result.trashed, batch: batch, undo: app.trash.undo)
            project.noteRemoval(result)
            await project.refreshGit()
            let gone = self.report(
                result,
                name: workspace.name,
                target: done.target ?? into,
                undo: result.trashed.isEmpty ? nil : DeleteUndo(batch: batch, name: workspace.name)
            )
            if gone {
                let undo = app.trash.holds(batch) ? batch : nil
                project.noteWorkspaceDeleted(
                    at: PathKey.normalized(workspace.path),
                    batch: undo,
                    wasMerged: workspace.isMerged
                )
            }
            // A folder that stayed keeps its agents, stopped.
            await app.restoreRetiredTabs(batch: batch, in: done.folders)
            guard gone else {
                // The removal stopped and its notice says why.
                var reason = Self.changedMeanwhile
                if case .failure(_, let detail)? = notice { reason = detail }
                report.outcome = .refused(reason + stoppedFirst(report))
                return report
            }
        }
        report.outcome = .deleted
        await project.refreshGit()
        if target != nil { reload() }
        return report
    }

    /// Why an agent's Delete stopped when the workspace changed under it without a reason of its own, such as going
    /// from the list.
    static let changedMeanwhile = "It changed while the Delete started. Try again."

    /// What the answer of a Delete that did not run adds of what agents left running there that it stopped first.
    private func stoppedFirst(_ report: AgentDelete) -> String {
        guard !report.stopped.isEmpty else { return "" }
        return " What agents left running there was stopped first: " + report.stopped.joined(separator: ", ") + "."
    }

    /// Leaves the caller's own workspace to this Mac's host, which deletes it once the caller's turn ends: deleting it
    /// now would end the call.
    ///
    /// The window checks first what only it knows and carries the agent files, with its notice; the host checks the
    /// Delete as one after a merge and again once the turn is over (``AppStore/listenForHostDeletes()``).
    private func deferInHost(_ workspace: WorkspaceModel, caller: String, report: AgentDelete) async -> AgentDelete {
        var report = report
        guard let project, let app = project.app else { return refuse(&report, "\(workspace.name) is gone.") }
        // As a Delete after a merge: agent files carried first, then what the agent has no say over.
        if let reason = await keepsBeforeDelete(workspace, asker: .agent(caller: caller)) {
            return refuse(&report, reason)
        }
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: caller)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse(&report, "\(workspace.name) is gone.") }
        let answer: DeleteAnswer
        do {
            answer = try await app.hostDeletes.delete(request)
        } catch {
            return refuse(&report, ProjectStore.message(of: error))
        }
        switch answer {
        case .deferred(let keptBranch):
            report.keptBranch = keptBranch
            report.outcome = .deletesAfterTurn
            deferredInHost[caller] = DeferredInHost(
                workspace: workspace,
                tabs: Set(project.tabs(for: workspace).map(\.id)),
                target: mergeTarget(of: workspace).branch
            )
        case .refused(let refusal):
            showKept(report.workspace, refusal)
            report.outcome = .refused(refusal.reason)
        }
        return report
    }

    /// What this Mac's host needs of an agent's Delete of its own workspace that only the window knows.
    private func deleteRequest(of workspace: WorkspaceModel, caller: String) async throws -> WorkspaceDeleteRequest {
        guard let project, let app = project.app else { throw CancellationError() }
        let root = project.project.root
        let layout: WorktreeLayout
        if let known = project.worktreeLayout {
            layout = known
        } else {
            layout = try await project.services.worktrees.layout(for: root, settings: app.settings)
        }
        // The dialog counts unsent notes, the ones kept from the last launch too.
        await notesReady()
        let into = mergeTarget(of: workspace)
        let context = RemovalContext(project: project, base: into.branch)
        let told = DeleteTold(
            name: workspace.name,
            toolName: project.toolName(of: workspace),
            mergedTip: workspace.mergedTip,
            agentFilesBaseName: project.agentFilesBaseName(of: workspace),
            preferences: context.preferences,
            branchChoice: app.settings.defaultBranchChoice,
            agentTokens: app.agentTokens.sorted(),
            runningSetups: context.runningSetups,
            runningFullSetups: context.runningFullSetups.sorted(),
            unsentNotes: notes(of: workspace).count
        )
        return WorkspaceDeleteRequest(
            project: root,
            layout: layout,
            workspace: workspace.path,
            caller: caller,
            told: told
        )
    }

    /// Shows why an agent's Delete keeps `name`: with Open in Review when synced files keep it.
    func showKept(_ name: String, _ refusal: DeleteRefusal) {
        let title = Self.keptTitle(name, merged: false)
        if let files = refusal.agentFiles {
            notice = .keptAgentFiles(title: title, detail: refusal.reason, workspace: files.worktree, file: files.file)
        } else {
            notice = .failure(title: title, detail: refusal.reason)
        }
    }

    /// Refuses the Delete with a notice of why.
    private func refuse(_ report: inout AgentDelete, _ reason: String) -> AgentDelete {
        notice = .failure(title: "\(report.workspace) not deleted", detail: reason)
        report.outcome = .refused(reason)
        return report
    }
}
