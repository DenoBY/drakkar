import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A workspace an agent's Delete takes, as the engine names it.
struct AgentDeleteTarget: Sendable {
    let name: String
    /// Its folder, normalized.
    let key: String
    /// Its record, for a workspace of several repositories.
    let group: WorkspaceGroup?
    /// False for a worktree that is no workspace Drakkar made, such as an agent's copy.
    let isWorkspace: Bool
}

/// How an agent asks for a Delete: what this Mac's window, or the engine for its own agent, tells of it.
struct AgentDeleteAsk: Sendable {
    let facts: WorkspaceChangeFacts
    /// What this Mac's window shows of the project's workspaces: being made or deleted; `nil` for none.
    let rows: WorkspaceRowsFacts?
    /// Why the Delete does not run when ``facts`` has none.
    let missing: String
    /// The pane of the agent that asks.
    let agentID: String
    /// The client that asks, `""` for the engine's own agent.
    let origin: String
}

// The Delete an agent asks for with `delete_workspace`, or a trial's of `try_workspace_setup`, the same for a server's
// agent and this Mac's: what keeps the workspace is refused in one order and the answer worded alike. This Mac's window
// tells what only it knows (`WorkspaceChangeFacts`): whether it holds the workspace for the Delete, and the Delete as
// Review asks for it under the id it follows; it shows what the engine did as its own Delete (`AgentToolAnswer.change`).
extension HostEngine {
    /// Runs the Delete of `target` an agent asks for as `ask` tells it: the caller's own once its turn ends, any other
    /// now; what keeps the workspace refuses first.
    ///
    /// - Returns: The answer, with what the Delete did for the window to show.
    func agentDelete(_ target: AgentDeleteTarget, _ ask: AgentDeleteAsk) async -> AgentToolAnswer {
        if let group = target.group { return await agentGroupDelete(target, record: group, ask) }
        let own = places.workspace(of: ask.agentID).map { PathKey.normalized(URL(filePath: $0.folder)) } == target.key
        var report = AgentDelete(outcome: .refused(""), workspace: target.name)
        let refuse = { (reason: String) -> AgentToolAnswer in
            report.outcome = .refused(reason)
            let refusal = DeleteRefusal(reason: reason)
            let change: WorkspaceToolChange =
                own ? .deferred(.refused(refusal)) : .deleted(DeleteDone(outcome: .kept(refusal)))
            return AgentToolAnswer(text: report.answer(undo: EngineTrash.undoWindow), isError: true, change: change)
        }
        guard target.isWorkspace else { return refuse(AgentDelete.notWorkspace(target.name)) }
        if let reason = await stop(target, folders: [target.key], ask) { return refuse(reason) }
        guard ask.facts.workspace == target.key, case .workspace(let params)? = ask.facts.delete,
            PathKey.normalized(params.request.workspace) == target.key, params.request.caller == ask.agentID
        else { return refuse(ask.missing) }
        // Deleting its own folder now would end the call: it goes once the caller's turn ends.
        if own {
            let answer = await delete(params.request)
            switch answer {
            case .deferred(let keptBranch):
                report.outcome = .deletesAfterTurn
                report.keptBranch = keptBranch
            case .refused(let refusal):
                report.outcome = .refused(refusal.reason)
            }
            return AgentToolAnswer(
                text: report.answer(undo: EngineTrash.undoWindow),
                isError: report.isError,
                change: .deferred(answer)
            )
        }
        let done = await deleteNow(params, origin: ask.origin)
        Self.take(done, into: &report)
        return AgentToolAnswer(
            text: report.answer(undo: EngineTrash.undoWindow),
            isError: report.isError,
            change: .deleted(done)
        )
    }

    /// The Delete of the workspace of several repositories `record` an agent asks for: every project's worktree and
    /// then the folder; the caller's own once its turn ends, any other now.
    private func agentGroupDelete(_ target: AgentDeleteTarget, record: WorkspaceGroup, _ ask: AgentDeleteAsk) async
        -> AgentToolAnswer
    {
        let refuse = { (reason: String) -> AgentToolAnswer in
            let report = AgentGroupDelete(outcome: .refused(reason), workspace: target.name)
            return AgentToolAnswer(
                text: report.answer(undo: EngineTrash.undoWindow),
                isError: true,
                change: .groupDeleted(GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: reason))))
            )
        }
        if let reason = await stop(target, folders: Self.folders(of: record), ask) { return refuse(reason) }
        guard ask.facts.workspace == target.key, case .group(let params)? = ask.facts.delete,
            params.request.group == record.id, params.request.caller == ask.agentID, params.request.copy == nil
        else { return refuse(ask.missing) }
        let done = await groupDelete(params, origin: ask.origin)
        let report = Self.report(of: done, named: target.name)
        return AgentToolAnswer(
            text: report.answer(undo: EngineTrash.undoWindow),
            isError: report.isError,
            change: .groupDeleted(done)
        )
    }

    /// Why an agent's Delete of `target` does not start: a Review dialog open about it, another agent at work there,
    /// what runs in it, or what the window holds it for; `nil` when it may.
    ///
    /// - Parameters:
    ///   - target: The workspace.
    ///   - folders: Its folder, with its projects' worktrees for a workspace of several repositories.
    ///   - ask: How the agent asks; its own turn keeps nothing.
    /// - Returns: The refusal in the agent's words.
    private func stop(_ target: AgentDeleteTarget, folders: Set<String>, _ ask: AgentDeleteAsk) async -> String? {
        let name = target.name
        let hold = ask.facts.hold
        if let open = dialog(at: target.key) { return AgentDelete.openDialog(name, open) }
        let busy = busyStatuses(in: folders, besides: ask.agentID)
        if !busy.isEmpty { return AgentStatus.busyRefusal(of: name, statuses: busy) }
        let group = target.group != nil
        // Review busy keeps a workspace of several repositories before what runs in it, as the window always did.
        if group, hold == .reviewBusy { return AgentDelete.reviewBusy }
        if let running = await running(in: target, rows: ask.rows) {
            return group
                ? AgentGroupDelete.refusal(of: name, while: running) : AgentDelete.refusal(of: name, while: running)
        }
        switch hold {
        case .reviewBusy?: return AgentDelete.reviewBusy
        case .beingFinished?: return AgentDelete.beingFinished
        case .addingProject?: return AgentGroupDelete.addingProject
        case .kept(let reason)?: return reason
        case nil: return nil
        }
    }

    /// What runs in `target` that keeps a Delete from it: as the window's rows show it being made or deleted, else as
    /// the engine counts creations and removals; the setups the engine and its clients run, and those the window told.
    private func running(in target: AgentDeleteTarget, rows: WorkspaceRowsFacts?) async -> AgentDelete.Running? {
        let now = await runningNow()
        let busy = { (key: String) in rows?.row(at: key)?.busy }
        let creating = rows == nil ? now.creating.contains(target.key) : busy(target.key) == .creating
        guard let record = target.group else {
            guard rows != nil else { return now.keepingDelete(of: target.key) }
            if creating { return .creation }
            if busy(target.key) == .deleting { return .removal }
            return now.byPath[target.key].map { $0 == .fullSetup ? .fullSetup : .command }
        }
        if creating { return .creation }
        for key in [target.key] + record.members.map({ PathKey.normalized($0.worktree) }) {
            let removing = rows == nil ? now.removing.contains { PathKey.isWithin(key, $0) } : busy(key) == .deleting
            if removing { return .removal }
            if now.byPath[key] != nil { return .command }
        }
        return nil
    }
}
