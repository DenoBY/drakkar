extension HostClient {
    /// Where a follower of topics goes on once its subscription fell behind (``SubscriptionLagged``).
    package enum LagResume: Sendable {
        /// Where it stopped: the host gives what it missed, or the snapshots once its journal lost that place.
        case whereItStopped
        /// From the topics' snapshots: what it missed may hold what a snapshot tells whole.
        case fromSnapshots
    }

    /// The longest wait before asking again for a subscription the host failed.
    package static let followMaxRetryDelay: Duration = .seconds(30)

    /// Follows `topics` until the caller stops.
    ///
    /// The subscription is read only as fast as the caller takes its deliveries, so a caller that falls behind gets
    /// ``SubscriptionLagged`` from it rather than a backlog that grows without limit; it is asked again at once, as
    /// `afterLag` says. One the host failed, such as with an answer that did not fit, is asked again from where it
    /// stopped after `retryDelay`, twice as long each time it fails again, at most ``followMaxRetryDelay``; only a host
    /// without `events.subscribe`, or one that keeps a topic from this client, ends the following.
    ///
    /// - Parameters:
    ///   - topics: The topics.
    ///   - start: The last delivery the caller took in an earlier following, `nil` to start from the snapshots.
    ///   - afterLag: Where to go on after the subscriber fell behind.
    ///   - retryDelay: How long to wait before asking again for a subscription that failed the first time.
    /// - Returns: The deliveries in the host's order; the stream ends when the host gives no such subscription.
    package nonisolated func follow(
        _ topics: Set<EventTopic>,
        after start: EventPosition? = nil,
        afterLag: LagResume,
        retryDelay: Duration = .seconds(1)
    ) -> AsyncStream<EventDelivery> {
        let follower = TopicFollower(
            client: self,
            topics: topics,
            start: start,
            afterLag: afterLag,
            retryDelay: retryDelay
        )
        return AsyncStream { await follower.next() }
    }
}

/// The state of one ``HostClient/follow(_:after:afterLag:retryDelay:)``, read a delivery at a time.
private actor TopicFollower {
    private weak var client: HostClient?
    private let topics: Set<EventTopic>
    private let afterLag: HostClient.LagResume
    private let retryDelay: Duration
    private var subscription: AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator?
    private var position: EventPosition?
    private var delay: Duration

    init(
        client: HostClient,
        topics: Set<EventTopic>,
        start: EventPosition?,
        afterLag: HostClient.LagResume,
        retryDelay: Duration
    ) {
        self.client = client
        self.topics = topics
        position = start
        self.afterLag = afterLag
        self.retryDelay = retryDelay
        delay = retryDelay
    }

    func next() async -> EventDelivery? {
        while !Task.isCancelled {
            guard let client else { return nil }
            var deliveries =
                if let subscription { subscription } else {
                    await client.events(topics, after: position).makeAsyncIterator()
                }
            do {
                guard let delivery = try await deliveries.next(isolation: self) else { return nil }
                subscription = deliveries
                delay = retryDelay
                position = delivery.position
                return delivery
            } catch let lagged as SubscriptionLagged {
                subscription = nil
                position = afterLag == .whereItStopped ? lagged.position : nil
            } catch HostError.versionMismatch {
                // A host without events: nothing to ask again.
                return nil
            } catch HostError.unauthorized {
                return nil
            } catch {
                subscription = nil
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, HostClient.followMaxRetryDelay)
            }
        }
        return nil
    }
}
