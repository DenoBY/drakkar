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
extension WorkspaceTools {
    /// Runs the Delete of `target` an agent asks for as `ask` tells it: the caller's own once its turn ends, any other
    /// now; what keeps the workspace refuses first.
    ///
    /// - Returns: The answer, with what the Delete did for the window to show.
    func agentDelete(_ target: AgentDeleteTarget, _ ask: AgentDeleteAsk, on engine: isolated HostEngine) async
        -> AgentToolAnswer
    {
        if let group = target.group { return await agentGroupDelete(target, record: group, ask, on: engine) }
        let own = engine.places.workspace(of: ask.agentID).map { PathKey.normalized($0.folder) } == target.key
        var report = AgentDelete(outcome: .refused(""), workspace: target.name)
        let refuse = { (refusal: DeleteRefusal) -> AgentToolAnswer in
            report.outcome = .refused(refusal.reason)
            let change: WorkspaceToolChange =
                own ? .deferred(.refused(refusal)) : .deleted(DeleteDone(outcome: .kept(refusal)))
            return AgentToolAnswer(text: report.answer(undo: EngineTrash.undoWindow), isError: true, change: change)
        }
        guard target.isWorkspace else { return refuse(DeleteRefusal(reason: AgentDelete.notWorkspace(target.name))) }
        if let refusal = await stop(target, folders: [target.key], ask, on: engine) { return refuse(refusal) }
        guard ask.facts.workspace == target.key, case .workspace(let params)? = ask.facts.delete,
            PathKey.normalized(params.request.workspace) == target.key, params.request.caller == ask.agentID
        else { return refuse(DeleteRefusal(reason: ask.missing)) }
        // Deleting its own folder now would end the call: it goes once the caller's turn ends.
        if own {
            let answer = await engine.removals.delete(params.request, on: engine)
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
        let done = await engine.removals.deleteNow(params, origin: ask.origin, on: engine)
        Self.take(done, into: &report)
        return AgentToolAnswer(
            text: report.answer(undo: EngineTrash.undoWindow),
            isError: report.isError,
            change: .deleted(done)
        )
    }

    /// The Delete of the workspace of several repositories `record` an agent asks for: every project's worktree and
    /// then the folder; the caller's own once its turn ends, any other now.
    private func agentGroupDelete(
        _ target: AgentDeleteTarget,
        record: WorkspaceGroup,
        _ ask: AgentDeleteAsk,
        on engine: isolated HostEngine
    ) async -> AgentToolAnswer {
        let refuse = { (refusal: DeleteRefusal) -> AgentToolAnswer in
            let report = AgentGroupDelete(outcome: .refused(refusal.reason), workspace: target.name)
            return AgentToolAnswer(
                text: report.answer(undo: EngineTrash.undoWindow),
                isError: true,
                change: .groupDeleted(GroupDeleteDone(outcome: .kept(refusal)))
            )
        }
        let folders = EngineRemovals.folders(of: record)
        if let refusal = await stop(target, folders: folders, ask, on: engine) { return refuse(refusal) }
        guard ask.facts.workspace == target.key, case .group(let params)? = ask.facts.delete,
            params.request.group == record.id, params.request.caller == ask.agentID, params.request.copy == nil
        else { return refuse(DeleteRefusal(reason: ask.missing)) }
        let done = await engine.removals.groupDelete(params, origin: ask.origin, on: engine)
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
    ///   - engine: The engine that answers.
    /// - Returns: The refusal, in the agent's words.
    private func stop(
        _ target: AgentDeleteTarget,
        folders: Set<String>,
        _ ask: AgentDeleteAsk,
        on engine: isolated HostEngine
    ) async -> DeleteRefusal? {
        let name = target.name
        let hold = ask.facts.hold
        if let open = engine.removals.dialog(at: target.key) { return DeleteRefusal(.openDialog(open), of: name) }
        let busy = engine.turns.busyStatuses(in: folders, besides: ask.agentID)
        if !busy.isEmpty { return DeleteRefusal(.busy(busy), of: name) }
        // Review busy keeps a workspace of several repositories before what runs in it, as the window does.
        if target.group != nil, hold == .reviewBusy { return DeleteRefusal(.reviewBusy, of: name) }
        if let running = await running(in: target, rows: ask.rows, on: engine) {
            return DeleteRefusal(running, of: name)
        }
        return hold?.refusal(of: name)
    }

    /// What runs in `target` that keeps a Delete from it: as the window's rows show it being made or deleted, else as
    /// the engine counts creations and removals; the setups the engine and its clients run, and those the window told.
    private func running(in target: AgentDeleteTarget, rows: WorkspaceRowsFacts?, on engine: isolated HostEngine) async
        -> WorkspaceHold?
    {
        let now = await engine.tools.settings.runningNow(on: engine)
        let busy = { (key: String) in rows?.row(at: key)?.busy }
        let creating = rows == nil ? now.creating.contains(target.key) : busy(target.key) == .creating
        guard let record = target.group else {
            guard rows != nil else { return now.keepingDelete(of: target.key) }
            if creating { return .beingCreated }
            if busy(target.key) == .deleting { return .beingDeleted }
            return now.byPath[target.key] == nil ? nil : .setupRunning
        }
        if creating { return .beingCreated }
        for key in [target.key] + record.members.map({ PathKey.normalized($0.worktree) }) {
            let removing = rows == nil ? now.removing.contains { PathKey.isWithin(key, $0) } : busy(key) == .deleting
            if removing { return .beingDeleted }
            if now.byPath[key] != nil { return .setupRunning }
        }
        return nil
    }
}
