import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host stands with its own sign-in to a connection's MCP server, without its tokens: the answer to
/// `connection.signIn.list`, and the event `connection.signIn` of the `connections` topic, key the connection.
package struct ConnectionSignInState: Codable, Hashable, Sendable {
    /// The kind of the topic's event.
    package static let kind = "connection.signIn"

    /// The connection's full name.
    package var connection: String
    /// Against the address of the connection the host keeps: a sign-in to another resource is `signedOut`.
    package var status: MCPSignInStatus
    /// The client the host signs in with, which the Mac signs in with again for it; never with a secret. `nil` when
    /// the host keeps no sign-in, or its client is one the Mac cannot sign in with: the server forgot it, or it has a
    /// secret, which never leaves the host.
    package var client: MCPOAuthClient?

    package init(connection: String, status: MCPSignInStatus, client: MCPOAuthClient?) {
        self.connection = connection
        self.status = status
        self.client = client
    }

    /// The state of `record`, the host's sign-in to `connection`.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - record: The sign-in.
    ///   - serverURL: The address of the connection the host keeps; `nil` when it keeps none, which takes the sign-in
    ///     as it stands.
    package init(connection: String, record: MCPSignIn, serverURL: String?) {
        let reusable = record.clientRejected || record.client.clientSecret != nil ? nil : record.client
        self.init(
            connection: connection,
            status: record.status(serverURL: serverURL ?? record.resource),
            client: reusable
        )
    }

    /// The state of a connection the host keeps no sign-in to.
    package static func none(of connection: String) -> ConnectionSignInState {
        ConnectionSignInState(connection: connection, status: .signedOut, client: nil)
    }
}

/// The snapshot of the `connections` topic: the last call of each connection and the host's sign-ins, apart, so a
/// reader of one never takes an entry of the other for its own.
package struct ConnectionsTopicSnapshot: Codable, Hashable, Sendable {
    package var calls: [ConnectionCallNews]
    package var signIns: [ConnectionSignInState]

    package init(calls: [ConnectionCallNews], signIns: [ConnectionSignInState]) {
        self.calls = calls
        self.signIns = signIns
    }
}

/// What a delivery of the `connections` topic tells of the host's sign-ins.
package enum ConnectionSignInNews: Hashable, Sendable {
    /// Every sign-in the host keeps, in place of what the client knew: the topic's snapshot.
    case all([ConnectionSignInState])
    /// One sign-in changed; ``ConnectionSignInState/none(of:)`` when the host no longer keeps it.
    case changed(ConnectionSignInState)
}

extension HostConnections {
    /// The host's sign-ins as they change, followed until the caller stops.
    ///
    /// All of them come first, and again whenever the following starts over.
    ///
    /// - Parameter retryDelay: How long to wait before asking again for a subscription the host failed.
    /// - Returns: The news, in the host's order.
    package func signInChanges(retryDelay: Duration = .seconds(1)) -> AsyncStream<ConnectionSignInNews> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.connections], afterLag: .fromSnapshots, retryDelay: retryDelay) {
                    if let news = Self.signInNews(in: delivery) { continuation.yield(news) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// What `delivery` tells of the sign-ins, `nil` for nothing; an entry this build cannot read is left out.
    static func signInNews(in delivery: EventDelivery) -> ConnectionSignInNews? {
        switch delivery {
        case .snapshot(_, let snapshots):
            guard let payload = snapshots.first(where: { $0.topic == .connections })?.payload else { return nil }
            let items = payload["signIns"]?.arrayValue ?? []
            return .all(items.compactMap { try? $0.decode(ConnectionSignInState.self) })
        case .event(let event):
            guard event.topic == .connections, event.kind == ConnectionSignInState.kind,
                let state = try? event.payload.decode(ConnectionSignInState.self)
            else { return nil }
            return .changed(state)
        }
    }
}
