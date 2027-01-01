import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The host's answer to an agent's Delete, kept by the call that asks for it.
@MainActor
final class HostDeleteAnswer {
    var answer: AgentToolAnswer?
}

/// An agent's Delete the window asks this Mac's host for.
private struct AgentDeleteCall {
    let workspace: WorkspaceModel
    /// The workspace's name in Drakkar's tools.
    let name: String
    /// The pane of the agent that asks.
    let caller: String
    /// The id the window follows the Delete by.
    let id: UUID
    /// True when it is the caller's own workspace, as the window places the caller.
    let own: Bool
    /// What the window knows at the ask, read before the host answers: the tabs opened since are new work.
    let asked: DeferredInHost
}

extension ReviewFinish {
    /// Asks this Mac's host for the Merge or Delete an agent asked for, as the window tells it; the host's answer, with
    /// what it did for the window to show.
    typealias HostChangeAsk = @MainActor (WorkspaceChangeFacts) async throws(HostError) -> AgentToolAnswer

    /// Has this Mac's host delete `workspace` for an agent's `delete_workspace` as Delete in Review does with its
    /// defaults: the folder to the trash with Undo, the branch as Settings say, every agent of its tabs retired; the
    /// caller's own once its turn ends.
    ///
    /// The host decides and words the answer. The window holds the workspace for the Delete while it runs (Review
    /// busy, the workspace being merged or removed), tells the host what only it knows (``deleteRequest(of:caller:)``)
    /// and shows what the host did as its own Delete: the notice, the trash with Undo, the tabs.
    ///
    /// - Parameters:
    ///   - workspace: The workspace to delete.
    ///   - caller: The id of the calling agent's pane.
    ///   - ask: How the host is asked.
    /// - Returns: What the agent reads.
    func deleteForAgent(_ workspace: WorkspaceModel, caller: String, ask: HostChangeAsk) async -> MCPToolResult {
        let name = project?.toolName(of: workspace) ?? workspace.name
        guard let project, let app else {
            return Self.notDeleted(WorkspaceHold.gone.sentence(of: name), name: name)
        }
        let key = PathKey.normalized(workspace.path)
        let holds = !isRunning && project.finishRemovals.finishingByUser.insert(key).inserted
        var facts = WorkspaceChangeFacts(workspace: key)
        if holds {
            isRunning = true
        } else {
            facts.hold = isRunning ? .reviewBusy : .beingFinished
        }
        defer {
            if holds {
                isRunning = false
                project.finishRemovals.finishingByUser.remove(key)
            }
        }
        let id = UUID()
        let own = isOwn(workspace, caller: caller)
        // What is no workspace has no Delete to tell: the host refuses it.
        if holds, canMerge(workspace) { facts = await told(facts, of: workspace, caller: caller, id: id, own: own) }
        let tabs = Set(project.tabs(for: workspace).map(\.id))
        let asked = DeferredInHost(workspace: workspace, tabs: tabs, target: mergeTarget(of: workspace).branch)
        let call = AgentDeleteCall(workspace: workspace, name: name, caller: caller, id: id, own: own, asked: asked)
        let answer: AgentToolAnswer
        do throws(HostError) {
            // The host reads the Review dialogs open now, not those the window told before the user closed one.
            await app.toldDialogs.sent()
            // Cancelled while it waited: the call never goes out.
            guard !Task.isCancelled else { throw .cancelled }
            answer = try await ask(facts)
        } catch {
            return await lost(error, call)
        }
        await show(answer.change, call)
        return answer.result
    }

    /// The Delete the window asks for once it holds `workspace`: Review's facts under `id`, followed until the host
    /// answers; why it keeps the workspace when it cannot tell them.
    private func told(_ facts: WorkspaceChangeFacts, of workspace: WorkspaceModel, caller: String, id: UUID, own: Bool)
        async -> WorkspaceChangeFacts
    {
        var facts = facts
        let request: WorkspaceDeleteRequest
        do {
            request = try await deleteRequest(of: workspace, caller: caller)
        } catch {
            facts.hold = .kept(ErrorText.of(error))
            return facts
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace), let app else {
            facts.hold = .held(.gone)
            return facts
        }
        let undo = HostWorkspaceDeletes.seconds(of: app.trash.undo)
        facts.delete = .workspace(WorkspaceDeleteParams(request: request, id: id, undoSeconds: undo))
        askedInHost.insert(id)
        deletingInHost[id] = DeletingInHost(workspace: workspace, byAgent: true)
        // Its notice is read as the reason it stopped: an older one must not pass for it.
        if !own { notice = nil }
        return facts
    }

    /// Shows what this Mac's host did for the agent's Delete `call`, as the window's own Delete: the notice, the trash
    /// with Undo, the tabs; the caller's own kept for the end of its turn.
    private func show(_ change: WorkspaceToolChange?, _ call: AgentDeleteCall) async {
        guard case .deleted(let done)? = change else {
            // Nothing ran under the id: no end of it comes.
            _ = answered(call.id)
            askedInHost.remove(call.id)
            if case .deferred(let answer)? = change {
                switch answer {
                case .deferred: deferredInHost[call.caller] = call.asked
                case .refused(let refusal): showKept(call.workspace.name, refusal)
                }
            }
            return
        }
        await show(done, of: call.workspace, id: call.id, into: call.asked.target)
    }

    /// Shows how the Delete `done` of `workspace` the window asked this Mac's host to run now under `id` ended.
    private func show(_ done: DeleteDone, of workspace: WorkspaceModel, id: UUID, into: String) async {
        guard let project, let app else { return }
        let retired = answered(id)
        let stillRunning = done.stopped.filter(\.stillRunning).count
        if stillRunning > 0 { Self.log.error("\(stillRunning) processes left behind did not stop before Delete") }
        if let carried = done.carried {
            showCarried(carried, of: workspace)
        }
        switch done.outcome {
        case .kept(let refusal):
            if let retired { await app.deletes.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // Gone from the list meanwhile: no notice of its own, as nothing of it is shown any more.
            if isCurrent(workspace) { showKept(workspace.name, refusal) }
        case .removed(let result, let batch):
            let removed = HostRemoval(
                result: result,
                batch: batch,
                folders: done.folders,
                target: done.target ?? into,
                byAgent: true
            )
            if await take(removed, of: workspace, retired: retired != nil) == nil {
                await project.refreshGit()
                if target != nil { reload() }
            }
        }
    }

    /// The agent's answer to the Delete `call` whose ask of this Mac's host failed with `error`, and what the window
    /// shows of it.
    private func lost(_ error: HostError, _ call: AgentDeleteCall) async -> MCPToolResult {
        let name = call.name
        var report = AgentDelete(outcome: .refused(""), workspace: name)
        if deletingInHost[call.id] != nil, !call.own {
            switch await failedInHost(call.id, error, name: name) {
            case .ended(let reason): report.outcome = reason.map { .refused($0) } ?? .deleted
            case .unknown: report.outcome = .unknown
            case .notReached(let reason): return refuse(name, reason)
            }
            return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: report.isError)
        }
        let asked = deletingInHost.removeValue(forKey: call.id) != nil
        askedInHost.remove(call.id)
        guard asked, error == .outcomeUnknown else { return refuse(name, ErrorText.of(error)) }
        // The host may keep its own workspace for the end of the turn: its end tells how it went.
        deferredInHost[call.caller] = call.asked
        notice = .failure(title: "\(name) may be deleted", detail: HostError.outcomeUnknown.sentence)
        report.outcome = .unknown
        return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: true)
    }

    /// The agent's answer to a Delete the window could not ask for, for `reason`.
    private static func notDeleted(_ reason: String, name: String) -> MCPToolResult {
        let report = AgentDelete(outcome: .refused(reason), workspace: name)
        return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: true)
    }

    /// Ends the Delete `id` once the host answered: its folders are no longer marked as being removed for it.
    ///
    /// - Returns: What the window retired for it, `nil` when the host did not ask before the folders went.
    func answered(_ id: UUID) -> DeletingInHost.Retired? {
        let asked = deletingInHost.removeValue(forKey: id)
        // Its end came already: nothing of it is told any more.
        if asked?.ended != nil { askedInHost.remove(id) }
        asked?.retired?.unmark(in: project?.finishRemovals)
        return asked?.retired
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
        retired?.unmark(in: project?.finishRemovals)
        switch error {
        case .outcomeUnknown:
            if let asked, let ended = asked.ended {
                // The host told every client how it ended before the answer was lost: that is the answer.
                askedInHost.remove(id)
                return .ended(await takeLate(ended, of: asked))
            }
            unknownInHost[id] = asked
            await project?.refreshGit()
            notice = .failure(title: "\(name) may be deleted", detail: HostError.outcomeUnknown.sentence)
            return .unknown
        default:
            askedInHost.remove(id)
            if let retired { await app?.deletes.restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            return .notReached(ErrorText.of(error))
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
        guard project != nil, let app else { return RemovalSnapshot.changedMeanwhile }
        let workspace = late.workspace
        if let group = late.group, let removal = ended.group {
            return await takeLate(removal, of: late, group: group, folder: ended.workspace)
        }
        if let carried = ended.carried {
            showCarried(carried, of: workspace)
        }
        switch ended.outcome {
        case .kept(let refusal):
            // Nothing went: the agents that retired for it are stopped agents there again.
            if let retired = late.retired {
                await app.deletes.restoreRetiredTabs(batch: retired.batch, in: retired.folders)
            }
            if isCurrent(workspace) { showKept(workspace.name, refusal) }
            return refusal.reason
        case .removed(let result, let batch):
            let target = ended.target ?? mergeTarget(of: workspace).branch
            let folders = late.retired?.folders ?? ended.folders
            let removed = HostRemoval(
                result: result,
                batch: batch,
                folders: folders,
                target: target,
                byAgent: late.byAgent
            )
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
            await delegate?.groupFinish.showCopy(removal, of: late.workspace, folder: folder, retired: retired)
        } else {
            await delegate?.groupFinish.show(
                removal,
                of: late.workspace,
                group: group,
                retired: retired,
                byAgent: late.byAgent
            )
        }
        guard removal.folderStays else { return nil }
        if case .failure(_, let detail)? = notice { return detail }
        return RemovalSnapshot.changedMeanwhile
    }

    /// What this Mac's host removed for a Delete the window asked it to run now.
    struct HostRemoval {
        var result: RemovalResult
        var batch: UUID
        /// Every folder the Delete was to remove.
        var folders: [URL]
        /// The branch the work was measured against.
        var target: String
        var byAgent: Bool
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
        guard let project, let app else { return RemovalSnapshot.changedMeanwhile }
        let batch = removed.batch
        let result = removed.result
        // The host asked no one before the folders went: a window that follows no news retires the tabs now.
        if !retired {
            project.retireTabs(at: Set(removed.folders.map(PathKey.normalized)), batch: batch, by: app.deletes)
        }
        app.trash.keepElsewhere(
            result.trashed,
            batch: batch,
            undo: app.trash.undo,
            on: app.deletes.serverDeletes(on: project.services)
        )
        project.finishRemovals.noteRemoval(result)
        delegate?.forgetRemoved(result)
        await project.refreshGit()
        let gone = report(
            result,
            name: workspace.name,
            target: removed.target,
            byAgent: removed.byAgent,
            undo: result.trashed.isEmpty ? nil : DeleteUndo(batch: batch, name: workspace.name)
        )
        if gone {
            let undo = app.trash.holds(batch) ? batch : nil
            let path = PathKey.normalized(workspace.path)
            project.noteWorkspaceDeleted(at: path, batch: undo, wasMerged: workspace.isMerged)
        }
        // A folder that stayed keeps its agents, stopped.
        await app.deletes.restoreRetiredTabs(batch: batch, in: removed.folders)
        guard !gone else { return nil }
        // The removal stopped and its notice says why.
        if case .failure(_, let detail)? = notice { return detail }
        return RemovalSnapshot.changedMeanwhile
    }

    /// What this Mac's host needs of an agent's Delete of `workspace` that only the window knows.
    func deleteRequest(of workspace: WorkspaceModel, caller: String) async throws -> WorkspaceDeleteRequest {
        guard let project, let app else { throw CancellationError() }
        let root = project.project.root
        let layout: WorktreeLayout
        if let known = project.worktreeLayout {
            layout = known
        } else {
            layout = try await project.services.worktrees.layout(for: root, settings: app.settings)
        }
        // The dialog counts unsent notes, the ones kept from the last launch too.
        await delegate?.notebook.notesReady()
        // The host names a deleted workspace to its creator by the names it keeps: a rename a moment ago goes first.
        await project.flushPreferences(through: app.preferencesFlush)
        let into = mergeTarget(of: workspace)
        let context = project.removalContext(base: into.branch)
        let told = DeleteTold(
            name: workspace.name,
            toolName: project.toolName(of: workspace),
            mergedTip: workspace.mergedTip,
            agentFilesBaseName: project.finishAgentFiles.agentFilesBaseName(of: workspace),
            preferences: context.preferences,
            branchChoice: app.settings.defaultBranchChoice,
            agentTokens: app.agentTokens.sorted(),
            runningSetups: context.runningSetups,
            runningFullSetups: context.runningFullSetups.sorted(),
            unsentNotes: delegate?.notebook.notes(of: workspace).count ?? 0,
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
            notice = .keptAgentFiles(title: title, detail: refusal.notice, workspace: folder, file: files.file)
        } else {
            notice = .failure(title: title, detail: refusal.notice)
        }
    }

    /// The path the lists know the worktree at `folder` by, as the host may spell it otherwise (`/private/var/…`);
    /// `folder` itself when no copy of the project is there.
    func listedPath(of folder: URL) -> URL {
        let key = PathKey.normalized(folder)
        return project?.copies.first { PathKey.normalized($0.path) == key }?.path ?? folder
    }

    /// Refuses the Delete with a notice of why: the call to this Mac's host did not reach it.
    private func refuse(_ name: String, _ reason: String) -> MCPToolResult {
        notice = .failure(title: "\(name) not deleted", detail: reason)
        return Self.notDeleted(reason, name: name)
    }
}
