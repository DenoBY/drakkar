import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host tells of its agents on the `agents` topic, read from their hooks on the host's own machine.
///
/// The hooks never cross the network, their events do. The event's key is the agent: its pane, or its session when
/// the agent runs outside a pane.
package enum AgentNotice: Codable, Hashable, Sendable {
    /// Something the agent did.
    case event(AgentEvent)
    /// What the agent's status line reported: its model, context and limits.
    case usage(agentID: String?, AgentUsage)
}

/// The last a host knows of one agent: the `agents` topic's snapshot is a list of them.
package struct AgentRecord: Codable, Hashable, Sendable {
    /// The agent's pane, `nil` for an agent outside one.
    package var agentID: String?
    /// Its session.
    package var sessionID: String
    /// The status its last event put it in, `nil` before one did.
    package var status: AgentStatus?
    /// The last its status line reported.
    package var usage: AgentUsage?
    /// When the host last heard of it.
    package var at: Date

    package init(agentID: String?, sessionID: String, status: AgentStatus?, usage: AgentUsage?, at: Date) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.status = status
        self.usage = usage
        self.at = at
    }

    /// The key of the agent's events.
    package var key: String { agentID ?? sessionID }
}

extension HostClient {
    /// Follows what the host tells of its agents, from the start of its journal.
    ///
    /// A subscriber that fell behind goes on where it stopped; a journal that no longer holds the start gives a
    /// snapshot, which tells no notice: what an agent did before is not told again.
    ///
    /// - Parameter host: The host the client connects to, whose journal it starts at.
    /// - Returns: The notices in the host's order; the stream ends when the host refuses the topic.
    package nonisolated func agentNotices(of host: HostID) -> AsyncStream<AgentNotice> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentNotice.self)
        let task = Task { [weak self] in
            var position = EventPosition(hostId: host, seq: 0)
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    for try await delivery in await events([.agents], after: position) {
                        if case .event(let event) = delivery,
                            let notice = try? JSONDecoder().decode(
                                AgentNotice.self,
                                from: JSONEncoder().encode(event.payload)
                            )
                        {
                            continuation.yield(notice)
                        }
                        position = delivery.position
                    }
                    break
                } catch let lagged as SubscriptionLagged {
                    position = lagged.position ?? position
                } catch {
                    // The host refused: it keeps no such topic.
                    break
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
