package typealias ConnectionRequest = AgentRequest<ConnectionChange>

package struct ConnectionChange: AgentRequestChange {
    package enum Kind: Sendable, Hashable, Codable {
        /// The connection is new: `connections.json` has it already, and it does not work.
        case add(Connection)
        case save(Connection)
        case delete
    }

    package var connection: String
    package var kind: Kind

    package init(connection: String, kind: Kind) {
        self.connection = connection
        self.kind = kind
    }

    package var subject: String { connection }

    package var isAddition: Bool {
        if case .add = kind { true } else { false }
    }

    package var verb: AgentRequestVerb {
        switch kind {
        case .add: .add
        case .save: .change
        case .delete: .remove
        }
    }

    package var settings: Connection? {
        switch kind {
        case .add(let connection), .save(let connection): connection
        case .delete: nil
        }
    }

    package func renamed(to name: String) -> ConnectionChange {
        var renamed = self
        renamed.connection = name
        switch kind {
        case .add(var connection):
            connection.name = name
            renamed.kind = .add(connection)
        case .save(var connection):
            connection.name = name
            renamed.kind = .save(connection)
        case .delete: break
        }
        return renamed
    }
}

extension Connection {
    package func keepingUserMarks(of current: Connection?) -> Connection {
        var kept = self
        kept.environment = current?.environment
        if case .ssh(var server) = kind {
            server.machineKeys = if case .ssh(let now)? = current?.kind { now.machineKeys } else { [:] }
            kept.kind = .ssh(server)
        }
        return kept
    }
}

/// An agent's request as the user was shown it, over the connection as it was then: an answer counts only while both
/// are still so (``isAnswered(by:)``).
package struct ShownConnectionRequest: Sendable, Hashable, Codable {
    package var request: ConnectionRequest
    package var entry: ConnectionEntry

    package init(_ request: ConnectionRequest, over entry: ConnectionEntry) {
        self.request = request
        self.entry = entry
    }

    package func isAnswered(by shown: ShownConnectionRequest) -> Bool {
        // By the id alone: the request's date loses its fractions on the way to a window.
        request.id == shown.request.id && entry == shown.entry
    }

    package var proposed: Connection? {
        switch request.change.kind {
        case .add: entry.current
        case .save(let connection): connection.keepingUserMarks(of: entry.allowed ?? entry.current)
        case .delete: nil
        }
    }
}

extension ConnectionsSnapshot {
    package func shownRequest(about name: String) -> ShownConnectionRequest? {
        guard let entry = entry(named: name), let request = requests.first(where: { $0.change.connection == name })
        else { return nil }
        return ShownConnectionRequest(request, over: entry)
    }

    package func waits(_ name: String) -> Bool {
        entry(named: name)?.change != nil || requests.contains { $0.change.connection == name }
    }

    package func isAddedByAgent(_ name: String) -> Bool {
        guard let shown = shownRequest(about: name) else { return false }
        return shown.request.change.isAddition && shown.entry.allowed == nil
    }

    package func change(saving proposal: Connection) -> ConnectionChange? {
        let name = proposal.name
        let entry = entry(named: name)
        let proposed = proposal.keepingUserMarks(of: entry?.allowed ?? entry?.current)
        if entry == nil || isAddedByAgent(name) {
            return ConnectionChange(connection: name, kind: .add(proposed))
        }
        if proposed == entry?.allowed ?? entry?.current { return nil }
        return ConnectionChange(connection: name, kind: .save(proposed))
    }
}
