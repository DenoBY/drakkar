import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Merge of a workspace of one repository: the engine reads it, checks it, asks git and carries the synced files,
// then runs the Delete after it as its own Delete after a merge, from the facts it read itself. A client shows the
// dialog, its notices and its dialogs' answers.
extension HostEngine {
    /// What the engine's Merge reads and checks with.
    var merger: WorkspaceMerger { WorkspaceMerger(deleter: deleter) }

    /// Reads what the Merge dialog of a workspace shows.
    func mergeFacts(_ request: MergeRequest) async -> MergeFactsAnswer {
        do {
            guard let read = try await merger.read(request) else { return .noBranch }
            return .facts(read.facts)
        } catch {
            return .failed(WorkspaceMerger.failure(error))
        }
    }

    /// Merges a workspace as the user confirmed it in the Merge dialog of the client `origin`, or as an agent asks.
    ///
    /// An agent's (`merge_workspace`) goes only while no other client's dialog is about the workspace and no other
    /// agent works there. Neither runs while a Merge or Delete of the same folders does.
    ///
    /// A Delete after the merge runs once the merge let the workspace go, by the checks of a Delete after a merge
    /// (``deleteAfterMerge(_:_:origin:)``), with what the merge read: the client's word is not taken for it.
    func merge(_ params: MergeParams, origin: String) async -> MergeDone {
        let request = params.request
        let key = PathKey.normalized(request.workspace)
        let refused = { (reason: String) in MergeDone(outcome: .stopped(MergeStop(reason: reason))) }
        if !request.byUser {
            // The asking client checks its own dialogs as they are now: what it told may be a moment old.
            if let open = dialog(at: key, besides: origin) {
                return refused("\(request.told.name) is open in Review's \(open) dialog.")
            }
            let busy = busyStatuses(in: [key], besides: request.caller)
            if !busy.isEmpty { return refused(AgentStatus.busyRefusal(of: request.told.name, statuses: busy)) }
        }
        guard claimRemoval(of: key) else {
            mergeStops.end(params.id)
            return refused("It is being merged or removed right now. Try again when that is done.")
        }
        let stops = mergeStops
        let ran = await merger.run(params, agents: mergeAgents) { stops.isStopped(params.id) }
        mergeStops.end(params.id)
        deletes.removing.remove(key)
        // A branch that went in now, not one merged already, moves the tasks worked on there, before a Delete after it
        // sends them back to Todo.
        if case .merged(let went) = ran.done.outcome, let into = ran.done.facts?.into {
            await noteMergedInBacklog(of: request, into: into, commit: went.commit ?? went.tip)
        }
        // What went in may make the target's other children merged too.
        if ran.mergedTip != nil { scheduleMergedChildren(of: request.project) }
        guard let after = ran.deleteAfter else { return ran.done }
        return await delete(after: after, ran, params: params, origin: origin)
    }

    /// Runs the Delete a merge that let the workspace go asked for: the asking agent's own workspace once its turn ends,
    /// any other now.
    private func delete(after: AfterMerge, _ ran: WorkspaceMerger.Ran, params: MergeParams, origin: String) async
        -> MergeDone
    {
        let request = params.request
        let key = PathKey.normalized(request.workspace)
        var done = ran.done
        var delete = request.delete
        // The tip the merge took is merged: its synced files go to the target with the folder.
        delete.told.mergedTip = ran.mergedTip
        let own = places.workspace(of: request.caller).map { PathKey.normalized(URL(filePath: $0.folder)) } == key
        if !request.byUser, own {
            // Deleting its own folder now would end the call: it goes once its turn ends, checked now and then.
            return await deferAfterMerge(delete, done: done, request: request, key: key)
        }
        let deleteParams = WorkspaceDeleteParams(request: delete, id: params.delete, undoSeconds: params.undoSeconds)
        let deleted = await deleteAfterMerge(deleteParams, after, origin: origin)
        switch done.outcome {
        case .merged(var went):
            went.deleted = deleted
            if case .kept = deleted.outcome, !request.byUser {
                went.markers = await marksOpenConflicts(of: request, key: key) ?? went.markers
            }
            done.outcome = .merged(went)
        case .alreadyMerged(var went):
            went.deleted = deleted
            done.outcome = .alreadyMerged(went)
        default:
            break
        }
        return done
    }

    /// Leaves the asking agent's own workspace, merged, to the end of its turn by the checks of its Delete then
    /// (``delete(_:)``); one those checks keep gets the target's lines of its synced files the carry left open.
    private func deferAfterMerge(_ delete: WorkspaceDeleteRequest, done: MergeDone, request: MergeRequest, key: String)
        async -> MergeDone
    {
        let answer = await self.delete(delete)
        var done = done
        let marks = { (went: MergeWent) async -> MarkedAgentFiles in
            guard case .refused = answer else { return went.markers }
            return await self.marksOpenConflicts(of: request, key: key) ?? went.markers
        }
        switch done.outcome {
        case .merged(var went):
            went.deferred = answer
            went.markers = await marks(went)
            done.outcome = .merged(went)
        case .alreadyMerged(var went):
            went.deferred = answer
            went.markers = await marks(went)
            done.outcome = .alreadyMerged(went)
        default:
            break
        }
        return done
    }

    /// Gives the synced files the carry after an agent's merge left open the target's lines between conflict markers,
    /// once the Delete after it kept the workspace.
    ///
    /// - Returns: The files that got them; `nil` when a Merge or Delete of the workspace runs meanwhile.
    private func marksOpenConflicts(of request: MergeRequest, key: String) async -> MarkedAgentFiles? {
        // Written under the claim: a Delete of it meanwhile would remove the folder under the write.
        guard claimRemoval(of: key) else { return nil }
        defer { deletes.removing.remove(key) }
        guard let read = try? await merger.read(request) else { return nil }
        return await merger.markOpenConflicts(of: request.workspace, read: read)
    }

    /// What the engine's Merge reads of the agents.
    var mergeAgents: WorkspaceMerger.Agents {
        WorkspaceMerger.Agents(
            busy: { [weak self] folders, besides in await self?.busyStatuses(in: folders, besides: besides) ?? [] }
        )
    }
}
