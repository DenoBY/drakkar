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
    /// A fact the host took about the turn of the agent in the pane `agentID` besides its events, such as a wait for
    /// its wake that passed or the exit a client told: a subscriber applies it to its own turn of the agent after the
    /// events told before it. `origin` is the connection of the client that told it, which has it already; `nil` for
    /// one the host found.
    case turn(agentID: String, AgentTurnFact, origin: String?)
}

/// The last a host knows of one agent: the `agents` topic's snapshot is a list of them.
package struct AgentRecord: Codable, Hashable, Sendable {
    /// The agent's pane, `nil` for an agent outside one.
    package var agentID: String?
    /// Its session.
    package var sessionID: String
    /// The status of its turn as the host follows it (``AgentTurn/status``, not as it shows) for an agent in a pane,
    /// else the status its last event put it in; `nil` before one did.
    package var status: AgentStatus?
    /// The last its status line reported.
    package var usage: AgentUsage?
    /// When the host last heard of it.
    package var at: Date
    /// The workspace of its pane as the pane was placed (``AgentPlacement``), `nil` for one placed in none.
    package var workspace: AgentWorkspace?

    package init(
        agentID: String?,
        sessionID: String,
        status: AgentStatus?,
        usage: AgentUsage?,
        at: Date,
        workspace: AgentWorkspace? = nil
    ) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.status = status
        self.usage = usage
        self.at = at
        self.workspace = workspace
    }

    /// The key of the agent's events.
    package var key: String { agentID ?? sessionID }
}

/// What following a host's agents gives: their notices, the last of each agent when the journal lost what came
/// between, and what the following went past, for the subscriber's log.
package enum AgentNoticeDelivery: Hashable, Sendable {
    /// Something an agent did or reported.
    case notice(AgentNotice)
    /// The last the host knows of each agent: its journal no longer holds the notices since the subscriber's
    /// place, which are not told again.
    case snapshot([AgentRecord])
    /// A notice that does not read, or a subscription that failed and is asked again; nothing a user sees.
    case trouble(String)
}

extension HostClient {
    /// Follows what the host tells of its agents, from the start of its journal.
    ///
    /// A subscriber that fell behind goes on where it stopped; a journal that no longer holds that place gives the
    /// last of each agent instead. A subscription the host fails is asked again from the same place, after
    /// `retryDelay` and twice as long each time it fails again, at most ``agentNoticesMaxRetryDelay``; only a host
    /// without the topic ends the following. Troubles are told when the following starts failing and when it works
    /// again, not at every attempt.
    ///
    /// - Parameters:
    ///   - host: The host the client connects to, whose journal it starts at.
    ///   - retryDelay: How long to wait before asking again for a subscription that failed the first time.
    /// - Returns: The deliveries in the host's order; the stream ends when the host has no such topic.
    package nonisolated func agentNotices(
        of host: HostID,
        retryDelay: Duration = .seconds(1)
    ) -> AsyncStream<AgentNoticeDelivery> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentNoticeDelivery.self)
        let task = Task { [weak self] in
            var position = EventPosition(hostId: host, seq: 0)
            var delay = retryDelay
            var failing = false
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    for try await delivery in await events([.agents], after: position) {
                        if failing {
                            failing = false
                            delay = retryDelay
                            continuation.yield(.trouble("Following the agents works again."))
                        }
                        if let told = Self.agentDelivery(delivery) { continuation.yield(told) }
                        position = delivery.position
                    }
                    break
                } catch let lagged as SubscriptionLagged {
                    position = lagged.position ?? position
                } catch HostError.versionMismatch {
                    // The host keeps no such topic: nothing to ask again.
                    break
                } catch {
                    if !failing {
                        failing = true
                        continuation.yield(.trouble("Following the agents failed, asking again: \(error)"))
                    }
                    try? await Task.sleep(for: delay)
                    delay = min(delay * 2, Self.agentNoticesMaxRetryDelay)
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The longest wait before asking again for the agents' notices.
    package static let agentNoticesMaxRetryDelay: Duration = .seconds(30)

    /// What one delivery of the `agents` topic tells, `nil` for a snapshot of another topic.
    private static func agentDelivery(_ delivery: EventDelivery) -> AgentNoticeDelivery? {
        switch delivery {
        case .event(let event):
            do {
                return .notice(try event.payload.decode(AgentNotice.self))
            } catch {
                return .trouble("An agent's notice \(event.kind) does not read: \(error)")
            }
        case .snapshot(_, let snapshots):
            guard let payload = snapshots.first(where: { $0.topic == .agents })?.payload else { return nil }
            do {
                return .snapshot(try payload.decode([AgentRecord].self))
            } catch {
                return .trouble("The agents' snapshot does not read: \(error)")
            }
        }
    }
}
