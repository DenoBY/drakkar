import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Merge of a workspace of several repositories runs on the engine as a workspace's of one does: it reads every
// project, checks them all again, merges each or none and carries the root's synced files, then runs the Delete after
// it from what it read itself. A client shows the dialog, its notices and its dialogs' answers.
extension EngineRemovals {
    /// Reads what the Merge dialog of a workspace of several repositories shows.
    func groupMergeFacts(_ request: GroupMergeRequest, on engine: isolated HostEngine) async
        -> GroupMergeFactsAnswer
    {
        switch await groupMergeParts(of: request, on: engine) {
        case .failure(let refusal):
            return .refused(refusal.reason)
        case .success(let (group, parts)):
            do {
                return .facts(try await engine.merger.groupRead(request, group: group, parts: parts))
            } catch {
                return .failed(WorkspaceMerger.failure(error))
            }
        }
    }

    /// Merges a workspace of several repositories as the user confirmed it in the Merge dialog of the client `origin`,
    /// or as an agent asks.
    ///
    /// An agent's (`merge_workspace`) goes only while no other client's dialog is about the workspace and no other
    /// agent works there; it merges by merge commits. Neither runs while a Merge or Delete of the same folders does.
    ///
    /// A Delete after a merge that went in whole runs once the merge let the workspace go: the user's as the Delete
    /// dialog would with its defaults when nothing would be lost, an agent's by the checks of its Delete.
    func groupMerge(_ params: GroupMergeParams, origin: String, on engine: isolated HostEngine) async
        -> GroupMergeDone
    {
        let request = params.request
        let name = request.delete.told.name
        let refused = { (reason: String) in GroupMergeDone(refusal: reason) }
        defer { engine.mergeStops.end(params.id) }
        // A rebased branch cannot be put back should a later project fail.
        if params.way == .rebase || (!request.byUser && params.way != .mergeCommit) {
            return refused("Only the user squashes or rebases, in Review's Merge dialog.")
        }
        let group: WorkspaceGroup
        let parts: [WorkspaceMerger.GroupPart]
        switch await groupMergeParts(of: request, on: engine) {
        case .failure(let refusal): return refused(refusal.reason)
        case .success(let (found, read)): (group, parts) = (found, read)
        }
        let folder = PathKey.normalized(group.folder)
        let held = { (hold: WorkspaceHold) in GroupMergeDone(refusal: hold.sentence(of: name), hold: hold) }
        if !request.byUser {
            // The asking client checks its own dialogs as they are now: what it told may be a moment old.
            if let open = dialog(at: folder, besides: origin) { return held(.openDialog(open)) }
            let busy = engine.turns.busyStatuses(in: Self.folders(of: group), besides: request.caller)
            if !busy.isEmpty { return held(.busy(busy)) }
        }
        guard claimRemoval(of: folder) else { return held(.beingFinished) }
        var done = await mergeGroupClaimed(params, group: group, parts: parts, on: engine)
        releaseRemoval(of: folder)
        if done.isMerged {
            await engine.noteMergedInBacklog(of: group, commit: done.projects.lazy.compactMap(\.commit).first)
            // What went in may make the targets' other children merged too.
            for member in group.members { scheduleMergedChildren(of: member.project, on: engine) }
        }
        guard params.deleteAfter, done.isMerged else { return done }
        done.deleted = await deleteAfterGroupMerge(
            params,
            merged: done.facts?.projects ?? [],
            origin: origin,
            on: engine
        )
        return done
    }

    /// Reads and runs the merge of `group` once its folder is claimed for it.
    private func mergeGroupClaimed(
        _ params: GroupMergeParams,
        group: WorkspaceGroup,
        parts: [WorkspaceMerger.GroupPart],
        on engine: isolated HostEngine
    ) async -> GroupMergeDone {
        let facts: GroupMergeDialogFacts
        if let shown = params.confirmed {
            // What the client says it showed agrees with the key it was given under.
            guard GroupMergeDialogFacts.key(of: shown.projects) == shown.key else {
                let reason = WorkspaceMerger.changedMeanwhile(params.request.delete.told.name, byUser: true)
                return GroupMergeDone(leftOut: shown.leftOut, refusal: reason)
            }
            facts = shown
        } else {
            do {
                facts = try await engine.merger.groupRead(params.request, group: group, parts: parts)
            } catch {
                return GroupMergeDone(refusal: WorkspaceMerger.failure(error).reason)
            }
        }
        if let refusal = facts.refusal { return GroupMergeDone(leftOut: facts.leftOut, refusal: refusal, facts: facts) }
        let stops = engine.mergeStops
        let run = WorkspaceMerger.GroupRun(
            params: params,
            group: group,
            parts: parts,
            facts: facts,
            agents: engine.turns.mergeAgents(on: engine),
            records: await engine.groups.load(),
            isStopped: { stops.isStopped(params.id) }
        )
        return await engine.merger.runGroup(run)
    }

    /// The record of the workspace `request` names and its projects in the client's order; why not when the record is
    /// gone or a project's workspaces are not known.
    private func groupMergeParts(of request: GroupMergeRequest, on engine: isolated HostEngine) async
        -> Result<(WorkspaceGroup, [WorkspaceMerger.GroupPart]), DeleteRefusal>
    {
        guard let delete = await groupDelete(of: request.delete, on: engine) else {
            return .failure(DeleteRefusal(reason: Self.groupGone(request.delete)))
        }
        switch WorkspaceMerger.groupParts(of: delete.group, request: request, layouts: delete.layouts) {
        case .success(let parts): return .success((delete.group, parts))
        case .failure(let refusal): return .failure(refusal)
        }
    }

    /// The Delete asked for with a merge of a workspace of several repositories that went in whole: the user's now, as
    /// the Delete dialog would run it with its defaults when nothing would be lost and nothing asked about; an agent's by
    /// the checks of its Delete, its own once its turn ends, as deleting it now would end the call.
    ///
    /// - Parameters:
    ///   - params: The merge.
    ///   - merged: The projects that went in, whose tips their targets hold now.
    ///   - origin: The client that asked.
    ///   - engine: The engine whose workspaces these are.
    /// - Returns: What the Delete did, that it waits for the caller's turn, or why the workspace stays.
    private func deleteAfterGroupMerge(
        _ params: GroupMergeParams,
        merged: [GroupMergeProject],
        origin: String,
        on engine: isolated HostEngine
    ) async -> GroupDeleteDone {
        let request = Self.deleteRequest(params.request.delete, after: merged)
        let deleteParams = GroupDeleteParams(request: request, id: params.delete, undoSeconds: params.undoSeconds)
        let kept = { (reason: String) in GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: reason))) }
        guard let delete = await groupDelete(of: request, on: engine) else { return kept(Self.groupGone(request)) }
        let folder = PathKey.normalized(delete.group.folder)
        // Its end is told with its id, kept before it ran too: the client that asked forgets it then.
        let ended = { (done: GroupDeleteDone) in
            self.tellEnd(of: request, delete.group, done, delete: params.delete, on: engine)
            return done
        }
        // An agent's goes by the checks of its Delete (`delete_workspace`): no dialog asks the user what it would lose.
        let byAgent = !params.request.byUser
        if byAgent, delete.copy != nil { return ended(kept("Only the user deletes an agent's copy.")) }
        if byAgent, let stop = await agentStop(request, delete, on: engine) { return ended(stop) }
        if let hold = claimGroupRemoval(of: folder, on: engine) {
            return ended(GroupDeleteDone(outcome: .kept(DeleteRefusal(hold, of: request.told.name))))
        }
        defer { releaseRemoval(of: folder) }
        let read: GroupRemovalRead
        switch await engine.deleter.groupRead(delete, agents: engine.turns.deleteAgents(on: engine)) {
        case .success(let found): read = found
        case .failure(let refusal): return ended(GroupDeleteDone(outcome: .kept(refusal)))
        }
        let choice = RemovalChoice(deleteBranch: request.told.branchChoice)
        let refusal: DeleteRefusal?
        if byAgent {
            let reason = await engine.deleter.groupAgentRefusal(read, of: delete.group, choice: choice)
            refusal = reason.map { DeleteRefusal(reason: $0) }
        } else {
            refusal = Self.userRefusal(read, choice: choice, name: request.told.name)
        }
        if let refusal { return ended(GroupDeleteDone(outcome: .kept(refusal))) }
        return await runGroupDelete(
            delete,
            request: request,
            read: read,
            choice: choice,
            params: deleteParams,
            origin: origin,
            byAgent: byAgent,
            on: engine
        )
    }

    /// The Delete's request with the tips the merge took as the projects' merged ones: a squash leaves the branches'
    /// own commits outside their targets.
    private static func deleteRequest(_ asked: GroupDeleteRequest, after merged: [GroupMergeProject])
        -> GroupDeleteRequest
    {
        var request = asked
        for project in merged {
            let key = PathKey.normalized(project.project)
            guard let index = request.told.members.firstIndex(where: { PathKey.normalized($0.project) == key }) else {
                continue
            }
            request.told.members[index].mergedTip = project.tip
        }
        return request
    }

    /// Why the user's Delete after a merge keeps the workspace by what was read: what the Delete dialog would ask
    /// about; `nil` when it goes.
    private static func userRefusal(_ read: GroupRemovalRead, choice: RemovalChoice, name: String) -> DeleteRefusal? {
        switch read.outcome(choice) {
        case .ready: nil
        case .blocked(let reason): DeleteRefusal(reason: reason)
        case .needsConfirmation: DeleteRefusal(.needsConfirmation, of: name)
        }
    }
}
