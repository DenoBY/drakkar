import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an engine's own Deletes run on in place of its parts, `nil` for its own: a test's spies over the same disk, so
/// a Delete the engine runs removes, purges and stops processes as the test's other removals do.
package struct DeleteParts: Sendable {
    /// Runs the lapse it is given once the wait it is given passed.
    package typealias Wait = @Sendable (Duration, @escaping @Sendable () -> Void) -> Void

    /// Removes the workspaces and purges the trash in place of the engine's maker.
    package var remover: (any WorkspaceRemover)?
    /// Tells what keeps the worktrees busy in place of the machine's processes.
    package var occupancy: (any WorktreeOccupancy)?
    /// Finds and stops what agents left running in place of the machine's processes.
    package var leftBehind: (any LeftBehindProcesses)?
    /// Times the wait for the clients to retire the tabs of a Delete's folders (``HostEngine/retireWait``) in place of
    /// the clock; a test lapses the wait itself, so a window slow to answer under load is still waited for.
    package var afterRetireWait: Wait

    package init(
        remover: (any WorkspaceRemover)? = nil,
        occupancy: (any WorktreeOccupancy)? = nil,
        leftBehind: (any LeftBehindProcesses)? = nil,
        afterRetireWait: Wait? = nil
    ) {
        self.remover = remover
        self.occupancy = occupancy
        self.leftBehind = leftBehind
        self.afterRetireWait = afterRetireWait ?? Self.sleep
    }

    /// Lapses each wait once it passed by the clock.
    private static let sleep: Wait = { wait, lapse in
        Task {
            try? await Task.sleep(for: wait)
            lapse()
        }
    }
}

/// How long a Delete waits for the clients to retire the tabs of its folders, and what times that wait.
struct RetireWait: Sendable {
    let duration: Duration
    let after: DeleteParts.Wait

    /// Starts the wait; `lapse` runs once it passed.
    func start(_ lapse: @escaping @Sendable () -> Void) {
        after(duration, lapse)
    }
}

/// What the engine keeps of the Deletes its agents defer to the end of their turns.
struct EngineDeletes {
    /// The Delete each agent deferred, by its pane.
    var deferred: [String: DeferredDelete] = [:]
    /// The Delete of a workspace of several repositories each agent deferred, by its pane, with the workspace's record
    /// at the ask.
    var deferredGroups: [String: (request: GroupDeleteRequest, group: WorkspaceGroup)] = [:]
    /// The workspaces each client's Review dialogs are open about, by its connection: normalized path to dialog name.
    var dialogs: [String: [String: String]] = [:]
    /// The asks before a Delete's folders go that wait for the clients' answers, by their id.
    var asks: [UUID: RetireAsk] = [:]
    /// The normalized paths of the workspaces a Delete runs for now: a second one of the same folders is refused.
    var removing: Set<String> = []

    /// An ask before a Delete's folders go (``DeleteRetiring``).
    struct RetireAsk {
        /// The clients whose answer it waits for.
        var waiting: Set<String>
        /// Why a client keeps the workspace, once one said so.
        var kept: DeleteRefusal?
        var answered: CheckedContinuation<DeleteRefusal?, Never>
    }
}

// An agent that deletes its own workspace (`delete_workspace`) leaves it to go once its turn is over: deleting it now
// would end the call. The engine checks the Delete at the ask, keeps it and follows the agent's turn with the window's
// own step (``DeferredDeleteStep``); once the turn is over it checks everything again and runs it. A client with tabs
// there retires them first, or keeps the workspace for what only it knows; a server with no client runs it alone.
extension HostEngine {
    /// How long a Delete waits after the turn's end before it runs: a Stop that does not end the turn, as a blocking
    /// Stop hook or a queued prompt, is followed by work within this long.
    static let turnSettle = Duration.seconds(1)
    /// How long a Delete waits for the clients to retire the tabs of its folders before they go anyway: renaming a
    /// folder works with live processes in it.
    package static let retireWait = Duration.seconds(10)

    /// Checks the Delete an agent asked for of its own workspace and keeps it for the end of the agent's turn.
    func delete(_ request: WorkspaceDeleteRequest) async -> DeleteAnswer {
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        guard places.workspace(of: request.caller).map({ PathKey.normalized(URL(filePath: $0.folder)) }) == key else {
            return .refused(DeleteRefusal(reason: "Only the agent of \(request.told.name) defers its Delete here."))
        }
        if let open = dialog(at: key) {
            return .refused(DeleteRefusal(.openDialog(open), of: name))
        }
        let busy = busyStatuses(in: [key], besides: request.caller)
        if !busy.isEmpty { return .refused(DeleteRefusal(.busy(busy), of: name)) }
        switch await deleter.check(request, agents: deleteAgents) {
        case .success(let checked):
            // Re-check after await: the agent may have asked again or gone meanwhile.
            guard places.isPlaced(request.caller) else {
                return .refused(DeleteRefusal(reason: "\(request.told.name)'s agent is gone."))
            }
            deletes.deferredGroups[request.caller] = nil
            deletes.deferred[request.caller] = checked.deferred
            return .deferred(keptBranch: checked.keptBranch)
        case .failure(let refusal):
            return .refused(refusal)
        }
    }

    /// Deletes a workspace now, as an agent asks for one other than its own, or as the user confirmed it in a client's
    /// Delete dialog (``WorkspaceDeleteParams/confirmed``, ``deleteConfirmed(_:_:origin:)``).
    ///
    /// An agent's goes by the checks of a Delete an agent asks for, then the removal; the client that asked retires its
    /// tabs as its own Delete's (``DeleteRetiring/delete``). Once it ran, every client is told how it ended
    /// (``DeleteEnded/delete``).
    ///
    /// - Parameters:
    ///   - params: The Delete.
    ///   - origin: The client that asked.
    /// - Returns: What the removal did, or why the workspace stays.
    func deleteNow(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone {
        if let confirmed = params.confirmed { return await deleteConfirmed(params, confirmed, origin: origin) }
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        let refused = { (refusal: DeleteRefusal) in DeleteDone(outcome: .kept(refusal)) }
        // Deleting its own folder now would end the call: that Delete waits for the end of its turn.
        if let own = places.workspace(of: request.caller).map({ PathKey.normalized(URL(filePath: $0.folder)) }),
            PathKey.isWithin(own, key)
        {
            return refused(DeleteRefusal(.askersOwn, of: name))
        }
        if let open = dialog(at: key) { return refused(DeleteRefusal(.openDialog(open), of: name)) }
        let busy = busyStatuses(in: [key], besides: request.caller)
        if !busy.isEmpty { return refused(DeleteRefusal(.busy(busy), of: name)) }
        guard claimRemoval(of: key) else { return refused(DeleteRefusal(.beingFinished, of: name)) }
        defer { deletes.removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let done = await deleter.deleteNow(request, agents: deleteAgents, undo: undo) { folders, batch in
            if let kept = await self.askToRetire(request, folders: folders, batch: batch, delete: params.id) {
                return kept
            }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            return await self.dialog(at: key).map { DeleteRefusal(.openDialog($0), of: name) }
        }
        // The other clients learn of it too, and the one that asked once its answer is lost with its connection.
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id)
        return done
    }

    /// Reads what the user's Delete dialog of a workspace shows (``WorkspaceDeleter/dialogFacts(_:agents:)``).
    func deleteFacts(_ request: WorkspaceDeleteRequest) async -> DeleteFactsAnswer {
        switch await deleter.dialogFacts(request, agents: deleteAgents) {
        case .success(let facts): .facts(facts)
        case .failure(let refusal): .refused(refusal)
        }
    }

    /// Deletes a workspace as the user confirmed it in the Delete dialog of the client `origin`: no agent at work
    /// there and none of that client's dialogs keep it, as the dialog showed them and the user went on; what got
    /// riskier since waits for the user (``DeleteDone/approval``).
    ///
    /// Once it ran, every client is told how it ended (``DeleteEnded/delete``).
    private func deleteConfirmed(
        _ params: WorkspaceDeleteParams,
        _ confirmed: DeleteConfirmation,
        origin: String
    ) async -> DeleteDone {
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        guard claimRemoval(of: key) else {
            return DeleteDone(outcome: .kept(DeleteRefusal(.beingFinished, of: name)))
        }
        defer { deletes.removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let agents = deleteAgents
        let done = await deleter.deleteConfirmed(request, confirmed, agents: agents, undo: undo) { folders, batch in
            if let kept = await self.askToRetire(request, folders: folders, batch: batch, delete: params.id) {
                return kept
            }
            // Re-check after await: another client's dialog may have opened about it while the clients answered; the
            // asking client's closes as its Delete starts.
            return await self.dialog(at: key, besides: origin).map { DeleteRefusal(.openDialog($0), of: name) }
        }
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id)
        return done
    }

    /// Deletes a workspace after the engine's merge the client `origin` asked for with Delete after it (``AfterMerge``):
    /// an agent's by the checks of a Delete after an agent's merge, the user's without the checks the Merge dialog
    /// showed.
    ///
    /// Once it ran, every client is told how it ended (``DeleteEnded/delete``).
    func deleteAfterMerge(_ params: WorkspaceDeleteParams, _ merged: AfterMerge, origin: String) async
        -> DeleteDone
    {
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        // Its end is told with its id, kept before it ran too: the client that asked forgets it then.
        let refused = { (refusal: DeleteRefusal) in
            let done = DeleteDone(outcome: .kept(refusal))
            self.tellEnd(of: request, done.outcome, carried: nil, target: nil, delete: params.id)
            return done
        }
        // Deleting its own folder now would end the call: that Delete waits for the end of its turn.
        if let own = places.workspace(of: request.caller).map({ PathKey.normalized(URL(filePath: $0.folder)) }),
            PathKey.isWithin(own, key)
        {
            return refused(DeleteRefusal(.askersOwn, of: name))
        }
        // The user's Merge dialog closes as its merge went in.
        let besides = merged.byUser ? origin : nil
        if let open = dialog(at: key, besides: besides) { return refused(DeleteRefusal(.openDialog(open), of: name)) }
        guard claimRemoval(of: key) else { return refused(DeleteRefusal(.beingFinished, of: name)) }
        defer { deletes.removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let done = await deleter.deleteAfterMerge(request, merged, agents: deleteAgents, undo: undo) { folders, batch in
            if let kept = await self.askToRetire(request, folders: folders, batch: batch, delete: params.id) {
                return kept
            }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            return await self.dialog(at: key, besides: besides).map { DeleteRefusal(.openDialog($0), of: name) }
        }
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id)
        return done
    }

    /// Runs the Delete the agent of `agentID` deferred when `step` says its turn is over, or drops it when the turn
    /// ended otherwise.
    func follow(_ step: DeferredDeleteStep, ofDeferredDeleteOf agentID: String) {
        guard deletes.deferred[agentID] != nil || deletes.deferredGroups[agentID] != nil else { return }
        switch step {
        case .waits: break
        case .runs: background.run { await self.runDeferredDelete(of: agentID) }
        case .drops: dropDeferredDelete(of: agentID, tells: true)
        }
    }

    /// Forgets the Delete the agent of `agentID` deferred: its turn ended otherwise, and a later end is another turn's.
    ///
    /// - Parameters:
    ///   - agentID: The agent's pane.
    ///   - tells: Tells the clients the workspace stays, with why; false when its pane closed.
    func dropDeferredDelete(of agentID: String, tells: Bool) {
        let agent = turns[agentID]?.kind ?? .defaultAgent
        let ended = DeleteRefusal(reason: RemovalSnapshot.turnEndedUnfinished(agent: agent))
        if let group = deletes.deferredGroups.removeValue(forKey: agentID), tells {
            tellEnd(of: group.request, group.group, GroupDeleteDone(outcome: .kept(ended)), delete: nil)
        }
        guard let deferred = deletes.deferred.removeValue(forKey: agentID), tells else { return }
        tellEnd(of: deferred, .kept(ended))
    }

    /// Deletes the workspace the agent of `agentID` deferred to the end of its turn, after the turn settled.
    private func runDeferredDelete(of agentID: String) async {
        if let group = deletes.deferredGroups.removeValue(forKey: agentID) {
            return await runDeferredGroupDelete(group.request, asked: group.group)
        }
        guard let deferred = deletes.deferred.removeValue(forKey: agentID) else { return }
        try? await Task.sleep(for: Self.turnSettle)
        let request = deferred.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        // Re-check after the wait: a dialog may be open about it now, the agent may work again.
        if let open = dialog(at: key) {
            tellEnd(of: deferred, .kept(DeleteRefusal(.openDialog(open), of: name)))
            return
        }
        guard claimRemoval(of: key) else {
            tellEnd(of: deferred, .kept(DeleteRefusal(.beingFinished, of: name)))
            return
        }
        defer { deletes.removing.remove(key) }
        let ran = await deleter.run(deferred, agents: deleteAgents) { folders, batch in
            if let kept = await self.askToRetire(request, folders: folders, batch: batch) { return kept }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            return await self.dialog(at: key).map { DeleteRefusal(.openDialog($0), of: name) }
        }
        tellEnd(of: deferred, ran.outcome, carried: ran.carried, target: ran.target)
    }

    /// Asks the clients that follow the topic `workspaces` to retire the tabs of `folders` before they go, and waits
    /// for each answer up to ``retireWait``.
    ///
    /// - Returns: Why a client keeps the workspace, one that did not answer in time too (its tabs may stay open there);
    ///   `nil` once they retired the tabs, or when no client follows.
    private func askToRetire(_ request: WorkspaceDeleteRequest, folders: [URL], batch: UUID, delete: UUID? = nil)
        async -> DeleteRefusal?
    {
        let retiring = DeleteRetiring(
            id: UUID(),
            project: request.project,
            workspace: request.workspace,
            name: request.told.name,
            caller: request.caller,
            folders: folders,
            batch: batch,
            delete: delete
        )
        return await askToRetire(retiring)
    }

    /// Asks the clients that follow the topic `workspaces` to retire the tabs of the folders `retiring` names before
    /// they go, and waits for each answer up to ``retireWait``.
    ///
    /// - Returns: Why a client keeps the workspace, one that did not answer in time too; `nil` once they retired the
    ///   tabs, or when no client follows.
    func askToRetire(_ retiring: DeleteRetiring) async -> DeleteRefusal? {
        let waiting = subscribers(of: .workspaces)
        guard !waiting.isEmpty else { return nil }
        let id = retiring.id
        return await withCheckedContinuation { answered in
            deletes.asks[id] = EngineDeletes.RetireAsk(waiting: waiting, answered: answered)
            publish(DeleteNews.retiring(retiring), about: retiring.workspace)
            retireWait.start { [weak self] in
                Task { await self?.endAsk(id, unanswered: HostEngine.unanswered) }
            }
        }
    }

    /// Takes a client's answer to the ask `params` names.
    func retired(_ params: DeleteRetiredParams, by origin: String) {
        guard var ask = deletes.asks[params.id] else { return }
        ask.waiting.remove(origin)
        ask.kept = ask.kept ?? params.refusal
        deletes.asks[params.id] = ask
        if ask.waiting.isEmpty || ask.kept != nil { endAsk(params.id) }
    }

    /// Takes the workspaces a client's Review dialogs are open about and what its window runs in them, in place of
    /// those it told before.
    func tell(_ params: WorkspaceDialogsParams, by origin: String) {
        deletes.dialogs[origin] = params.dialogs.isEmpty ? nil : params.dialogs
        settingsRuns.toldRunning[origin] = params.running
    }

    /// Answers what a client tells of its Deletes — its answer to an ask, the dialogs it has open — on the engine as the
    /// frame comes, before the end of its connection is taken: an answer sent before the client left counts.
    ///
    /// - Returns: False for another call.
    func answersDeleteWord(
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        of origin: String,
        on connection: FrameConnection
    ) -> Bool {
        guard Self.deleteWords.contains(method) else { return false }
        do throws(RPCErrorObject) {
            switch try RPCCoding.decode(RPCRequest<WorkspaceCall>.self, from: message).params {
            case .deleteRetired(let params): retired(params, by: origin)
            case .dialogs(let params): tell(params, by: origin)
            default: throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
            }
            reply(id, Empty(), on: connection)
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
        }
        return true
    }

    /// The methods ``answersDeleteWord(_:_:_:of:on:)`` answers.
    private static let deleteWords: Set<String> = [
        WorkspaceCall.deleteRetired(params: DeleteRetiredParams(id: UUID(), kept: nil)).method,
        WorkspaceCall.dialogs(params: WorkspaceDialogsParams(dialogs: [:])).method,
    ]

    /// Forgets what a client that left told; an ask it had not answered keeps the workspace, as its tabs may be open
    /// there still.
    func deleteClientGone(_ origin: String) {
        deletes.dialogs[origin] = nil
        for (id, ask) in deletes.asks where ask.waiting.contains(origin) {
            endAsk(id, unanswered: Self.unanswered)
        }
    }

    /// Sweeps the trash of the project laid out, the first time this run lays it out and then now and then
    /// (``EngineTrash/sweepOnLayout(root:project:now:)``): a server has no window that asks.
    nonisolated func sweepTrash(of project: URL, layout: WorktreeLayout) {
        let trash = deleter.trash
        background.run { await trash.sweepOnLayout(root: layout.root, project: project) }
    }

    /// Takes what a purge of the engine's trash did: the last teardown of each project, and the clients are told.
    func trashPurged(_ purge: TrashPurge) async {
        for done in purge.result.teardowns {
            let project = URL(filePath: done.record.projectRoot, directoryHint: .isDirectory)
            let run = RemovedWorkspaceRun(workspace: done.record.teardown?.workspace ?? done.record.name, run: done.run)
            await runLog.change(.recordRemoved(run, project: PathKey.normalized(project)))
        }
        publish(.trashPurged(purge), key: purge.batches.map(\.uuidString).joined(separator: ","))
    }

    /// Why a Delete keeps the workspace when a client that follows the workspaces did not answer before its folders
    /// go: an answer that did not come is no agreement to close its tabs.
    static let unanswered = "Drakkar did not answer whether its tabs there may close. Delete it from Review."

    /// Ends the ask `id`; `unanswered` is the reason it keeps the workspace when a client has not answered yet.
    private func endAsk(_ id: UUID, unanswered: String? = nil) {
        guard let ask = deletes.asks.removeValue(forKey: id) else { return }
        let silent = ask.waiting.isEmpty ? nil : unanswered.map { DeleteRefusal(reason: $0) }
        ask.answered.resume(returning: ask.kept ?? silent)
    }

    /// Tells the clients how a deferred Delete ended, and what it carried of the workspace's agent files.
    private func tellEnd(
        of deferred: DeferredDelete,
        _ outcome: DeleteEnded.Outcome,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil
    ) {
        tellEnd(of: deferred.request, outcome, carried: carried, target: target, delete: nil)
    }

    /// Tells the clients how the Delete `request` asked for ended, and what it carried of the workspace's agent files.
    ///
    /// - Parameters:
    ///   - request: The Delete.
    ///   - outcome: What the removal did, or why the workspace stays.
    ///   - carried: What it carried of the workspace's agent files.
    ///   - target: The branch the work was measured against.
    ///   - delete: The id a client gave the Delete it asked to run now; `nil` for one at the end of a turn.
    private func tellEnd(
        of request: WorkspaceDeleteRequest,
        _ outcome: DeleteEnded.Outcome,
        carried: CarriedAgentFiles?,
        target: String?,
        delete: UUID?
    ) {
        var folders: [URL] = []
        if case .removed(let result, _) = outcome {
            folders = result.folders
        }
        let ended = DeleteEnded(
            project: request.project,
            workspace: request.workspace,
            name: request.told.name,
            caller: request.caller,
            folders: folders,
            outcome: outcome,
            carried: carried,
            target: target,
            delete: delete
        )
        noteInBacklog(ended)
        publish(DeleteNews.ended(ended), about: request.workspace)
    }

    func publish(_ news: DeleteNews, about workspace: URL) {
        publish(.delete(news), key: workspace.path(percentEncoded: false))
    }

    /// Claims the workspace at the normalized path `key` for a Delete; false while one runs for it, a folder inside it
    /// or the folder it is in: their folders overlap.
    func claimRemoval(of key: String) -> Bool {
        let overlaps = deletes.removing.contains { PathKey.isWithin($0, key) || PathKey.isWithin(key, $0) }
        guard !overlaps else { return false }
        deletes.removing.insert(key)
        return true
    }

    /// The dialog a client other than `besides` has open about the workspace at the normalized path `key`, `nil` when
    /// none has.
    func dialog(at key: String, besides: String? = nil) -> String? {
        deletes.dialogs.lazy.filter { $0.key != besides }.compactMap { $0.value[key] }.first
    }

    /// The statuses of the agents placed in the folders at the normalized paths `folders` that work or wait, the pane
    /// `besides` left out.
    func busyStatuses(in folders: Set<String>, besides: String?) -> [AgentStatus] {
        places.all().compactMap { agentID, workspace -> AgentStatus? in
            guard agentID != besides, folders.contains(PathKey.normalized(URL(filePath: workspace.folder))),
                let entry = turns[agentID], entry.isAgentPane, entry.turn.displayStatus.isBusy
            else { return nil }
            return entry.turn.displayStatus
        }
    }

    /// The normalized paths of the folders panes are placed in.
    private func placedFolders() -> Set<String> {
        Set(places.all().values.map { PathKey.normalized(URL(filePath: $0.folder)) })
    }

    /// What the engine's Delete reads of the agents.
    var deleteAgents: WorkspaceDeleter.Agents {
        WorkspaceDeleter.Agents(
            busy: { [weak self] folders, besides in await self?.busyStatuses(in: folders, besides: besides) ?? [] },
            tabFolders: { [weak self] in await self?.placedFolders() ?? [] }
        )
    }
}
