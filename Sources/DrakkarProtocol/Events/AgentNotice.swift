import DrakkarModel
import Synchronization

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
    /// What the status line of an agent of the kind `agent` reported: its model, context and limits.
    case usage(agentID: String?, agent: AgentKind, AgentUsage)
    /// A fact the host took about the turn of the agent in the pane `agentID` besides its events, such as a wait for
    /// its wake that passed or the exit a client told: a subscriber applies it to its own turn of the agent after the
    /// events told before it. `origin` is the connection of the client that told it, which has it already; `nil` for
    /// one the host found.
    case turn(agentID: String, AgentTurnFact, origin: String?)
    /// What the agent in the pane `agentID` runs without; `nil` once it does not.
    case caution(agentID: String, AgentCaution?)
    /// The lines of its flow the agent in the pane `agentID` didn't take as it started; empty when it took them all.
    case flowRefusals(agentID: String, [FlowRefusal])
    /// What the session of the agent in the pane `agentID` is called, as the host read or renamed it.
    case titled(agentID: String, session: String, SessionTitle)
    /// The host follows the agent of the pane `agentID` no more: the pane closed, or its agent ended. The same pane may
    /// start one again.
    case gone(agentID: String)
}

/// The last a host knows of one agent: the `agents` topic's snapshot is a list of them.
package struct AgentRecord: Codable, Hashable, Sendable {
    /// The agent's pane, `nil` for an agent outside one.
    package var agentID: String?
    package var agent: AgentKind?
    /// The Inbox item whose session goes on in its pane (``AgentPlacement``).
    package var inboxItem: UUID?
    /// Its session.
    package var sessionID: String
    /// The status of its turn as the host follows it (``AgentTurn/status``, not as it shows) for an agent in a pane,
    /// else the status its last event put it in; `nil` before one did.
    package var status: AgentStatus?
    /// What the workspaces the agent created hold of the turn the host follows, `nil` for an agent it follows none
    /// of, and from a host that tells only ``status`` with its hold in it.
    package var hold: AgentHold?
    /// The last its status line reported.
    package var usage: AgentUsage?
    /// When the host last heard of it.
    package var at: Date
    /// The workspace of its pane as the pane was placed (``AgentPlacement``), `nil` for one placed in none.
    package var workspace: AgentWorkspace?
    package var terminal: TerminalSessionID?
    /// When the status it shows last changed; `nil` for an agent the host follows no turn of.
    package var statusSince: Date?
    package var isStarting: Bool?
    package var startQuestion: String?
    package var title: String?
    /// ``AgentTurn/lastLine``.
    package var lastLine: String?
    package var background: StandingBackground?

    package init(
        agentID: String?,
        agent: AgentKind? = nil,
        inboxItem: UUID? = nil,
        sessionID: String,
        status: AgentStatus?,
        hold: AgentHold? = nil,
        usage: AgentUsage?,
        at: Date,
        workspace: AgentWorkspace? = nil,
        terminal: TerminalSessionID? = nil
    ) {
        self.agentID = agentID
        self.agent = agent
        self.inboxItem = inboxItem
        self.sessionID = sessionID
        self.status = status
        self.hold = hold
        self.usage = usage
        self.at = at
        self.workspace = workspace
        self.terminal = terminal
    }

    /// The key of the agent's events.
    package var key: String { agentID ?? sessionID }
}

/// Where the earlier notices of one host's agents end, in the host's clock: kept across followings of the host, such as
/// those of each new client after Connect again, so only what came before the first is earlier.
package final class AgentNoticesSince: Sendable {
    private let moment = Mutex<Timestamp?>(nil)

    package init() {}

    /// The end of earlier notices, which `handshake` sets when it is not set yet.
    func take(_ handshake: Timestamp) -> Timestamp {
        moment.withLock { moment in
            let taken = moment ?? handshake
            moment = taken
            return taken
        }
    }
}

/// What following a host's agents gives: their notices, the last of each agent when the journal lost what came
/// between, and what the following went past, for the subscriber's log.
package enum AgentNoticeDelivery: Hashable, Sendable {
    /// Something an agent did or reported.
    case notice(AgentNotice)
    /// A notice the host's journal held from before the following's first connection, such as what an agent did
    /// while the app was closed: it brings the agent's turn up to date, but it is no news.
    case earlier(AgentNotice)
    /// The last the host knows of each agent: its journal no longer holds the notices since the subscriber's
    /// place, which are not told again.
    case snapshot([AgentRecord])
    /// A notice that does not read, or a subscription that failed and is asked again; nothing a user sees.
    case trouble(String, error: LoggedError? = nil)
}

extension HostClient {
    /// Follows what the host tells of its agents, from the start of its journal.
    ///
    /// What the host told before `since` comes as ``AgentNoticeDelivery/earlier(_:)``; both times are the host's
    /// clock. The subscription is read only as fast as the caller takes its deliveries: a caller that fell behind goes
    /// on where it stopped; a journal that no longer holds that place gives the last of each agent instead. A
    /// subscription the host fails is asked again from the same place, after `retryDelay` and twice as long each time
    /// it fails again, at most ``agentNoticesMaxRetryDelay``; only a host without the topic ends the following.
    /// Troubles are told when the following starts failing and when it works again, not at every attempt.
    ///
    /// - Parameters:
    ///   - host: The host the client connects to, whose journal it starts at.
    ///   - since: Where earlier notices end; one not set yet takes the handshake of the connection that answers this
    ///     following's first subscription.
    ///   - retryDelay: How long to wait before asking again for a subscription that failed the first time.
    /// - Returns: The deliveries in the host's order; the stream ends when the host has no such topic.
    package nonisolated func agentNotices(
        of host: HostID,
        since: AgentNoticesSince = AgentNoticesSince(),
        retryDelay: Duration = .seconds(1)
    ) -> AsyncStream<AgentNoticeDelivery> {
        let follower = AgentNoticeFollower(client: self, host: host, since: since, retryDelay: retryDelay)
        return AsyncStream { await follower.next() }
    }

    /// The longest wait before asking again for the agents' notices.
    package static let agentNoticesMaxRetryDelay: Duration = .seconds(30)

    /// What one delivery of the `agents` topic tells, `nil` for a snapshot of another topic; an event from before
    /// `connectedAt` is an earlier notice.
    fileprivate static func agentDelivery(_ delivery: EventDelivery, connectedAt: Timestamp) -> AgentNoticeDelivery? {
        switch delivery {
        case .event(let event):
            let body = event.body
            guard case .agentNotice(let notice, _) = body else {
                return .trouble("An agent's notice \(body.kind) does not read")
            }
            if event.at < connectedAt { return .earlier(notice) }
            return .notice(notice)
        case .snapshot(_, let snapshots):
            guard let payload = snapshots.first(where: { $0.topic == .agents })?.payload else { return nil }
            do {
                return .snapshot(try payload.decode([Lossy<AgentRecord>].self).compactMap(\.value))
            } catch {
                return .trouble("The agents' snapshot does not read", error: LoggedError(error))
            }
        }
    }
}

/// The state of one ``HostClient/agentNotices(of:since:retryDelay:)``, read a delivery at a time.
private actor AgentNoticeFollower {
    private weak var client: HostClient?
    private let since: AgentNoticesSince
    private let retryDelay: Duration
    private var subscription: AsyncThrowingStream<SubscribedDelivery, any Error>.AsyncIterator?
    private var position: EventPosition
    private var delay: Duration
    private var failing = false
    private var waitBeforeAsking = false
    private var told: [AgentNoticeDelivery] = []

    init(client: HostClient, host: HostID, since: AgentNoticesSince, retryDelay: Duration) {
        self.client = client
        self.since = since
        self.retryDelay = retryDelay
        position = EventPosition(hostId: host, seq: 0)
        delay = retryDelay
    }

    func next() async -> AgentNoticeDelivery? {
        while !Task.isCancelled {
            if !told.isEmpty { return told.removeFirst() }
            guard let client else { return nil }
            if waitBeforeAsking {
                waitBeforeAsking = false
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, HostClient.agentNoticesMaxRetryDelay)
            }
            var deliveries =
                if let subscription { subscription } else {
                    await client.eventsWithHandshake([.agents], after: position).makeAsyncIterator()
                }
            do {
                guard let subscribed = try await deliveries.next(isolation: self) else { return nil }
                subscription = deliveries
                take(subscribed)
            } catch let lagged as SubscriptionLagged {
                subscription = nil
                position = lagged.position ?? position
            } catch HostError.versionMismatch {
                // The host keeps no such topic: nothing to ask again.
                return nil
            } catch {
                subscription = nil
                waitBeforeAsking = true
                if !failing {
                    failing = true
                    told.append(.trouble("Following the agents failed, asking again", error: LoggedError(error)))
                }
            }
        }
        return nil
    }

    private func take(_ subscribed: SubscribedDelivery) {
        if failing {
            failing = false
            delay = retryDelay
            told.append(.trouble("Following the agents works again."))
        }
        let connectedAt = since.take(subscribed.handshake)
        if let delivery = HostClient.agentDelivery(subscribed.delivery, connectedAt: connectedAt) {
            told.append(delivery)
        }
        position = subscribed.delivery.position
    }
}
