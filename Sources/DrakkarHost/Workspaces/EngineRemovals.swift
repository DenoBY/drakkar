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
        // swiftlint:disable:next unowned_task - a wait's own timer, whose lapse hops into the actor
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

/// The Deletes and Merges of a machine's workspaces the engine runs.
///
/// It keeps the Deletes its agents defer to the end of their turns, what the clients told of them, and its checks of
/// the agents' merged children.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EngineRemovals {
    /// The Delete each agent deferred, by its pane.
    private(set) var deferred: [String: DeferredDelete] = [:]
    /// The Delete of a workspace of several repositories each agent deferred, by its pane, with the workspace's record
    /// at the ask.
    private(set) var deferredGroups: [String: (request: GroupDeleteRequest, group: WorkspaceGroup)] = [:]
    /// The workspaces each client's Review dialogs are open about, by its connection: normalized path to dialog name.
    private(set) var dialogs: [String: [String: String]] = [:]
    /// The asks before a Delete's folders go that wait for the clients' answers, by their id.
    private(set) var asks: [UUID: RetireAsk] = [:]
    /// The normalized paths of the workspaces a Delete runs for now: a second one of the same folders is refused.
    private(set) var removing: Set<String> = []
    /// The checks of the agents' merged children (``mergedChildren(_:on:)``).
    var mergeChecks = MergedChildChecks()
    /// The wait of a Delete for the clients to retire the tabs of its folders, by default ``HostEngine/retireWait``.
    let retireWait: RetireWait
    /// The merges whose askers no longer wait for them.
    let mergeStops: MergeStops

    /// An ask before a Delete's folders go (``DeleteRetiring``).
    struct RetireAsk {
        /// The clients whose answer it waits for.
        var waiting: Set<String>
        /// Why a client keeps the workspace, once one said so.
        var kept: DeleteRefusal?
        var answered: CheckedContinuation<DeleteRefusal?, Never>
    }

    init(retireWait: RetireWait, mergeStops: MergeStops) {
        self.retireWait = retireWait
        self.mergeStops = mergeStops
    }
}

// An agent that deletes its own workspace (`delete_workspace`) leaves it to go once its turn is over: deleting it now
// would end the call. The engine checks the Delete at the ask, keeps it and follows the agent's turn with the window's
// own step (``DeferredDeleteStep``); once the turn is over it checks everything again and runs it. A client with tabs
// there retires them first, or keeps the workspace for what only it knows; a server with no client runs it alone.
extension EngineRemovals {
    /// How long a Delete waits after the turn's end before it runs: a Stop that does not end the turn, as a blocking
    /// Stop hook or a queued prompt, is followed by work within this long.
    static let turnSettle = Duration.seconds(1)

    /// Checks the Delete an agent asked for of its own workspace and keeps it for the end of the agent's turn.
    func delete(_ request: WorkspaceDeleteRequest, on engine: isolated some RemovalsEngine) async -> DeleteAnswer {
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        guard engine.places.workspace(of: request.caller).map({ PathKey.normalized($0.folder) }) == key else {
            return .refused(DeleteRefusal(reason: "Only the agent of \(request.told.name) defers its Delete here."))
        }
        if let open = dialog(at: key) {
            return .refused(DeleteRefusal(.openDialog(open), of: name))
        }
        let busy = engine.busyStatuses(in: [key], besides: request.caller)
        if !busy.isEmpty { return .refused(DeleteRefusal(.busy(busy), of: name)) }
        switch await engine.deleter.check(request, agents: engine.deleteAgents()) {
        case .success(let checked):
            // Re-check after await: the agent may have asked again or gone meanwhile.
            guard engine.places.isPlaced(request.caller) else {
                return .refused(DeleteRefusal(reason: "\(request.told.name)'s agent is gone."))
            }
            deferredGroups[request.caller] = nil
            deferred[request.caller] = checked.deferred
            return .deferred(keptBranch: checked.keptBranch)
        case .failure(let refusal):
            return .refused(refusal)
        }
    }

    /// Deletes a workspace now, as an agent asks for one other than its own, or as the user confirmed it in a client's
    /// Delete dialog (``WorkspaceDeleteParams/confirmed``, ``deleteConfirmed(_:_:origin:on:)``).
    ///
    /// An agent's goes by the checks of a Delete an agent asks for, then the removal; the client that asked retires its
    /// tabs as its own Delete's (``DeleteRetiring/delete``). Once it ran, every client is told how it ended
    /// (``DeleteEnded/delete``).
    ///
    /// - Parameters:
    ///   - params: The Delete.
    ///   - origin: The client that asked.
    ///   - isAgreedOnDevice: The user confirmed it on a device, which closes no tabs itself.
    ///   - engine: The engine whose workspaces these are.
    /// - Returns: What the removal did, or why the workspace stays.
    func deleteNow(
        _ params: WorkspaceDeleteParams,
        origin: String,
        isAgreedOnDevice: Bool = false,
        on engine: isolated some RemovalsEngine
    ) async -> DeleteDone {
        if let confirmed = params.confirmed {
            return await deleteConfirmed(
                params,
                confirmed,
                origin: origin,
                isAgreedOnDevice: isAgreedOnDevice,
                on: engine
            )
        }
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        let refused = { (refusal: DeleteRefusal) in DeleteDone(outcome: .kept(refusal)) }
        // Deleting its own folder now would end the call: that Delete waits for the end of its turn.
        if let own = engine.places.workspace(of: request.caller).map({ PathKey.normalized($0.folder) }),
            PathKey.isWithin(own, key)
        {
            return refused(DeleteRefusal(.askersOwn, of: name))
        }
        if let open = dialog(at: key) { return refused(DeleteRefusal(.openDialog(open), of: name)) }
        let busy = engine.busyStatuses(in: [key], besides: request.caller)
        if !busy.isEmpty { return refused(DeleteRefusal(.busy(busy), of: name)) }
        guard claimRemoval(of: key) else { return refused(DeleteRefusal(.beingFinished, of: name)) }
        defer { removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let agents = engine.deleteAgents()
        let done = await engine.deleter.deleteNow(request, agents: agents, undo: undo) { folders, batch in
            let kept = await engine.isolated {
                await $0.removals.askToRetire(request, folders: folders, batch: batch, delete: params.id, on: $0)
            }
            if let kept { return kept }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            let open = await engine.isolated { $0.removals.dialog(at: key) }
            return open.map { DeleteRefusal(.openDialog($0), of: name) }
        }
        // The other clients learn of it too, and the one that asked once its answer is lost with its connection.
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id, on: engine)
        return done
    }

    /// Reads what the user's Delete dialog of a workspace shows (``WorkspaceDeleter/dialogFacts(_:agents:)``).
    func deleteFacts(_ request: WorkspaceDeleteRequest, on engine: isolated some RemovalsEngine) async
        -> DeleteFactsAnswer
    {
        switch await engine.deleter.dialogFacts(request, agents: engine.deleteAgents()) {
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
        origin: String,
        isAgreedOnDevice: Bool,
        on engine: isolated some RemovalsEngine
    ) async -> DeleteDone {
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        guard claimRemoval(of: key) else {
            return DeleteDone(outcome: .kept(DeleteRefusal(.beingFinished, of: name)))
        }
        defer { removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let agents = engine.deleteAgents()
        let deleter = engine.deleter
        let done = await deleter.deleteConfirmed(request, confirmed, agents: agents, undo: undo) { folders, batch in
            let kept = await engine.isolated {
                await $0.removals.askToRetire(
                    request,
                    folders: folders,
                    batch: batch,
                    delete: params.id,
                    isAgreedOnDevice: isAgreedOnDevice,
                    on: $0
                )
            }
            if let kept { return kept }
            // Re-check after await: another client's dialog may have opened about it while the clients answered; the
            // asking client's closes as its Delete starts.
            return await engine.isolated {
                await $0.removals.lastHold(
                    of: (name, key),
                    besides: origin,
                    stoppingWorkIn: isAgreedOnDevice ? folders : [],
                    on: $0
                )
            }
        }
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id, on: engine)
        return done
    }

    /// Deletes a workspace after the engine's merge the client `origin` asked for with Delete after it (``AfterMerge``):
    /// an agent's by the checks of a Delete after an agent's merge, the user's without the checks the Merge dialog
    /// showed.
    ///
    /// Once it ran, every client is told how it ended (``DeleteEnded/delete``).
    func deleteAfterMerge(
        _ params: WorkspaceDeleteParams,
        _ merged: AfterMerge,
        origin: String,
        on engine: isolated some RemovalsEngine
    ) async -> DeleteDone {
        let request = params.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        // Its end is told with its id, kept before it ran too: the client that asked forgets it then.
        let refused = { (refusal: DeleteRefusal) in
            let done = DeleteDone(outcome: .kept(refusal))
            self.tellEnd(of: request, done.outcome, carried: nil, target: nil, delete: params.id, on: engine)
            return done
        }
        // Deleting its own folder now would end the call: that Delete waits for the end of its turn.
        if let own = engine.places.workspace(of: request.caller).map({ PathKey.normalized($0.folder) }),
            PathKey.isWithin(own, key)
        {
            return refused(DeleteRefusal(.askersOwn, of: name))
        }
        // The user's Merge dialog closes as its merge went in.
        let besides = merged.byUser ? origin : nil
        if let open = dialog(at: key, besides: besides) { return refused(DeleteRefusal(.openDialog(open), of: name)) }
        guard claimRemoval(of: key) else { return refused(DeleteRefusal(.beingFinished, of: name)) }
        defer { removing.remove(key) }
        let undo = params.undoSeconds.map(EngineTrash.clientUndo(seconds:))
        let agents = engine.deleteAgents()
        let deleter = engine.deleter
        let done = await deleter.deleteAfterMerge(request, merged, agents: agents, undo: undo) { folders, batch in
            let kept = await engine.isolated {
                await $0.removals.askToRetire(request, folders: folders, batch: batch, delete: params.id, on: $0)
            }
            if let kept { return kept }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            let open = await engine.isolated { $0.removals.dialog(at: key, besides: besides) }
            return open.map { DeleteRefusal(.openDialog($0), of: name) }
        }
        tellEnd(of: request, done.outcome, carried: done.carried, target: done.target, delete: params.id, on: engine)
        return done
    }

    /// Runs the Delete the agent of `agentID` deferred when `step` says its turn is over, or drops it when the turn
    /// ended otherwise.
    func follow(_ step: DeferredDeleteStep, ofDeferredDeleteOf agentID: String, on engine: isolated some RemovalsEngine)
    {
        guard deferred[agentID] != nil || deferredGroups[agentID] != nil else { return }
        switch step {
        case .waits: break
        case .runs:
            engine.background.run {
                await engine.isolated { await $0.removals.runDeferredDelete(of: agentID, on: $0) }
            }
        case .drops: dropDeferredDelete(of: agentID, tells: true, on: engine)
        }
    }

    /// Forgets the Delete the agent of `agentID` deferred: its turn ended otherwise, and a later end is another turn's.
    ///
    /// - Parameters:
    ///   - agentID: The agent's pane.
    ///   - tells: Tells the clients the workspace stays, with why; false when its pane closed.
    ///   - engine: The engine whose workspaces these are.
    func dropDeferredDelete(of agentID: String, tells: Bool, on engine: isolated some RemovalsEngine) {
        let agent = engine.followedAgent(of: agentID)
        let ended = DeleteRefusal(reason: RemovalSnapshot.turnEndedUnfinished(agent: agent))
        if let group = deferredGroups.removeValue(forKey: agentID), tells {
            tellEnd(of: group.request, group.group, GroupDeleteDone(outcome: .kept(ended)), delete: nil, on: engine)
        }
        guard let deferred = self.deferred.removeValue(forKey: agentID), tells else { return }
        tellEnd(of: deferred, .kept(ended), on: engine)
    }

    /// Deletes the workspace the agent of `agentID` deferred to the end of its turn, after the turn settled.
    private func runDeferredDelete(of agentID: String, on engine: isolated some RemovalsEngine) async {
        if let group = deferredGroups.removeValue(forKey: agentID) {
            return await runDeferredGroupDelete(group.request, asked: group.group, on: engine)
        }
        guard let deferred = self.deferred.removeValue(forKey: agentID) else { return }
        try? await Task.sleep(for: Self.turnSettle)
        let request = deferred.request
        let name = request.told.name
        let key = PathKey.normalized(request.workspace)
        // Re-check after the wait: a dialog may be open about it now, the agent may work again.
        if let open = dialog(at: key) {
            tellEnd(of: deferred, .kept(DeleteRefusal(.openDialog(open), of: name)), on: engine)
            return
        }
        guard claimRemoval(of: key) else {
            tellEnd(of: deferred, .kept(DeleteRefusal(.beingFinished, of: name)), on: engine)
            return
        }
        defer { removing.remove(key) }
        let ran = await engine.deleter.run(deferred, agents: engine.deleteAgents()) { folders, batch in
            let kept = await engine.isolated {
                await $0.removals.askToRetire(request, folders: folders, batch: batch, on: $0)
            }
            if let kept { return kept }
            // Re-check after await: a dialog may have opened about it while the clients answered.
            let open = await engine.isolated { $0.removals.dialog(at: key) }
            return open.map { DeleteRefusal(.openDialog($0), of: name) }
        }
        tellEnd(of: deferred, ran.outcome, carried: ran.carried, target: ran.target, on: engine)
    }

    /// Why a dialog a client other than `besides` has open keeps the workspace right before its folders go; `nil` once
    /// what the machine itself runs in `folders` ended.
    func lastHold(
        of workspace: (name: String, key: String),
        besides: String?,
        stoppingWorkIn folders: [URL],
        on engine: isolated some RemovalsEngine
    ) async -> DeleteRefusal? {
        if let open = dialog(at: workspace.key, besides: besides) {
            return DeleteRefusal(.openDialog(open), of: workspace.name)
        }
        return await engine.stopWork(in: folders).map { DeleteRefusal($0, of: workspace.name) }
    }

    /// Asks the clients that follow the topic `workspaces` to retire the tabs of `folders` before they go, and waits
    /// for each answer up to ``retireWait``.
    ///
    /// - Returns: Why a client keeps the workspace, one that did not answer in time too (its tabs may stay open there);
    ///   `nil` once they retired the tabs, or when no client follows.
    private func askToRetire(
        _ request: WorkspaceDeleteRequest,
        folders: [URL],
        batch: UUID,
        delete: UUID? = nil,
        isAgreedOnDevice: Bool = false,
        on engine: isolated some RemovalsEngine
    ) async -> DeleteRefusal? {
        let retiring = DeleteRetiring(
            id: UUID(),
            project: request.project,
            workspace: request.workspace,
            name: request.told.name,
            caller: request.caller,
            folders: folders,
            batch: batch,
            delete: delete,
            isAgreedOnDevice: isAgreedOnDevice ? true : nil
        )
        return await askToRetire(retiring, on: engine)
    }

    /// Asks the clients that follow the topic `workspaces` to retire the tabs of the folders `retiring` names before
    /// they go, and waits for each answer up to ``retireWait``.
    ///
    /// - Returns: Why a client keeps the workspace, one that did not answer in time too; `nil` once they retired the
    ///   tabs, or when no client follows.
    func askToRetire(_ retiring: DeleteRetiring, on engine: isolated some RemovalsEngine) async -> DeleteRefusal? {
        let waiting = engine.subscribers(of: .workspaces)
        guard !waiting.isEmpty else { return nil }
        let id = retiring.id
        return await withCheckedContinuation { answered in
            asks[id] = RetireAsk(waiting: waiting, answered: answered)
            publish(DeleteNews.retiring(retiring), about: retiring.workspace, on: engine)
            retireWait.start { [weak engine] in
                // swiftlint:disable:next unowned_task - a hop into the actor
                Task { await engine?.isolated { $0.removals.endAsk(id, unanswered: EngineRemovals.unanswered) } }
            }
        }
    }

    /// Takes a client's answer to the ask `params` names.
    func retired(_ params: DeleteRetiredParams, by origin: String) {
        guard var ask = asks[params.id] else { return }
        ask.waiting.remove(origin)
        ask.kept = ask.kept ?? params.refusal
        asks[params.id] = ask
        if ask.waiting.isEmpty || ask.kept != nil { endAsk(params.id) }
    }

    /// Takes the workspaces a client's Review dialogs are open about and what its window runs in them, in place of
    /// those it told before.
    func tell(_ params: WorkspaceDialogsParams, by origin: String, on engine: isolated some RemovalsEngine) {
        dialogs[origin] = params.dialogs.isEmpty ? nil : params.dialogs
        engine.tellRunning(params.running, by: origin)
    }

    /// Answers what a client tells of its Deletes — its answer to an ask, the dialogs it has open — on the engine as the
    /// frame comes, before the end of its connection is taken: an answer sent before the client left counts.
    ///
    /// - Returns: False for another call.
    func answersDeleteWord(  // swiftlint:disable:this function_parameter_count
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        of origin: String,
        connection: FrameConnection,
        on engine: isolated some RemovalsEngine
    ) -> Bool {
        guard Self.deleteWords.contains(method) else { return false }
        do throws(RPCErrorObject) {
            switch try RPCCoding.decode(RPCRequest<WorkspaceCall>.self, from: message).params {
            case .deleteRetired(let params): retired(params, by: origin)
            case .dialogs(let params): tell(params, by: origin, on: engine)
            default: throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
            }
            engine.reply(id, Empty(), on: connection)
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
        return true
    }

    /// The methods ``answersDeleteWord(_:_:_:of:connection:on:)`` answers.
    private static let deleteWords: Set<String> = [
        WorkspaceCall.deleteRetired(params: DeleteRetiredParams(id: UUID(), kept: nil)).method,
        WorkspaceCall.dialogs(params: WorkspaceDialogsParams(dialogs: [:])).method,
    ]

    /// Forgets what a client that left told; an ask it had not answered keeps the workspace, as its tabs may be open
    /// there still.
    func deleteClientGone(_ origin: String) {
        dialogs[origin] = nil
        for (id, ask) in asks where ask.waiting.contains(origin) {
            endAsk(id, unanswered: Self.unanswered)
        }
    }

    /// Takes what a purge of the engine's trash did: the last teardown of each project, and the clients are told.
    func trashPurged(_ purge: TrashPurge, on engine: isolated some RemovalsEngine) async {
        for done in purge.result.teardowns {
            let project = URL(filePath: done.record.projectRoot, directoryHint: .isDirectory)
            let run = RemovedWorkspaceRun(workspace: done.record.teardown?.workspace ?? done.record.name, run: done.run)
            await engine.runLog.change(.recordRemoved(run, project: PathKey.normalized(project)))
        }
        engine.publish(.trashPurged(purge), key: purge.batches.map(\.uuidString).joined(separator: ","))
    }

    /// Why a Delete keeps the workspace when a client that follows the workspaces did not answer before its folders
    /// go: an answer that did not come is no agreement to close its tabs.
    static let unanswered = "Drakkar did not answer whether its tabs there may close. Delete it from Review."

    /// Ends the ask `id`; `unanswered` is the reason it keeps the workspace when a client has not answered yet.
    private func endAsk(_ id: UUID, unanswered: String? = nil) {
        guard let ask = asks.removeValue(forKey: id) else { return }
        let silent = ask.waiting.isEmpty ? nil : unanswered.map { DeleteRefusal(reason: $0) }
        ask.answered.resume(returning: ask.kept ?? silent)
    }

    /// Tells the clients how a deferred Delete ended, and what it carried of the workspace's agent files.
    private func tellEnd(
        of deferred: DeferredDelete,
        _ outcome: DeleteEnded.Outcome,
        carried: CarriedAgentFiles? = nil,
        target: String? = nil,
        on engine: isolated some RemovalsEngine
    ) {
        tellEnd(of: deferred.request, outcome, carried: carried, target: target, delete: nil, on: engine)
    }

    /// Tells the clients how the Delete `request` asked for ended, and what it carried of the workspace's agent files.
    ///
    /// - Parameters:
    ///   - request: The Delete.
    ///   - outcome: What the removal did, or why the workspace stays.
    ///   - carried: What it carried of the workspace's agent files.
    ///   - target: The branch the work was measured against.
    ///   - delete: The id a client gave the Delete it asked to run now; `nil` for one at the end of a turn.
    ///   - engine: The engine whose workspaces these are.
    private func tellEnd(  // swiftlint:disable:this function_parameter_count
        of request: WorkspaceDeleteRequest,
        _ outcome: DeleteEnded.Outcome,
        carried: CarriedAgentFiles?,
        target: String?,
        delete: UUID?,
        on engine: isolated some RemovalsEngine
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
        engine.noteInBacklog(ended)
        publish(DeleteNews.ended(ended), about: request.workspace, on: engine)
    }

    func publish(_ news: DeleteNews, about workspace: URL, on engine: isolated some RemovalsEngine) {
        engine.publish(.delete(news), key: workspace.path(percentEncoded: false))
    }

    /// Claims the workspace at the normalized path `key` for a Delete; false while one runs for it, a folder inside it
    /// or the folder it is in: their folders overlap.
    func claimRemoval(of key: String) -> Bool {
        let overlaps = removing.contains { PathKey.isWithin($0, key) || PathKey.isWithin(key, $0) }
        guard !overlaps else { return false }
        removing.insert(key)
        return true
    }

    func releaseRemoval(of key: String) {
        removing.remove(key)
    }

    func deferGroupDelete(_ request: GroupDeleteRequest, of group: WorkspaceGroup) {
        deferred[request.caller] = nil
        deferredGroups[request.caller] = (request, group)
    }

    /// The dialog a client other than `besides` has open about the workspace at the normalized path `key`, `nil` when
    /// none has.
    func dialog(at key: String, besides: String? = nil) -> String? {
        dialogs.lazy.filter { $0.key != besides }.compactMap { $0.value[key] }.first
    }
}
