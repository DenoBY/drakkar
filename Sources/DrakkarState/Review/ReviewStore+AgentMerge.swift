import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Who runs a merge: the Merge dialog, or an agent through `merge_workspace`.
enum MergeAsker {
    /// The Merge dialog shown as `generation`; closing it drops the merge's dialogs.
    case dialog(generation: Int)
    /// An agent, which gets the outcome as the tool's answer; the user sees the notices.
    ///
    /// `caller` is the id of its pane (`X-Drakkar-Agent`): its own working is the call itself.
    /// `deletesAfterTurn` when it merges its own workspace with delete, which goes once its turn ends.
    case agent(caller: String, deletesAfterTurn: Bool = false)

    /// The pane of the agent the deletion is for, whose tab stays when its own workspace goes; `nil` for
    /// the dialog.
    var caller: String? {
        switch self {
        case .dialog: nil
        case .agent(let caller, _): caller
        }
    }
}

/// How a merge ended.
enum MergeEnd {
    /// Nothing merged, for the reason given; `nil` when the dialog closed or the workspace went meanwhile.
    case stopped(String?)
    /// Nothing merged: git's trial merge or the agent-file check found these conflicts.
    case conflicted(ConflictFacts)
    case merged(MergedWorkspace)
}

/// What followed a merge that went in.
struct MergedWorkspace {
    var deleted = false
    /// Agent files carried into the target.
    var agentFiles = 0
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    var stash: String?
}

/// Whether a Delete after a merge removed the workspace.
enum DeleteAfterMerge {
    case deleted
    /// Kept, for the reason given; `nil` when the workspace went meanwhile.
    case kept(String?)
}

/// An agent's Merge the window asks this Mac's host for.
private struct AgentMergeCall {
    let workspace: WorkspaceModel
    /// The workspace's name in Drakkar's tools.
    let name: String
    /// The pane of the agent that asks.
    let caller: String
    /// The id the window follows the Delete after the merge by.
    let id: UUID
    /// True when the call asks for the Delete after the merge.
    let deleteAfter: Bool
    /// True when that Delete is of the caller's own workspace, which goes once its turn ends: as the host decided once
    /// it answered, before that as the window places the caller.
    var own: Bool
    /// True when that Delete is of another workspace, which the host runs now under ``id``.
    var deletes: Bool { deleteAfter && !own }
}

extension ReviewStore {
    /// Has this Mac's host merge `workspace` for an agent's `merge_workspace` as Merge in Review does with its
    /// defaults: a merge commit with the prefilled message or the agent's title, the same checks before, the synced
    /// files carried after, the Delete after it when asked.
    ///
    /// The host decides and words the answer. The window holds the workspace while it runs (Review busy, the workspace
    /// being merged or removed), tells the host what only it knows (``mergeRequest(of:caller:)``) and shows what the
    /// host did with the same notices as after a Merge in Review; the caller's own workspace goes once its turn ends.
    ///
    /// - Parameters:
    ///   - workspace: The workspace to merge.
    ///   - deleteAfter: True when the call asks for the Delete after the merge.
    ///   - caller: The id of the calling agent's pane.
    ///   - ask: How the host is asked.
    /// - Returns: What the agent reads.
    func mergeForAgent(_ workspace: WorkspaceModel, deleteAfter: Bool, caller: String, ask: HostChangeAsk) async
        -> MCPToolResult
    {
        let name = project?.toolName(of: workspace) ?? workspace.name
        guard let project, let app = project.app else {
            let report = AgentMerge(
                outcome: .refused(AgentDelete.gone(name)),
                workspace: name,
                target: "",
                folder: workspace.path
            )
            return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: true)
        }
        let key = PathKey.normalized(workspace.path)
        let holds = !isRunning && project.finishingByUser.insert(key).inserted
        var facts = WorkspaceChangeFacts(workspace: key)
        if holds {
            isRunning = true
        } else {
            facts.hold = isRunning ? .reviewBusy : .beingFinished
        }
        defer {
            if holds {
                isRunning = false
                project.finishingByUser.remove(key)
            }
        }
        var call = AgentMergeCall(
            workspace: workspace,
            name: name,
            caller: caller,
            id: UUID(),
            deleteAfter: deleteAfter,
            own: deleteAfter && isOwn(workspace, caller: caller)
        )
        // What is no workspace has no Merge to tell: the host refuses it.
        if holds, canMerge(workspace) { facts = await told(facts, call) }
        // What the window knows at the ask of its own workspace's Delete: the tabs opened since are new work.
        var asked = DeferredInHost(
            workspace: workspace,
            tabs: deleteAfter ? Set(project.tabs(for: workspace).map(\.id)) : [],
            target: mergeTarget(of: workspace).branch,
            merged: true
        )
        let answer: AgentToolAnswer
        do throws(HostError) {
            // The host reads the Review dialogs open now, not those the window told before the user closed one.
            await app.agentPlacements.sent()
            answer = try await ask(facts)
        } catch {
            return await lost(error, call, asked: asked, asksDelete: facts.merge != nil)
        }
        guard case .merged(let done)? = answer.change else {
            // Nothing ran under the id: no end of it comes.
            if deleteAfter { forget(call.id) }
            return answer.result
        }
        // The host decides whose workspace it is: it keeps the Delete of the caller's own for the end of the turn.
        call.own = deleteAfter && Self.defersDelete(done)
        if deleteAfter, !call.deletes || !done.outcome.wentIn { forget(call.id) }
        await show(done, call, target: asked.target)
        if call.own {
            if let read = done.facts { asked.target = read.into.branch }
            takeDeferred(done, asked: asked, caller: caller)
        }
        return answer.result
    }

    /// The Merge the window asks for once it holds the workspace of `call`: Review's facts, with the Delete after it
    /// under the call's id, followed until the host answers; why it keeps the workspace when it cannot tell them.
    private func told(_ facts: WorkspaceChangeFacts, _ call: AgentMergeCall) async -> WorkspaceChangeFacts {
        var facts = facts
        let workspace = call.workspace
        let request: MergeRequest
        do {
            request = try await mergeRequest(of: workspace, caller: call.caller)
        } catch {
            facts.hold = .kept(ErrorText.of(error))
            return facts
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace), let app = project?.app else {
            facts.hold = .kept(AgentDelete.gone(workspace.name))
            return facts
        }
        let undo = HostWorkspaceDeletes.seconds(of: app.trash.undo)
        facts.merge = WorkspaceChangeFacts.Merge(request: .workspace(request), delete: call.id, undoSeconds: undo)
        if call.deleteAfter {
            askedInHost.insert(call.id)
            deletingInHost[call.id] = DeletingInHost(workspace: workspace, byUser: false)
        }
        return facts
    }

    /// Shows what this Mac's host's merge for the agent's `call` did, with the notices of a Merge in Review; `target`
    /// is the branch the window reads it merging into.
    private func show(_ done: MergeDone, _ call: AgentMergeCall, target: String) async {
        let workspace = call.workspace
        switch done.outcome {
        case .stopped(let stop):
            // The merge's own checks right before git said why: nothing merged.
            let title = stop.rightBeforeGit ? "Nothing merged" : "\(call.name) not merged"
            notice = .failure(title: title, detail: stop.sentence)
        case .failed(let failure):
            notice = .failure(title: "Merge failed", detail: ErrorText.of(failure))
            await project?.refreshGit()
        case .syncedChanged:
            // An agent's merge writes no choices.
            break
        case .notCarried(let reason):
            project?.notice = .failure(title: "Synced files of \(workspace.name) not carried", detail: reason)
        case .conflicted(let files, _, let markers, _):
            marked(markers, of: workspace)
            let into = done.facts?.into.branch ?? target
            notice = .failure(
                title: "Not merged: \(workspace.name) can’t merge cleanly into \(into)",
                detail: "Conflicts: " + files.map(\.label).joined(separator: ", ") + "."
            )
        case .merged(let went):
            guard let read = done.facts else { break }
            let facts = MergeFacts(read: windowSpelling(read), of: workspace, unsentNotes: 0)
            let merged = await finishMerged(
                facts,
                went,
                deleteAfter: call.deletes,
                delete: call.id,
                asker: .agent(caller: call.caller, deletesAfterTurn: call.own)
            )
            if !merged.deleted { markOpen(went.markers, of: workspace) }
        case .alreadyMerged(let went):
            await carried(went, of: workspace, delete: call.deletes ? call.id : nil, facts: done.facts)
        }
    }

    /// Shows what the host did for an agent's merge of a workspace merged already: the synced files it carried, then
    /// the Delete after it, which `delete` names.
    private func carried(_ went: MergeWent, of workspace: WorkspaceModel, delete: UUID?, facts read: MergeDialogFacts?)
        async
    {
        if let carried = went.carried { _ = showMergeCarry(carried, of: workspace, byUser: true) }
        markOpen(went.markers, of: workspace)
        guard let delete, let read else { return }
        let facts = MergeFacts(read: windowSpelling(read), of: workspace, unsentNotes: 0)
        notice = nil
        // The Delete's notice is rewritten once it ends: only the last take is shown.
        await holdingNotices {
            let result = await takeDelete(went.deleted, delete: delete, of: facts)
            if case .deleted = result, notice == nil {
                notice = .deleted(
                    title: "\(workspace.name) deleted",
                    detail: "",
                    teardownFailed: false,
                    output: nil,
                    undo: nil
                )
            }
        }
        await project?.refreshGit()
        if target != nil { reload() }
    }

    /// True when the host keeps the Delete after the merge `done` for the end of the caller's turn.
    private static func defersDelete(_ done: MergeDone) -> Bool {
        switch done.outcome {
        case .merged(let went), .alreadyMerged(let went): went.deferred != nil
        default: false
        }
    }

    /// Shows what this Mac's host did of the Delete after the merge of the caller's own workspace.
    ///
    /// The host checked it as it merged and keeps it for the end of the turn: the window keeps what it knew at the ask
    /// (`asked`) for that end, whatever it shows. A refusal is not shown when the merge left synced files open, which
    /// the answer tells.
    private func takeDeferred(_ done: MergeDone, asked: DeferredInHost, caller: String) {
        let went: MergeWent?
        switch done.outcome {
        case .merged(let merged), .alreadyMerged(let merged): went = merged
        default: went = nil
        }
        switch went?.deferred {
        case .deferred?:
            deferredInHost[caller] = asked
        case .refused(let refusal)?:
            // Re-check after await: the workspace may have gone meanwhile.
            guard openConflicts(of: asked.workspace).isEmpty, isCurrent(asked.workspace) else { return }
            showKept(asked.workspace.name, refusal, merged: true)
        case nil:
            break
        }
    }

    /// The agent's answer to the Merge `call` whose ask of this Mac's host failed with `error`, and what the window
    /// shows of it; `asksDelete` when the window told the host the Merge and its Delete after it.
    private func lost(_ error: HostError, _ call: AgentMergeCall, asked: DeferredInHost, asksDelete: Bool) async
        -> MCPToolResult
    {
        // The host may keep its Delete for the end of the turn: its end tells how it went.
        if call.own, asksDelete, error == .outcomeUnknown { deferredInHost[call.caller] = asked }
        // Without the host's answer the window goes by where it places the caller: its own Delete runs under no id.
        if call.own { forget(call.id) }
        await lostMerge(of: call.workspace, error, delete: call.deletes && asksDelete ? call.id : nil)
        let report = AgentMerge(
            outcome: error == .outcomeUnknown ? .unknown : .refused(ErrorText.of(error)),
            workspace: call.name,
            target: asked.target,
            folder: call.workspace.path
        )
        return MCPToolResult(text: report.answer(undo: TrashKeeper.undoWindow), isError: true)
    }

    /// The synced files a carry into the target left open.
    private func openConflicts(of workspace: WorkspaceModel) -> [AgentFileConflict] {
        workspace.agentFileConflicts.filter { $0.direction == .toBase }
    }

    /// Tells when the host could not write conflict markers into the synced files a carry into the target left open.
    private func markOpen(_ markers: MarkedAgentFiles, of workspace: WorkspaceModel) {
        guard !openConflicts(of: workspace).isEmpty else { return }
        marked(markers, of: workspace)
    }

    /// True when an agent pane of `workspace` other than the caller's works or waits; `nil` counts all.
    func hasWorkingAgent(in workspace: WorkspaceModel, besides caller: String?) -> Bool {
        (project?.tabs(for: workspace) ?? []).flatMap(\.orderedPanes).contains { pane in
            pane.agentID != caller && pane.kind.isAgent && pane.displayStatus.isBusy
        }
    }

    /// The Review dialog open about `workspace`, `Merge`, `Conflicts` or `Delete`; `nil` when none is.
    ///
    /// A merge under it would leave the dialog showing what is no longer so.
    func openDialogName(of workspace: WorkspaceModel) -> String? {
        openDialog.flatMap { $0.workspace === workspace ? $0.name : nil }
    }

    /// The workspace the open Review dialog is about, with the dialog's name; `nil` without one.
    var openDialog: (workspace: WorkspaceModel, name: String)? {
        dialog.flatMap(Self.subject)
    }

    /// The workspace `dialog` is about, with its name: `Merge`, `Conflicts`, `Delete`; `nil` for one about none.
    static func subject(of dialog: ReviewDialog) -> (workspace: WorkspaceModel, name: String)? {
        switch dialog {
        case .merge(let facts): (facts.workspace, "Merge")
        case .conflict(let facts): (facts.workspace, "Merge")
        case .conflicts(let facts): (facts.workspace, "Conflicts")
        case .delete(let facts): (facts.workspace, "Delete")
        case .groupMerge(let facts): (facts.workspace, "Merge")
        default: nil
        }
    }

    /// True when `caller` is the pane of an agent in `workspace`.
    func isOwn(_ workspace: WorkspaceModel, caller: String) -> Bool {
        project?.tabs(for: workspace).contains { $0.orderedPanes.contains { $0.agentID == caller } } ?? false
    }

    /// Tells when the host could not write conflict markers into the synced files of `workspace`: the project's notice
    /// says why.
    private func marked(_ markers: MarkedAgentFiles, of workspace: WorkspaceModel) {
        if let failure = markers.failure {
            project?.notice = .failure(title: "Synced files of \(workspace.name) not updated", detail: failure)
        }
    }

    /// Why a workspace waiting for its agent's turn to end stays: what the user started since the ask, when its tabs
    /// were `asked`.
    ///
    /// - Parameters:
    ///   - workspace: The workspace that goes.
    ///   - asked: Its tabs at the ask: one opened since is the user's new work.
    ///   - paneID: The pane whose turn ended (Stop).
    /// - Returns: One sentence; `nil` when the workspace may go.
    func keepsAfterTurn(_ workspace: WorkspaceModel, tabs asked: Set<UUID>, paneID: String) -> String? {
        guard let project else { return nil }
        if let open = openDialogName(of: workspace) {
            return WorkspaceHold.openDialog(open).sentence(of: workspace.name)
        }
        if hasWorkingAgent(in: workspace, besides: nil) {
            return WorkspaceHold.agentWorking.sentence(of: workspace.name)
        }
        let tabs = project.tabs(for: workspace)
        if tabs.contains(where: { !asked.contains($0.id) }) { return "A tab was opened in it after the merge." }
        let others = tabs.filter { tab in !tab.orderedPanes.contains { $0.agentID == paneID } }
        let foregrounds = center?.delegate?.foregrounds(in: others) ?? [:]
        let programs = others.compactMap { project.runningPrograms(in: $0, foregrounds: foregrounds) }
        guard !programs.isEmpty else { return nil }
        let names = programs.flatMap(\.names)
        return names.isEmpty ? "A program runs in it." : "A program runs in it: " + names.joined(separator: ", ") + "."
    }

    /// Forgets the deletion this Mac's host keeps for the end of the turn of `paneID` once its pane closed: the host
    /// drops it without a word.
    ///
    /// Its process ended or started again, the host drops it and tells how it ended: what the window knew at the ask
    /// stays for that end.
    func forgetDeferredDelete(of paneID: String) {
        // One whose tabs retired for it waits for its end.
        guard deferredInHost[paneID]?.retired == nil else { return }
        deferredInHost[paneID] = nil
    }

    /// Brings the target's lines of the text files among `paths` into the workspace between conflict
    /// markers, as Update project does.
    ///
    /// - Returns: The files that got them; `nil` when the join did not run, with the project's notice of
    ///   why when it failed.
    func joinIntoWorkspace(_ paths: [String], of workspace: WorkspaceModel) async -> [String]? {
        guard let project else { return nil }
        let joinable = await project.joinableAgentFiles(paths, of: workspace)
        guard let open = await project.joinAgentFilesIntoCopy(joinable, of: workspace) else { return nil }
        let left = Set(open.map(\.path))
        return joinable.filter { !left.contains($0) }
    }
}
