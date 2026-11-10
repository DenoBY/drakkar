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
