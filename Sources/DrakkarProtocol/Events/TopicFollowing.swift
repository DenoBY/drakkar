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
    /// A subscription that fell behind is asked again at once, as `afterLag` says. One the host failed, such as with
    /// an answer that did not fit, is asked again from where it stopped after `retryDelay`, twice as long each time
    /// it fails again, at most ``followMaxRetryDelay``; only a host without `events.subscribe` ends the following.
    ///
    /// - Parameters:
    ///   - topics: The topics.
    ///   - afterLag: Where to go on after the subscriber fell behind.
    ///   - retryDelay: How long to wait before asking again for a subscription that failed the first time.
    /// - Returns: The deliveries in the host's order; the stream ends when the host has no `events.subscribe`.
    package nonisolated func follow(
        _ topics: Set<EventTopic>,
        afterLag: LagResume,
        retryDelay: Duration = .seconds(1)
    ) -> AsyncStream<EventDelivery> {
        let (stream, continuation) = AsyncStream.makeStream(of: EventDelivery.self)
        let task = Task { [weak self] in
            var position: EventPosition?
            var delay = retryDelay
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    for try await delivery in await events(topics, after: position) {
                        delay = retryDelay
                        position = delivery.position
                        continuation.yield(delivery)
                    }
                    break
                } catch let lagged as SubscriptionLagged {
                    position = afterLag == .whereItStopped ? lagged.position : nil
                } catch HostError.versionMismatch {
                    // A host without events: nothing to ask again.
                    break
                } catch {
                    try? await Task.sleep(for: delay)
                    delay = min(delay * 2, Self.followMaxRetryDelay)
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
