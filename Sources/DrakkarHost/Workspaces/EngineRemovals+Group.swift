import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The Delete of a workspace of several repositories runs on the engine as a workspace's does: the user's as the
// dialog showed it, an agent's by the checks of a Delete without the user — its own once its turn is over. Before the
// folders go the engine asks the clients to retire their tabs; once the removals ran it keeps the workspace's record
// for the projects that stayed, or forgets it, and tells every client how it ended.
extension EngineRemovals {
    /// Reads what the Delete dialog of a workspace of several repositories shows.
    func groupDeleteFacts(_ request: GroupDeleteRequest, on engine: isolated some RemovalsEngine) async
        -> GroupDeleteFactsAnswer
    {
        guard let delete = await groupDelete(of: request, on: engine) else {
            return .refused(DeleteRefusal(reason: Self.groupGone(request)))
        }
        switch await readGroup(delete, on: engine) {
        case .success(let read):
            return .facts(
                GroupDeleteDialogFacts(read: read, group: delete.group, defaultChoice: Self.defaultChoice(delete))
            )
        case .failure(let refusal):
            return .refused(refusal)
        }
    }

    /// Reads what the Delete takes; a copy none of whose projects' copies git lists is nothing to delete.
    private func readGroup(_ delete: WorkspaceDeleter.GroupDelete, on engine: isolated some RemovalsEngine) async
        -> Result<GroupRemovalRead, DeleteRefusal>
    {
        if let failure = delete.copy?.failure { return .failure(DeleteRefusal(reason: failure)) }
        let read = await engine.deleter.groupRead(delete, agents: engine.deleteAgents())
        if delete.copy != nil, case .success(let found) = read, found.removals.isEmpty {
            return .failure(DeleteRefusal(reason: DeleteWords.noCopyListed))
        }
        return read
    }

    /// What the Delete does unless the user picks otherwise: the branches as Settings say; a copy's, which Drakkar's
    /// hook made, go once merged, as they are no branches of the user's.
    private static func defaultChoice(_ delete: WorkspaceDeleter.GroupDelete) -> RemovalChoice {
        RemovalChoice(deleteBranch: delete.copy == nil ? delete.told.branchChoice : .ifMerged)
    }

    /// Deletes a workspace of several repositories as the client `origin` asks: as the user confirmed it, the Delete
    /// runs only while every project is no riskier than the dialog showed; without, as an agent asks for it, what the
    /// dialog would ask about keeps the workspace, and the caller's own goes once its turn is over.
    ///
    /// - Returns: What the removals did, that it waits for the caller's turn, or why the workspace stays.
    func groupDelete(
        _ params: GroupDeleteParams,
        origin: String,
        isAgreedOnDevice: Bool = false,
        on engine: isolated some RemovalsEngine
    ) async -> GroupDeleteDone {
        let request = params.request
        let kept = { (reason: String) in GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: reason))) }
        guard let delete = await groupDelete(of: request, on: engine) else { return kept(Self.groupGone(request)) }
        // Only the user deletes a subagent's copy, in the Delete dialog.
        if delete.copy != nil, params.confirmed == nil { return kept("Only the user deletes an agent's copy.") }
        if params.confirmed == nil, let stop = await agentStop(request, delete, on: engine) { return stop }
        let folder = PathKey.normalized(delete.folder)
        if let hold = claimGroupRemoval(of: folder, on: engine) {
            return GroupDeleteDone(outcome: .kept(DeleteRefusal(hold, of: request.told.name)))
        }
        defer { releaseRemoval(of: folder) }
        let read: GroupRemovalRead
        switch await readGroup(delete, on: engine) {
        case .success(let found): read = found
        case .failure(let refusal): return GroupDeleteDone(outcome: .kept(refusal))
        }
        let choice: RemovalChoice
        if let confirmed = params.confirmed {
            switch Self.confirmedChoice(confirmed, read: read, of: delete) {
            case .success(let agreed): choice = agreed
            case .failure(let stop): return stop.done
            }
        } else {
            choice = RemovalChoice(deleteBranch: request.told.branchChoice)
            if let reason = await engine.deleter.groupAgentRefusal(read, of: delete.group, choice: choice) {
                return kept(reason)
            }
        }
        return await runGroupDelete(
            delete,
            request: request,
            read: read,
            choice: choice,
            params: params,
            origin: origin,
            byAgent: params.confirmed == nil,
            isAgreedOnDevice: isAgreedOnDevice,
            on: engine
        )
    }

    /// Why an agent's Delete of a workspace of several repositories does not run now: a dialog open about it, another
    /// agent at work there, or the caller's own workspace, which waits for the end of its turn; `nil` when it runs.
    func agentStop(
        _ request: GroupDeleteRequest,
        _ delete: WorkspaceDeleter.GroupDelete,
        on engine: isolated some RemovalsEngine
    ) async -> GroupDeleteDone? {
        let kept = { (hold: WorkspaceHold) in
            GroupDeleteDone(outcome: .kept(DeleteRefusal(hold, of: request.told.name)))
        }
        let folder = PathKey.normalized(delete.group.folder)
        if let open = dialog(at: folder) { return kept(.openDialog(open)) }
        let busy = engine.busyStatuses(in: Self.folders(of: delete.group), besides: request.caller)
        if !busy.isEmpty { return kept(.busy(busy)) }
        // Deleting its own folder now would end the call: that Delete waits for the end of its turn.
        guard let own = engine.places.workspace(of: request.caller).map({ PathKey.normalized($0.folder) }),
            PathKey.isWithin(own, folder)
        else { return nil }
        return await deferGroupDelete(request, delete, on: engine)
    }

    /// Why a confirmed Delete stops before it runs, with its answer.
    private struct ConfirmedStop: Error {
        var done: GroupDeleteDone
    }

    /// The choice the user confirmed, while every project read now is no riskier than what `confirmed` showed under
    /// its key; otherwise the answer that stops it, with what to approve when something got riskier.
    private static func confirmedChoice(
        _ confirmed: GroupDeleteConfirmation,
        read: GroupRemovalRead,
        of delete: WorkspaceDeleter.GroupDelete
    ) -> Result<RemovalChoice, ConfirmedStop> {
        // What the client says it showed agrees with the key it was given under.
        guard GroupDeleteDialogFacts.key(of: confirmed.read) == confirmed.key else {
            let refusal = DeleteRefusal(reason: RemovalSnapshot.changedMeanwhile)
            return .failure(ConfirmedStop(done: GroupDeleteDone(outcome: .kept(refusal))))
        }
        guard let change = read.change(since: confirmed.read, choice: confirmed.choice) else {
            return .success(confirmed.choice)
        }
        let facts = GroupDeleteDialogFacts(read: read, group: delete.group, defaultChoice: defaultChoice(delete))
        let done = GroupDeleteDone(
            outcome: .kept(DeleteRefusal(reason: change)),
            approval: GroupDeleteApproval(facts: facts, change: change)
        )
        return .failure(ConfirmedStop(done: done))
    }

    /// Runs the checked Delete of a workspace of several repositories: plans every project with `choice`, removes them
    /// once the clients retired the tabs, keeps the record of what stayed and tells every client how it ended.
    ///
    /// An agent's Delete (`byAgent`) has no dialog that agreed to stop the agents there.
    func runGroupDelete(  // swiftlint:disable:this function_parameter_count
        _ delete: WorkspaceDeleter.GroupDelete,
        request: GroupDeleteRequest,
        read: GroupRemovalRead,
        choice: RemovalChoice,
        params: GroupDeleteParams?,
        origin: String?,
        byAgent: Bool,
        isAgreedOnDevice: Bool = false,
        mergedInto: MergeTarget? = nil,
        on engine: isolated some RemovalsEngine
    ) async -> GroupDeleteDone {
        let keptBranch = read.removals.first.flatMap { first in
            first.snapshot.effective(choice).deleteBranch == .keep ? first.snapshot.targetMember?.branch : nil
        }
        let plans: [[RemovalStep]]
        switch read.plans(choice) {
        case .success(let steps): plans = steps
        case .failure(let refusal): return GroupDeleteDone(outcome: .kept(refusal), keptBranch: keptBranch)
        }
        let group = delete.group
        let folder = PathKey.normalized(delete.folder)
        let undo = params?.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        // One at the end of its turn counts its own agent as any other.
        let besides = params == nil ? nil : request.caller
        let working = { @Sendable () async -> DeleteRefusal? in
            guard byAgent else { return nil }
            let busy = await engine.isolated {
                $0.busyStatuses(in: EngineRemovals.folders(of: group), besides: besides)
            }
            return busy.isEmpty ? nil : DeleteRefusal(.agentWorking, of: request.told.name)
        }
        let retire: @Sendable ([URL], UUID) async -> DeleteRefusal? = { folders, batch in
            // Read right before the tabs retire, as a prompt typed since the checks would start a turn there.
            if let busy = await working() { return busy }
            let retiring = DeleteRetiring(
                id: UUID(),
                project: group.root,
                workspace: delete.folder,
                name: request.told.name,
                caller: request.caller,
                folders: folders,
                batch: batch,
                delete: params?.id,
                group: group.id,
                mergedInto: mergedInto,
                isAgreedOnDevice: isAgreedOnDevice ? true : nil
            )
            // A merged child with no client to ask goes only while what the engine places there is idle agents.
            if mergedInto != nil, await engine.subscribers(of: .workspaces).isEmpty,
                await !engine.isolated({
                    $0.onlyIdleAgentsPlaced(in: Set(folders.map(PathKey.normalized) + [folder]))
                })
            {
                return DeleteRefusal(.notOnlyIdleAgents, of: request.told.name)
            }
            if let kept = await engine.isolated({ await $0.removals.askToRetire(retiring, on: $0) }) { return kept }
            // Re-check after await: an agent may have started there, or a dialog opened about it, while the clients
            // answered; the dialog of the user's own Delete closed as it started.
            if let busy = await working() { return busy }
            return await engine.isolated {
                await $0.removals.lastHold(
                    of: (request.told.name, folder),
                    besides: byAgent ? nil : origin,
                    stoppingWorkIn: isAgreedOnDevice ? folders + [delete.folder] : [],
                    on: $0
                )
            }
        }
        let ran = await runRemovals(
            delete,
            read: read,
            plans: plans,
            choice: choice,
            undo: undo,
            retire: retire,
            on: engine
        )
        let done: GroupDeleteDone
        switch ran {
        case .failure(let refusal):
            done = GroupDeleteDone(outcome: .kept(refusal), keptBranch: keptBranch)
        case .success(let removed):
            // A copy's Delete leaves the workspace's record as it is.
            var record: WorkspaceGroup? = group
            if delete.copy == nil { record = await keepRecord(of: group, read: read, after: removed.ran, on: engine) }
            let removal = GroupRemoval(
                batch: removed.batch,
                parts: removed.ran.parts,
                folder: removed.ran.folder,
                group: record,
                projects: read.removals.map(\.projectRoot),
                keptFiles: read.keptFiles
            )
            done = GroupDeleteDone(outcome: .removed(removal), keptBranch: keptBranch)
        }
        tellEnd(
            of: request,
            group,
            done,
            delete: params?.id,
            mergedInto: mergedInto,
            folder: delete.folder,
            on: engine
        )
        return done
    }

    /// Runs the removals of a checked Delete of a workspace of several repositories, or of a subagent's copy of it.
    private func runRemovals(  // swiftlint:disable:this function_parameter_count
        _ delete: WorkspaceDeleter.GroupDelete,
        read: GroupRemovalRead,
        plans: [[RemovalStep]],
        choice: RemovalChoice,
        undo: Duration?,
        retire: @Sendable ([URL], UUID) async -> DeleteRefusal?,
        on engine: isolated some RemovalsEngine
    ) async -> Result<(ran: WorkspaceDeleter.GroupRan, batch: UUID), DeleteRefusal> {
        let deleter = engine.deleter
        guard let copy = delete.copy else {
            return await deleter.runGroup(delete, read: read, plans: plans, choice: choice, undo: undo, retire: retire)
        }
        return await deleter.runGroupCopy(
            delete,
            copy: copy,
            read: read,
            plans: plans,
            choice: choice,
            undo: undo,
            retire: retire
        )
    }

    /// Keeps the record of a workspace of several repositories whose folder stayed with the projects that did not go,
    /// as it is still the workspace, or forgets the one that went; clients read the records again.
    ///
    /// The record is read again: a project added while the Delete ran stays in it.
    ///
    /// - Parameters:
    ///   - group: The record the Delete read.
    ///   - read: What it read: a project it left out, unlisted, goes from the record.
    ///   - ran: What the removals did.
    ///   - engine: The engine whose workspaces these are.
    /// - Returns: The record kept, `nil` once forgotten.
    private func keepRecord(
        of group: WorkspaceGroup,
        read: GroupRemovalRead,
        after ran: WorkspaceDeleter.GroupRan,
        on engine: isolated some RemovalsEngine
    ) async -> WorkspaceGroup? {
        guard let fresh = await engine.groups.load().first(where: { $0.id == group.id }) else { return nil }
        var rest: WorkspaceGroup?
        if GroupRemoval(batch: UUID(), parts: ran.parts, folder: ran.folder, group: nil).folderStays {
            let rootKey = read.root.map { PathKey.normalized($0.projectRoot) }
            let stayed = Set(ran.kept.map { PathKey.normalized($0.project) } + (rootKey.map { [$0] } ?? []))
            // The projects the Delete took or left out, of those it knew: one added since is not among them.
            let gone = Set(group.members.map { PathKey.normalized($0.project) }).subtracting(stayed)
            var stays = fresh
            stays.members = stays.members.filter { !gone.contains(PathKey.normalized($0.project)) }
            if !stays.members.isEmpty { rest = stays }
        }
        let change = WorkspaceGroupsChange(put: rest.map { [$0] } ?? [], removed: rest == nil ? [group.id] : [])
        await engine.groups.apply(change)
        engine.publish(
            .changed(.workspaces, kind: WorkspaceGroupStore.changeKind, origin: nil),
            key: group.id.uuidString
        )
        return rest
    }

    /// Claims the removal of the workspace of several repositories at the folder whose normalized path is `folder`.
    ///
    /// - Returns: Why it may not go now, `nil` once claimed: a project an agent adds now would go with the folder and
    ///   leave its worktree registered in git.
    func claimGroupRemoval(of folder: String, on engine: isolated some RemovalsEngine) -> WorkspaceHold? {
        if engine.projectsBeingAdded.contains(where: { $0.hasPrefix(folder + "\n") }) { return .addingProject }
        return claimRemoval(of: folder) ? nil : .beingFinished
    }

    // MARK: - The end of the turn

    /// Checks the Delete an agent asked for of its own workspace of several repositories and keeps it for the end of
    /// the agent's turn.
    private func deferGroupDelete(
        _ request: GroupDeleteRequest,
        _ delete: WorkspaceDeleter.GroupDelete,
        on engine: isolated some RemovalsEngine
    ) async -> GroupDeleteDone {
        let choice = RemovalChoice(deleteBranch: request.told.branchChoice)
        let read: GroupRemovalRead
        switch await engine.deleter.groupRead(delete, agents: engine.deleteAgents()) {
        case .success(let found): read = found
        case .failure(let refusal): return GroupDeleteDone(outcome: .kept(refusal))
        }
        if let reason = await engine.deleter.groupAgentRefusal(read, of: delete.group, choice: choice) {
            return GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: reason)))
        }
        // Re-check after await: the agent may have gone meanwhile.
        guard engine.places.isPlaced(request.caller) else {
            return GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: "\(request.told.name)'s agent is gone.")))
        }
        deferGroupDelete(request, of: delete.group)
        let first = read.removals.first?.snapshot
        let keptBranch = first.flatMap { $0.effective(choice).deleteBranch == .keep ? $0.targetMember?.branch : nil }
        return GroupDeleteDone(outcome: .deferred, keptBranch: keptBranch)
    }

    /// Deletes the workspace of several repositories an agent left to the end of its turn, after the turn settled: the
    /// checks of the ask run again, and what changed since keeps it.
    func runDeferredGroupDelete(
        _ request: GroupDeleteRequest,
        asked: WorkspaceGroup,
        on engine: isolated some RemovalsEngine
    ) async {
        try? await Task.sleep(for: Self.turnSettle)
        guard let delete = await groupDelete(of: request, on: engine) else {
            let gone = GroupDeleteDone(outcome: .kept(DeleteRefusal(reason: Self.groupGone(request))))
            return tellEnd(of: request, asked, gone, delete: nil, on: engine)
        }
        let group = delete.group
        let name = request.told.name
        let folder = PathKey.normalized(group.folder)
        let keep = { (refusal: DeleteRefusal) in
            self.tellEnd(of: request, group, GroupDeleteDone(outcome: .kept(refusal)), delete: nil, on: engine)
        }
        // Re-check after the wait: a dialog may be open about it now.
        if let open = dialog(at: folder) { return keep(DeleteRefusal(.openDialog(open), of: name)) }
        if let hold = claimGroupRemoval(of: folder, on: engine) { return keep(DeleteRefusal(hold, of: name)) }
        defer { releaseRemoval(of: folder) }
        let choice = RemovalChoice(deleteBranch: request.told.branchChoice)
        let read: GroupRemovalRead
        switch await engine.deleter.groupRead(delete, agents: engine.deleteAgents()) {
        case .success(let found): read = found
        case .failure(let refusal): return keep(refusal)
        }
        // The agent's turn is over: it counts like any other agent there, should it work again.
        if !engine.busyStatuses(in: Self.folders(of: group), besides: nil).isEmpty {
            return keep(DeleteRefusal(.agentWorking, of: name))
        }
        if let reason = await engine.deleter.groupAgentRefusal(read, of: group, choice: choice) {
            return keep(DeleteRefusal(reason: reason))
        }
        _ = await runGroupDelete(
            delete,
            request: request,
            read: read,
            choice: choice,
            params: nil,
            origin: nil,
            byAgent: true,
            on: engine
        )
    }

    // MARK: - Parts

    /// The Delete of the workspace `request` names with its record as the engine keeps it; `nil` once it is gone.
    func groupDelete(of request: GroupDeleteRequest, on engine: isolated some RemovalsEngine) async
        -> WorkspaceDeleter.GroupDelete?
    {
        guard let group = await engine.groups.load().first(where: { $0.id == request.group }) else { return nil }
        var layouts: [String: WorktreeLayout] = [:]
        for member in group.members {
            if let layout = await engine.lists.layout(of: member.project) {
                layouts[PathKey.normalized(member.project)] = layout
            }
        }
        var delete = WorkspaceDeleter.GroupDelete(group: group, told: request.told, layouts: layouts)
        if let folder = request.copy {
            var known = layouts
            for member in request.told.members {
                if let layout = member.layout { known[PathKey.normalized(member.project)] = layout }
            }
            do {
                delete.copy = try await engine.deleter.groupCopy(at: folder, of: group, layouts: known)
            } catch {
                // Git's error is the read's refusal: no copy is read.
                var unread = WorkspaceDeleter.GroupDelete.Copy(folder: folder, members: [], madeFrom: [:])
                unread.failure = ErrorText.of(error)
                delete.copy = unread
            }
        }
        return delete
    }

    /// The normalized paths of the folder of `group` and its projects' worktrees.
    static func folders(of group: WorkspaceGroup) -> Set<String> {
        Set(([group.folder] + group.members.map(\.worktree)).map(PathKey.normalized))
    }

    /// Why a Delete of a workspace of several repositories whose record is gone does not run.
    static func groupGone(_ request: GroupDeleteRequest) -> String {
        "\(request.told.name) is gone."
    }

    /// Tells the clients how the Delete of the workspace of several repositories `group` ended.
    func tellEnd(
        of request: GroupDeleteRequest,
        _ group: WorkspaceGroup,
        _ done: GroupDeleteDone,
        delete: UUID?,
        mergedInto: MergeTarget? = nil,
        folder: URL? = nil,
        on engine: isolated some RemovalsEngine
    ) {
        let folder = folder ?? group.folder
        let outcome: DeleteEnded.Outcome
        var removal: GroupRemoval?
        var folders: [URL] = []
        switch done.outcome {
        case .removed(let removed):
            removal = removed
            let combined = removed.combined
            outcome = .removed(result: combined, batch: removed.batch)
            folders = combined.folders + [folder]
        case .kept(let refusal):
            outcome = .kept(refusal)
        case .deferred:
            return
        }
        let ended = DeleteEnded(
            project: group.root,
            workspace: folder,
            name: request.told.name,
            caller: request.caller,
            folders: folders,
            outcome: outcome,
            delete: delete,
            group: removal,
            mergedInto: mergedInto
        )
        engine.noteInBacklog(ended)
        publish(DeleteNews.ended(ended), about: folder, on: engine)
    }
}
