import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a call of a connection on a host went, as its `connections` topic tells it: the event `connection.call`, key the
/// connection, and the topic's snapshot, the last call of each.
///
/// Its words hold no secret's value: the host hides each value the connection was called with, as in its log.
package struct ConnectionCallNews: Hashable, Sendable {
    /// The connection's full name.
    package var connection: String
    /// When the call ended, by the host's clock.
    package var at: Timestamp
    /// Why it did not reach the connection; `nil` when it did.
    package var failure: ConnectionFailure?
    /// Who called, such as `claude in shop` or `an automation`; `nil` when unknown.
    package var caller: String?
    /// When the calls began to fail without one reaching the connection since; `nil` for a call that reached it, or
    /// from a host that does not say.
    package var failingSince: Timestamp?

    package init(
        connection: String,
        at: Timestamp,
        failure: ConnectionFailure?,
        caller: String?,
        failingSince: Timestamp? = nil
    ) {
        self.connection = connection
        self.at = at
        self.failure = failure
        self.caller = caller
        self.failingSince = failingSince
    }

    /// The news of the call `record` keeps of `connection`.
    package init(connection: String, record: ConnectionCallRecord) {
        self.init(
            connection: connection,
            at: Timestamp(record.at),
            failure: record.failure,
            caller: record.caller,
            failingSince: record.failingSince.map(Timestamp.init)
        )
    }

    /// The call as a journal keeps it, after `previous`, the last one of the connection known before it, when the
    /// host does not say since when the calls fail.
    package func record(after previous: ConnectionCallRecord?) -> ConnectionCallRecord {
        guard failure != nil, let failingSince else {
            return .after(previous, at: at.date, failure: failure, caller: caller)
        }
        return ConnectionCallRecord(at: at.date, failure: failure, failingSince: failingSince.date, caller: caller)
    }
}

extension ConnectionCallNews: Codable {
    // Flat, and the cause apart from the words: a client that does not know a newer cause still reads the reason.
    private enum CodingKeys: String, CodingKey {
        case connection, at, ok, reason, cause, detail, fix, output, caller, since
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connection = try container.decode(String.self, forKey: .connection)
        at = try container.decode(Timestamp.self, forKey: .at)
        caller = try container.decodeIfPresent(String.self, forKey: .caller)
        failingSince = try container.decodeIfPresent(Timestamp.self, forKey: .since)
        let reason = try container.decodeIfPresent(String.self, forKey: .reason)
        let ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? (reason == nil)
        guard !ok else {
            failure = nil
            return
        }
        let cause = (try? container.decodeIfPresent(ConnectionFailure.Cause.self, forKey: .cause)) ?? nil
        failure = ConnectionFailure(
            cause ?? .other(reason ?? "Failed"),
            detail: try container.decodeIfPresent(String.self, forKey: .detail) ?? "",
            fix: try container.decodeIfPresent(String.self, forKey: .fix) ?? "",
            output: try container.decodeIfPresent(String.self, forKey: .output) ?? ""
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(connection, forKey: .connection)
        try container.encode(at, forKey: .at)
        try container.encodeIfPresent(caller, forKey: .caller)
        try container.encode(failure == nil, forKey: .ok)
        guard let failure else { return }
        try container.encodeIfPresent(failingSince, forKey: .since)
        try container.encode(failure.short, forKey: .reason)
        try container.encode(failure.cause, forKey: .cause)
        try container.encode(failure.detail, forKey: .detail)
        if !failure.fix.isEmpty { try container.encode(failure.fix, forKey: .fix) }
        if !failure.output.isEmpty { try container.encode(failure.output, forKey: .output) }
    }
}

/// Calls of connections a host told of at once.
package struct ConnectionCallBatch: Hashable, Sendable {
    package var news: [ConnectionCallNews]
    /// Whether it is the last call of every connection the host's journal holds, as the topic's snapshot tells it.
    package var isWhole: Bool

    package init(news: [ConnectionCallNews], isWhole: Bool) {
        self.news = news
        self.isWhole = isWhole
    }
}

extension HostConnections {
    /// The calls of connections on the host as they end, followed until the caller stops.
    ///
    /// The last call of each comes first, and again whenever the following starts over. A host that keeps no journal
    /// of calls tells none.
    ///
    /// - Parameter retryDelay: How long to wait before asking again for a subscription the host failed.
    /// - Returns: The news, each batch in the host's order.
    package func calls(retryDelay: Duration = .seconds(1)) -> AsyncStream<[ConnectionCallNews]> {
        let batches = callBatches(retryDelay: retryDelay)
        return AsyncStream { continuation in
            let task = Task {
                for await batch in batches where !batch.news.isEmpty { continuation.yield(batch.news) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The calls of connections on the host as they end, each batch saying whether it is the last call of every one,
    /// followed until the caller stops.
    ///
    /// - Parameter retryDelay: How long to wait before asking again for a subscription the host failed.
    /// - Returns: The batches in the host's order, the whole journal first and again whenever the following starts over.
    package func callBatches(retryDelay: Duration = .seconds(1)) -> AsyncStream<ConnectionCallBatch> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.connections], afterLag: .fromSnapshots, retryDelay: retryDelay) {
                    let isWhole = if case .snapshot = delivery { true } else { false }
                    continuation.yield(ConnectionCallBatch(news: Self.news(in: delivery), isWhole: isWhole))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The news `delivery` tells; an entry this build cannot read is left out.
    static func news(in delivery: EventDelivery) -> [ConnectionCallNews] {
        switch delivery {
        case .snapshot(_, let snapshots):
            guard case .array(let items)? = snapshots.first(where: { $0.topic == .connections })?.payload else {
                return []
            }
            return items.compactMap { try? $0.decode(ConnectionCallNews.self) }
        case .event(let event):
            guard case .connectionCall(let news) = event.body else { return [] }
            return [news]
        }
    }
}
