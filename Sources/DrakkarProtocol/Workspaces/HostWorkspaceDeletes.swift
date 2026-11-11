import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Deletes a machine's host runs at the end of its agents' turns, as a client asks for them and follows them.
package struct HostWorkspaceDeletes: Sendable {
    private let client: HostClient

    /// What the host tells of its Deletes and its trash.
    package enum News: Sendable, Hashable {
        case delete(DeleteNews)
        case purged(TrashPurge)
    }

    package init(client: HostClient) {
        self.client = client
    }

    /// Asks the host to delete an agent's own workspace once the agent's turn is over.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func delete(_ request: WorkspaceDeleteRequest) async throws(HostError) -> DeleteAnswer {
        let call = WorkspaceCall.deleteAfterTurn(request: request)
        let method = RPCMethod<WorkspaceCall, DeleteAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host to delete a workspace now, as an agent asks for one other than its own, or as the user `confirmed`
    /// it in the Delete dialog; `id` names the Delete in the host's ask before the folders go, `undo` is how long this
    /// client offers Undo.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func deleteNow(
        _ request: WorkspaceDeleteRequest,
        id: UUID,
        undo: Duration,
        confirmed: DeleteConfirmation? = nil
    ) async throws(HostError) -> DeleteDone {
        let params = WorkspaceDeleteParams(
            request: request,
            id: id,
            undoSeconds: Self.seconds(of: undo),
            confirmed: confirmed
        )
        let call = WorkspaceCall.delete(params: params)
        let method = RPCMethod<WorkspaceCall, DeleteDone>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host what the user's Delete dialog of a workspace shows; the read carries the workspace's merged synced
    /// agent files to their base, as the removal would.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say what it read.
    package func facts(_ request: WorkspaceDeleteRequest) async throws(HostError) -> DeleteFactsAnswer {
        let call = WorkspaceCall.deleteFacts(request: request)
        let method = RPCMethod<WorkspaceCall, DeleteFactsAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host what the Delete dialog of a workspace of several repositories shows.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say what it read.
    package func groupFacts(_ request: GroupDeleteRequest) async throws(HostError) -> GroupDeleteFactsAnswer {
        let call = WorkspaceCall.groupDeleteFacts(request: request)
        let method = RPCMethod<WorkspaceCall, GroupDeleteFactsAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host to delete a workspace of several repositories, as the user `confirmed` it or, without, as an
    /// agent asks for it; `id` names the Delete in the host's ask before the folders go, `undo` is how long this
    /// client offers Undo.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func groupDelete(
        _ request: GroupDeleteRequest,
        id: UUID,
        undo: Duration,
        confirmed: GroupDeleteConfirmation? = nil
    ) async throws(HostError) -> GroupDeleteDone {
        let params = GroupDeleteParams(
            request: request,
            id: id,
            undoSeconds: Self.seconds(of: undo),
            confirmed: confirmed
        )
        let call = WorkspaceCall.groupDelete(params: params)
        let method = RPCMethod<WorkspaceCall, GroupDeleteDone>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host what the Merge dialog of a workspace of one repository shows.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say what it read.
    package func mergeFacts(_ request: MergeRequest) async throws(HostError) -> MergeFactsAnswer {
        let call = WorkspaceCall.mergeFacts(request: request)
        let method = RPCMethod<WorkspaceCall, MergeFactsAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host to merge a workspace of one repository, as the user confirmed it in the Merge dialog or as an
    /// agent asks for it, with the Delete after it when asked; `undo` is how long this client offers Undo for it.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func merge(_ params: MergeParams, undo: Duration) async throws(HostError) -> MergeDone {
        var params = params
        params.undoSeconds = Self.seconds(of: undo)
        let call = WorkspaceCall.merge(params: params)
        let method = RPCMethod<WorkspaceCall, MergeDone>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host what the Merge dialog of a workspace of several repositories shows.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say what it read.
    package func groupMergeFacts(_ request: GroupMergeRequest) async throws(HostError) -> GroupMergeFactsAnswer {
        let call = WorkspaceCall.groupMergeFacts(request: request)
        let method = RPCMethod<WorkspaceCall, GroupMergeFactsAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host to merge a workspace of several repositories, every project or none, as the user confirmed it in
    /// the Merge dialog or as an agent asks for it, with the Delete after it when asked; `undo` is how long this client
    /// offers Undo for it.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func groupMerge(_ params: GroupMergeParams, undo: Duration) async throws(HostError) -> GroupMergeDone {
        var params = params
        params.undoSeconds = Self.seconds(of: undo)
        let call = WorkspaceCall.groupMerge(params: params)
        let method = RPCMethod<WorkspaceCall, GroupMergeDone>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Asks the host to check whether the agents' child workspaces `request` names are merged, and to remove each that
    /// may go.
    ///
    /// - Throws: `HostError` when the host cannot be asked or did not say how it went.
    package func mergedChildren(_ request: MergedChildrenRequest) async throws(HostError) -> MergedChildrenAnswer {
        let call = WorkspaceCall.mergedChildren(request: request)
        let method = RPCMethod<WorkspaceCall, MergedChildrenAnswer>(call.method, changesState: call.changesState)
        return try await client.call(method, call)
    }

    /// Stops the merge `id` names up to right before git: this client no longer waits for it.
    ///
    /// A stop that does not reach the host stops nothing.
    package func stopMerge(_ id: UUID) async {
        let call = WorkspaceCall.mergeStop(id: id)
        let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
        _ = try? await client.call(method, call)
    }

    /// Tells the host what this client did when it asked before a Delete's folders go; an answer that does not reach
    /// the host keeps the workspace there, as no answer does.
    package func retired(_ params: DeleteRetiredParams) async {
        let call = WorkspaceCall.deleteRetired(params: params)
        let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
        _ = try? await client.call(method, call)
    }

    /// Tells the host the workspaces this client's Review dialogs are open about.
    ///
    /// - Throws: `HostError` when the host did not take them.
    package func tell(dialogs: [String: String]) async throws {
        let call = WorkspaceCall.dialogs(params: WorkspaceDialogsParams(dialogs: dialogs))
        let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
        _ = try await client.call(method, call)
    }

    /// Hands the host what one Delete of this client put in the trash: the host keeps it while Undo is offered for
    /// `undo` (no longer than its own window), then purges it and tells (``News/purged(_:)``).
    ///
    /// - Throws: `HostError` when the host did not take it: the entries wait for its sweep.
    package func keep(_ records: [TrashedWorktree], batch: UUID, undo: Duration) async throws {
        guard !records.isEmpty else { return }
        let call = WorkspaceCall.keepTrashed(
            params: TrashKeepParams(batch: batch, records: records, undoSeconds: Self.seconds(of: undo))
        )
        let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
        _ = try await client.call(method, call)
    }

    /// Asks the host to sweep the trash under `root` and of the projects now; returns once the sweep is done, what it
    /// purged told as any purge the host starts by itself.
    ///
    /// - Throws: `HostError` when the host could not be asked.
    package func sweep(root: URL?, projects: [URL]) async throws {
        let call = WorkspaceCall.sweepTrash(root: root, projects: projects)
        let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
        _ = try await client.call(method, call)
    }

    /// Brings trashed worktrees back for an Undo, through the host's keeper of the trash.
    ///
    /// - Returns: The worktrees that did not come back, with why; each `notReached` when the host could not be asked.
    package func restore(_ records: [TrashedWorktree]) async -> [RestoreFailure] {
        await HostWorkspaceMaker(client: client).restore(records)
    }

    /// Erases trashed worktrees for good now, through the host's keeper of the trash.
    package func purge(_ records: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult {
        await HostWorkspaceMaker(client: client).purge(records, teardown: teardown)
    }

    /// `duration` in seconds, as the wire carries an Undo window.
    private static func seconds(of duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// What the host tells of its Deletes and its trash from now on, followed again after a gap.
    package func news() -> AsyncStream<News> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                var position: EventPosition?
                while !Task.isCancelled {
                    do {
                        for try await delivery in await client.events([.workspaces], after: position) {
                            position = delivery.position
                            guard case .event(let event) = delivery, let news = Self.news(in: event) else { continue }
                            continuation.yield(news)
                        }
                        break
                    } catch let lagged as SubscriptionLagged {
                        position = lagged.position
                    } catch {
                        // The host refused: it keeps no such topic.
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The news `event` tells, `nil` for another event of the topic.
    private static func news(in event: HostEvent) -> News? {
        let decoder = JSONDecoder()
        guard let data = try? JSONEncoder().encode(event.payload) else { return nil }
        switch event.kind {
        case DeleteNews.retiringKind, DeleteNews.endedKind:
            return (try? decoder.decode(DeleteNews.self, from: data)).map(News.delete)
        case TrashPurge.kind:
            return (try? decoder.decode(TrashPurge.self, from: data)).map(News.purged)
        default:
            return nil
        }
    }
}
