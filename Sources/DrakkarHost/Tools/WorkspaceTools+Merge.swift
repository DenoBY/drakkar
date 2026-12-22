import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A workspace an agent's Merge takes, as the engine names it.
struct AgentMergeTarget: Sendable {
    let name: String
    /// Its folder, normalized.
    let key: String
    let folder: URL
    /// Its record, for a workspace of several repositories.
    let group: WorkspaceGroup?
    /// False for a worktree that is no workspace Drakkar made, such as an agent's copy.
    let isWorkspace: Bool
    let createdBy: WorkspaceCreator
    /// True when the user brought it back from the trash: it does not go by itself once merged.
    let cameBackFromTrash: Bool
    /// The branch it merges into, as the engine reads its parent.
    let into: String
}

/// How an agent asks for a Merge: what this Mac's window, or the engine for its own agent, tells of it, with the call's
/// title and Delete after it.
struct AgentMergeAsk: Sendable {
    let facts: WorkspaceChangeFacts
    /// Why the Merge does not run when ``facts`` has none.
    let missing: String
    /// The pane of the agent that asks.
    let agentID: String
    /// The client that asks, `""` for the engine's own agent.
    let origin: String
    let title: String?
    let deleteAfter: Bool
}

// The Merge an agent asks for with `merge_workspace`, the same for a server's agent and this Mac's: what keeps the
// workspace is refused in one order and the answer worded alike (`AgentMerge`, `GroupMergeResult`). This Mac's window
// tells what only it knows (`WorkspaceChangeFacts`): whether it holds the workspace, and the Merge as Review asks for it
// under the id it follows the Delete after it by; it shows what the engine did as its own Merge
// (`AgentToolAnswer.change`).
extension WorkspaceTools {
    /// Runs the Merge of `target` an agent asks for as `ask` tells it, by merge commit, with the Delete after it when
    /// asked; what keeps the workspace refuses first.
    ///
    /// - Returns: The answer, with what the Merge did for the window to show.
    func agentMerge(_ target: AgentMergeTarget, _ ask: AgentMergeAsk, on engine: isolated some WorkspaceToolsEngine)
        async
        -> AgentToolAnswer
    {
        if let group = target.group { return await agentGroupMerge(target, record: group, ask, on: engine) }
        var report = AgentMerge(
            outcome: .refused(""),
            workspace: target.name,
            target: target.into,
            folder: target.folder
        )
        let refuse = { (refusal: DeleteRefusal) -> AgentToolAnswer in
            report.outcome = .refused(refusal.reason)
            return AgentToolAnswer(
                text: report.answer(undo: EngineTrash.undoWindow),
                isError: true,
                change: .merged(MergeDone(outcome: .stopped(MergeStop(refusal))))
            )
        }
        guard target.isWorkspace else { return refuse(DeleteRefusal(reason: AgentMerge.notWorkspace(target.name))) }
        if let refusal = stop(target, folders: [target.key], ask, on: engine) { return refuse(refusal) }
        guard ask.facts.workspace == target.key, let merge = ask.facts.merge,
            case .workspace(let request) = merge.request,
            PathKey.normalized(request.workspace) == target.key, request.caller == ask.agentID
        else { return refuse(DeleteRefusal(reason: ask.missing)) }
        let params = MergeParams(
            request: request,
            way: .mergeCommit,
            title: ask.title,
            deleteAfter: ask.deleteAfter,
            delete: merge.delete,
            undoSeconds: merge.undoSeconds
        )
        let done = await engine.merge(params, origin: ask.origin)
        if let facts = done.facts { report.target = facts.into.branch }
        Self.take(done, into: &report)
        report.deletesByItself = AgentMerge.deletesByItself(
            deleteAsked: ask.deleteAfter,
            createdBy: target.createdBy,
            merged: report.outcome.isMerged,
            deleted: report.deleted,
            cameBackFromTrash: target.cameBackFromTrash
        )
        return AgentToolAnswer(
            text: report.answer(undo: EngineTrash.undoWindow),
            isError: report.isError,
            change: .merged(done)
        )
    }

    /// The Merge of the workspace of several repositories `record` an agent asks for: every project with commits into
    /// its own target by merge commits, all of them or none, with the Delete after it when asked.
    private func agentGroupMerge(
        _ target: AgentMergeTarget,
        record: WorkspaceGroup,
        _ ask: AgentMergeAsk,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let refuse = { (refusal: DeleteRefusal) -> AgentToolAnswer in
            let result = GroupMergeResult(workspace: target.name, refusal: refusal.reason)
            return AgentToolAnswer(
                text: result.answer(undo: EngineTrash.undoWindow),
                isError: true,
                change: .groupMerged(GroupMergeDone(refusal: refusal.reason, hold: refusal.hold))
            )
        }
        if let refusal = stop(target, folders: EngineRemovals.folders(of: record), ask, on: engine) {
            return refuse(refusal)
        }
        guard ask.facts.workspace == target.key, let merge = ask.facts.merge,
            case .group(let request) = merge.request,
            request.delete.group == record.id, request.delete.caller == ask.agentID, request.delete.copy == nil
        else { return refuse(DeleteRefusal(reason: ask.missing)) }
        let params = GroupMergeParams(
            request: request,
            way: .mergeCommit,
            title: ask.title,
            deleteAfter: ask.deleteAfter,
            delete: merge.delete,
            undoSeconds: merge.undoSeconds
        )
        let done = await engine.groupMerge(params, origin: ask.origin)
        var result = GroupMergeResult(
            workspace: target.name,
            projects: done.projects,
            leftOut: done.leftOut,
            refusal: done.refusal
        )
        switch done.deleted?.outcome {
        case .deferred?: result.deletesAfterTurn = true
        case .kept(let refusal)?: result.kept = refusal.reason
        case .removed(let removal)?:
            if removal.group == nil { result.deleted = true } else { result.kept = Self.groupStays(removal) }
        case nil: break
        }
        result.deletesByItself = AgentMerge.deletesByItself(
            deleteAsked: ask.deleteAfter,
            createdBy: target.createdBy,
            merged: result.isMerged,
            deleted: result.deleted,
            cameBackFromTrash: await cameBackFromTrash(record, on: engine)
        )
        return AgentToolAnswer(
            text: result.answer(undo: EngineTrash.undoWindow),
            isError: !result.isMerged,
            change: .groupMerged(done)
        )
    }

    /// True when a project's worktree of `record` came back from the trash: it is not deleted by itself once merged.
    private func cameBackFromTrash(_ record: WorkspaceGroup, on engine: isolated some WorkspaceToolsEngine) async
        -> Bool
    {
        for member in record.members {
            let key = PathKey.normalized(member.worktree)
            let entries = await engine.lists.current(of: member.project)?.entries ?? []
            if entries.contains(where: {
                PathKey.normalized($0.worktree.path) == key && $0.marker?.cameBackFromTrash == true
            }) {
                return true
            }
        }
        return false
    }

    /// Why an agent's Merge of `target` does not start: a Review dialog open about it, another agent at work there,
    /// or what the window holds it for; `nil` when it may.
    ///
    /// - Parameters:
    ///   - target: The workspace.
    ///   - folders: Its folder, with its projects' worktrees for a workspace of several repositories.
    ///   - ask: How the agent asks; its own turn keeps nothing.
    ///   - engine: The engine that answers.
    /// - Returns: The refusal, in the agent's words.
    private func stop(
        _ target: AgentMergeTarget,
        folders: Set<String>,
        _ ask: AgentMergeAsk,
        on engine: isolated some WorkspaceToolsEngine
    ) -> DeleteRefusal? {
        if let open = engine.openDialog(at: target.key) {
            return DeleteRefusal(.openDialog(open), of: target.name)
        }
        let busy = engine.busyStatuses(in: folders, besides: ask.agentID)
        if !busy.isEmpty { return DeleteRefusal(.busy(busy), of: target.name) }
        return ask.facts.hold?.refusal(of: target.name)
    }

    /// Words what the engine's Merge did for the agent's answer.
    private static func take(_ done: MergeDone, into report: inout AgentMerge) {
        switch done.outcome {
        case .stopped(let stop):
            report.outcome = .refused(stop.sentence)
        case .failed(let failure):
            report.outcome = .refused(ErrorText.of(failure))
        case .syncedChanged:
            report.outcome = .refused(AgentMerge.changedMeanwhile(report.workspace))
        case .notCarried(let reason):
            report.outcome = .refused(AgentMerge.notCarried(reason))
        case .conflicted(let files, let withUncommitted, let markers, _):
            report.outcome = .conflict(files, withUncommittedChanges: withUncommitted)
            report.markers = markers.paths
        case .merged(let went):
            report.outcome = .merged(commits: done.facts?.commits.count ?? 0, files: done.facts?.fileCount ?? 0)
            take(went, into: &report)
        case .alreadyMerged(let went):
            report.outcome = .alreadyMerged
            take(went, into: &report)
        }
    }

    /// Words what followed a merge that went in, or of a workspace merged already: its synced files, the stash, the
    /// Delete after it.
    private static func take(_ went: MergeWent, into report: inout AgentMerge) {
        if let carry = went.carried?.carry, carry.direction == .toBase {
            report.carried = carry.carried.count
            report.notCarried = carry.conflicts
            if !carry.conflicts.isEmpty { report.markers = went.markers.paths }
        }
        report.stash = went.stash
        switch went.deferred {
        case .deferred?: report.deletesAfterTurn = true
        // Synced files left open keep the workspace, which the answer tells already.
        case .refused(let refusal)? where report.notCarried.isEmpty: report.kept = refusal.reason
        case .refused?, nil: break
        }
        switch went.deleted?.outcome {
        case .removed(let result, _)?:
            if let reason = result.stopReason {
                report.kept = reason
            } else {
                report.deleted = true
            }
        case .kept(let refusal)?: report.kept = refusal.reason
        case nil: break
        }
    }
}
