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
    /// The kind of the topic's event.
    package static let kind = "connection.call"

    /// The connection's full name.
    package var connection: String
    /// When the call ended, by the host's clock.
    package var at: Timestamp
    /// Why it did not reach the connection; `nil` when it did.
    package var failure: ConnectionFailure?
    /// Who called, such as `claude in shop` or `an automation`; `nil` when unknown.
    package var caller: String?

    package init(connection: String, at: Timestamp, failure: ConnectionFailure?, caller: String?) {
        self.connection = connection
        self.at = at
        self.failure = failure
        self.caller = caller
    }

    /// The news of the call `record` keeps of `connection`.
    package init(connection: String, record: ConnectionCallRecord) {
        self.init(connection: connection, at: Timestamp(record.at), failure: record.failure, caller: record.caller)
    }
}

extension ConnectionCallNews: Codable {
    // Flat, and the cause apart from the words: a client that does not know a newer cause still reads the reason.
    private enum CodingKeys: String, CodingKey {
        case connection, at, ok, reason, cause, detail, fix, output, caller
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connection = try container.decode(String.self, forKey: .connection)
        at = try container.decode(Timestamp.self, forKey: .at)
        caller = try container.decodeIfPresent(String.self, forKey: .caller)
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
        try container.encode(failure.short, forKey: .reason)
        try container.encode(failure.cause, forKey: .cause)
        try container.encode(failure.detail, forKey: .detail)
        if !failure.fix.isEmpty { try container.encode(failure.fix, forKey: .fix) }
        if !failure.output.isEmpty { try container.encode(failure.output, forKey: .output) }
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
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.connections], afterLag: .fromSnapshots, retryDelay: retryDelay) {
                    let news = Self.news(in: delivery)
                    if !news.isEmpty { continuation.yield(news) }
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
            guard event.topic == .connections, event.kind == ConnectionCallNews.kind,
                let news = try? event.payload.decode(ConnectionCallNews.self)
            else { return [] }
            return [news]
        }
    }
}
