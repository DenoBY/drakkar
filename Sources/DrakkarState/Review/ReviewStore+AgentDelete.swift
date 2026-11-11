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
        /// The host did not say how the Delete went: it may have run.
        case unknown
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
    /// (``deferInHost(_:caller:mergedInto:name:)``).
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
        guard project?.app != nil else { return refuse(&report, "\(workspace.name) is gone.") }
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
        return await runInHost(request, of: workspace, report: report)
    }

    /// Asks this Mac's host to run the Delete `request` of `workspace` now and shows how it ended.
    private func runInHost(_ request: WorkspaceDeleteRequest, of workspace: WorkspaceModel, report: AgentDelete) async
        -> AgentDelete
    {
        var report = report
        guard let project, let app = project.app else { return refuse(&report, "\(workspace.name) is gone.") }
        // Read before anything goes: the target is the parent's branch while the parent is listed.
        let into = mergeTarget(of: workspace).branch
        let id = UUID()
        askedInHost.insert(id)
        deletingInHost[id] = DeletingInHost(workspace: workspace)
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        notice = nil
        let done: DeleteDone
        do {
            done = try await app.hostDeletes.deleteNow(request, id: id, undo: app.trash.undo)
        } catch {
            return answer(await failedInHost(id, error, name: report.workspace), report: report)
        }
        let retired = answered(id)
        report.keptBranch = done.keptBranch
        (report.stopped, report.stillRunning) = Self.labels(of: done.stopped)
        if let carried = done.carried {
            project.showCarry(carried.carry, of: workspace.path, name: workspace.name, base: carried.base)
        }
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // Gone from the list meanwhile: no notice of its own, as nothing of it is shown any more.
            if isCurrent(workspace) { showKept(workspace.name, refusal) }
            report.outcome = .refused(refusal.reason + stoppedFirst(report))
        case .removed(let result, let batch):
            let removed = HostRemoval(result: result, batch: batch, folders: done.folders, target: done.target ?? into)
            if let reason = await take(removed, of: workspace, retired: retired != nil) {
                report.outcome = .refused(reason + stoppedFirst(report))
            } else {
                report.outcome = .deleted
                await project.refreshGit()
                if target != nil { reload() }
            }
        }
        return report
    }

    /// Ends the Delete `id` once the host answered: its folders are no longer marked as being removed for it.
    ///
    /// - Returns: What the window retired for it, `nil` when the host did not ask before the folders went.
    func answered(_ id: UUID) -> DeletingInHost.Retired? {
        let asked = deletingInHost.removeValue(forKey: id)
        // Its end came already: nothing of it is told any more.
        if asked?.ended != nil { askedInHost.remove(id) }
        asked?.retired?.unmark(in: project)
        return asked?.retired
    }

    /// The agent's answer of a Delete this Mac's host did not answer.
    private func answer(_ lost: LostDelete, report: AgentDelete) -> AgentDelete {
        var report = report
        switch lost {
        case .ended(let reason): report.outcome = reason.map { .refused($0) } ?? .deleted
        case .unknown: report.outcome = .unknown
        case .notReached(let reason): return refuse(&report, reason)
        }
        return report
    }

    /// What became of a Delete this Mac's host did not answer.
    enum LostDelete {
        /// The host told every client how it ended before the answer was lost, and the window showed it: why the
        /// workspace stays, `nil` once it is gone.
        case ended(String?)
        /// It may have run: the notice says so, and the end the host tells later shows how it went.
        case unknown
        /// The call never reached the host, for this reason: nothing was deleted.
        case notReached(String)
    }

    /// Ends the Delete `id` the host did not answer: an ask that comes later finds it over and keeps the workspace.
    ///
    /// A call that never reached the host (cancelled or failed before it went out) deleted nothing and has no end to
    /// come: the tabs that retired for it come back and its id is forgotten. One whose outcome is unknown may have run:
    /// its tabs stay retired and the notice says it may be deleted, not that nothing went; the end the host tells
    /// later shows how it went (``takeLate(_:of:)``).
    ///
    /// - Parameters:
    ///   - id: The Delete.
    ///   - error: Why the call failed.
    ///   - name: The workspace's name in the notice.
    /// - Returns: What became of the Delete.
    func failedInHost(_ id: UUID, _ error: HostError, name: String) async -> LostDelete {
        let asked = deletingInHost.removeValue(forKey: id)
        let retired = asked?.retired
        retired?.unmark(in: project)
        switch error {
        case .outcomeUnknown:
            if let asked, let ended = asked.ended {
                // The host told every client how it ended before the answer was lost: that is the answer.
                askedInHost.remove(id)
                return .ended(await takeLate(ended, of: asked))
            }
            unknownInHost[id] = asked
            await project?.refreshGit()
            notice = .failure(title: "\(name) may be deleted", detail: HostErrorText.sentence(.outcomeUnknown))
            return .unknown
        default:
            askedInHost.remove(id)
            if let retired { await project?.app?.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            return .notReached(ProjectStore.message(of: error))
        }
    }

    /// Shows how a Delete whose answer was lost went, once the host tells its end: in place of the notice that it may
    /// be deleted, as its answer would have.
    ///
    /// - Parameters:
    ///   - ended: The end the host told.
    ///   - late: What the window did for that Delete.
    /// - Returns: Why the workspace stays, `nil` once it is gone.
    @discardableResult
    func takeLate(_ ended: DeleteEnded, of late: DeletingInHost) async -> String? {
        guard let project, let app = project.app else { return Self.changedMeanwhile }
        let workspace = late.workspace
        if let group = late.group, let removal = ended.group {
            return await takeLate(removal, of: late, group: group, folder: ended.workspace)
        }
        if let carried = ended.carried {
            project.showCarry(carried.carry, of: workspace.path, name: workspace.name, base: carried.base)
        }
        switch ended.outcome {
        case .kept(let refusal):
            // Nothing went: the agents that retired for it are stopped agents there again.
            if let retired = late.retired { await app.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            if isCurrent(workspace) { showKept(workspace.name, refusal) }
            return refusal.reason
        case .removed(let result, let batch):
            let target = ended.target ?? mergeTarget(of: workspace).branch
            let folders = late.retired?.folders ?? ended.folders
            let removed = HostRemoval(result: result, batch: batch, folders: folders, target: target)
            let reason = await take(removed, of: workspace, retired: late.retired != nil)
            if self.target != nil { reload() }
            return reason
        }
    }

    /// Shows what the host removed of a workspace of several repositories, or of a subagent's copy of one, for a Delete
    /// whose answer was lost.
    ///
    /// - Returns: Why it stays, `nil` once its folder went.
    private func takeLate(_ removal: GroupRemoval, of late: DeletingInHost, group: WorkspaceGroup, folder: URL) async
        -> String?
    {
        let retired = late.retired?.folders
        if late.copy {
            await showCopy(removal, of: late.workspace, folder: folder, retired: retired)
        } else {
            await show(removal, of: late.workspace, group: group, retired: retired)
        }
        guard removal.folderStays else { return nil }
        if case .failure(_, let detail)? = notice { return detail }
        return Self.changedMeanwhile
    }

    /// What the host stopped of what agents left running, each as `ugrep (pid 812)`: those that went and those that
    /// still run.
    private static func labels(of stopped: [StoppedProcess]) -> (stopped: [String], running: [String]) {
        let label = { (process: StoppedProcess) in "\(process.name) (pid \(process.pid))" }
        let running = stopped.filter(\.stillRunning).map(label)
        if !running.isEmpty {
            log.error("\(running.count, privacy: .public) processes left behind did not stop before Delete")
        }
        return (stopped.filter { !$0.stillRunning }.map(label), running)
    }

    /// What this Mac's host removed for a Delete the window asked it to run now.
    struct HostRemoval {
        var result: RemovalResult
        var batch: UUID
        /// Every folder the Delete was to remove.
        var folders: [URL]
        /// The branch the work was measured against.
        var target: String
    }

    /// Shows what the host removed of `workspace` as the window's own Delete did: the notice with Undo, the trash
    /// mirrored, the agents of the folders that stayed back.
    ///
    /// - Parameters:
    ///   - removed: What the host removed.
    ///   - workspace: The workspace deleted.
    ///   - retired: True when the window retired the tabs as the host asked before the folders went.
    /// - Returns: Why the removal stopped, `nil` once the workspace is gone.
    func take(_ removed: HostRemoval, of workspace: WorkspaceModel, retired: Bool) async -> String? {
        guard let project, let app = project.app else { return Self.changedMeanwhile }
        let batch = removed.batch
        let result = removed.result
        // The host asked no one before the folders went: a window that follows no news retires the tabs now.
        if !retired { app.retire(Set(removed.folders.map(PathKey.normalized)), batch: batch, in: project) }
        app.trash.keepElsewhere(result.trashed, batch: batch, undo: app.trash.undo)
        project.noteRemoval(result)
        await project.refreshGit()
        let gone = report(
            result,
            name: workspace.name,
            target: removed.target,
            undo: result.trashed.isEmpty ? nil : DeleteUndo(batch: batch, name: workspace.name)
        )
        if gone {
            let undo = app.trash.holds(batch) ? batch : nil
            let path = PathKey.normalized(workspace.path)
            project.noteWorkspaceDeleted(at: path, batch: undo, wasMerged: workspace.isMerged)
        }
        // A folder that stayed keeps its agents, stopped.
        await app.restoreRetiredTabs(batch: batch, in: removed.folders)
        guard !gone else { return nil }
        // The removal stopped and its notice says why.
        if case .failure(_, let detail)? = notice { return detail }
        return Self.changedMeanwhile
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
        switch await deferInHost(workspace, caller: caller, mergedInto: nil, name: report.workspace) {
        case .deferred(let keptBranch):
            report.keptBranch = keptBranch
            report.outcome = .deletesAfterTurn
        case .refused(let reason):
            report.outcome = .refused(reason)
        case .unknown:
            report.outcome = .unknown
        }
        return report
    }

    /// What became of an agent's Delete of its own workspace asked of this Mac's host for the end of its turn.
    enum DeferAsk {
        /// The host keeps it: the branch that stays, `nil` when it goes.
        case deferred(keptBranch: String?)
        /// It does not run, for this reason; the notice says why.
        case refused(String)
        /// The host did not say whether it keeps it: it may run at the end of the turn; the notice says so.
        case unknown
    }

    /// Leaves the caller's own workspace to this Mac's host, which deletes it once the caller's turn ends: deleting it
    /// now would end the call.
    ///
    /// - Parameters:
    ///   - workspace: The caller's own workspace.
    ///   - caller: The agent whose turn's end deletes it.
    ///   - mergedInto: Where the agent's merge went, for a Delete asked for with it; `nil` for a Delete by itself.
    ///   - name: The workspace's name in the notice of why it stays.
    /// - Returns: Whether the host keeps it.
    func deferInHost(_ workspace: WorkspaceModel, caller: String, mergedInto: MergeTarget?, name: String) async
        -> DeferAsk
    {
        let merged = mergedInto != nil
        let refuse = { (reason: String) -> DeferAsk in
            self.notice = .failure(title: Self.keptTitle(name, merged: merged), detail: reason)
            return .refused(reason)
        }
        guard let project, let app = project.app else { return refuse("\(workspace.name) is gone.") }
        // As a Delete after a merge: agent files carried first, then what the agent has no say over.
        if let reason = await keepsBeforeDelete(workspace, asker: .agent(caller: caller)) { return refuse(reason) }
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: caller)
        } catch {
            return refuse(ProjectStore.message(of: error))
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return refuse("\(workspace.name) is gone.") }
        // What the window knows at the ask, read before the host answers: the tabs opened since are new work.
        let asked = DeferredInHost(
            workspace: workspace,
            tabs: Set(project.tabs(for: workspace).map(\.id)),
            target: mergedInto?.branch ?? mergeTarget(of: workspace).branch,
            merged: merged,
            mergedInto: mergedInto
        )
        let answer: DeleteAnswer
        do {
            answer = try await app.hostDeletes.delete(request)
        } catch .outcomeUnknown {
            // The host may keep it for the end of the turn: its end tells how it went.
            deferredInHost[caller] = asked
            notice = .failure(title: "\(name) may be deleted", detail: HostErrorText.sentence(.outcomeUnknown))
            return .unknown
        } catch {
            return refuse(ProjectStore.message(of: error))
        }
        switch answer {
        case .deferred(let keptBranch):
            deferredInHost[caller] = asked
            return .deferred(keptBranch: keptBranch)
        case .refused(let refusal):
            showKept(name, refusal, merged: merged)
            return .refused(refusal.reason)
        }
    }

    /// What this Mac's host needs of an agent's Delete of its own workspace that only the window knows.
    func deleteRequest(of workspace: WorkspaceModel, caller: String) async throws -> WorkspaceDeleteRequest {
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
            unsentNotes: notes(of: workspace).count,
            tabFolders: Set(project.tabs.map { PathKey.normalized($0.workspacePath) }).sorted()
        )
        return WorkspaceDeleteRequest(
            project: root,
            layout: layout,
            workspace: workspace.path,
            caller: caller,
            told: told
        )
    }

    /// Shows why an agent's Delete keeps `name`: with Open in Review when synced files keep it; `merged` for a Delete
    /// asked for with a merge, whose notice says it was merged.
    func showKept(_ name: String, _ refusal: DeleteRefusal, merged: Bool = false) {
        let title = Self.keptTitle(name, merged: merged)
        if let files = refusal.agentFiles {
            let folder = listedPath(of: files.worktree)
            notice = .keptAgentFiles(title: title, detail: refusal.reason, workspace: folder, file: files.file)
        } else {
            notice = .failure(title: title, detail: refusal.reason)
        }
    }

    /// The path the lists know the worktree at `folder` by, as the host may spell it otherwise (`/private/var/…`);
    /// `folder` itself when no copy of the project is there.
    func listedPath(of folder: URL) -> URL {
        let key = PathKey.normalized(folder)
        return project?.copies.first { PathKey.normalized($0.path) == key }?.path ?? folder
    }

    /// Refuses the Delete with a notice of why.
    private func refuse(_ report: inout AgentDelete, _ reason: String) -> AgentDelete {
        notice = .failure(title: "\(report.workspace) not deleted", detail: reason)
        report.outcome = .refused(reason)
        return report
    }
}
