#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A running agent process and the session it runs, as the agent itself reports it.
///
/// It tells what hooks may leave out: that a session runs outside Drakkar, and the status of a turn
/// stopped without an event.
package struct AgentPresence: Codable, Sendable, Hashable {
    /// What the process is doing.
    package enum Status: Codable, Sendable, Hashable {
        case idle
        case busy
        /// Waiting for the user, such as on a permission prompt.
        case waiting
        /// A status Drakkar does not know.
        case unknown
    }

    package var pid: Int32
    package var sessionID: String
    package var status: Status
    /// When ``status`` last changed; `nil` when the agent does not tell.
    package var statusUpdatedAt: Date?
    package var name: String?
    /// Where the agent's own message tool reaches exactly this process, which no other shares as it may a name.
    package var address: String?

    package init(
        pid: Int32,
        sessionID: String,
        status: Status = .idle,
        statusUpdatedAt: Date? = nil,
        name: String? = nil,
        address: String? = nil
    ) {
        self.pid = pid
        self.sessionID = sessionID
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
        self.name = name
        self.address = address
    }
}
