import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the daemon and a session say on the session's socket: frames and JSON-RPC, as between a client and the
/// host.
///
/// It only grows: a daemon understands the sessions of every older build that still run, since a session
/// outlives the daemon that started it.
enum SessionProtocol {
    /// Grows with an incompatible change, which additive changes are not.
    static let version = 1
}

/// The id of a session, which names its socket `sessions/<id>.sock`: 1 to 36 lowercase letters, digits and `-`,
/// such as a lowercase UUID.
package struct SessionID: Hashable, Sendable, CustomStringConvertible {
    static let maximumLength = 36

    package let rawValue: String

    package init?(_ text: String) {
        let allowed = text.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || byte == UInt8(ascii: "-")
        }
        guard allowed, (1...Self.maximumLength).contains(text.utf8.count) else { return nil }
        rawValue = text
    }

    package var description: String { rawValue }
}

/// The params of `session.hello`, the daemon's first call on a session's socket.
struct SessionHelloParams: Codable, Sendable {
    var sessionProtocolVersion: Int
    /// Whether the daemon holds the last screen of a terminal stream for its client (`DataFlags.lastScreen`); an older
    /// daemon, which says nothing, would take it for a snapshot and lose the stream's `end`.
    var holdsLastScreen: Bool?
}

/// The session's answer to `session.hello`.
struct SessionHello: Codable, Hashable, Sendable {
    var sessionProtocolVersion: Int
    var id: String
    /// The build of the `drakkar-host` the session runs, which may be older than the daemon's.
    var build: String
    /// The session's process.
    var pid: Int32
    /// The program the session runs.
    var programPid: Int32
    var startedAt: Timestamp
    var servesCopies: Bool?
    var agent: JSONValue?
}

extension RPCMethod where Params == SessionHelloParams, Result == SessionHello {
    /// The handshake on a session's socket.
    static var sessionHello: Self { Self("session.hello", changesState: false) }
}

// Besides its handshake and `session.resync`, a session answers the `terminal.*` calls of its own terminal as a
// host does: `attach`, `detach`, `resize` and `close`; the daemon passes a client's on.

/// The params of `session.resync`.
struct SessionResyncParams: Codable, Sendable {
    /// The stream of `terminal.attach` whose client is behind.
    var streamId: UInt32
}

extension RPCMethod where Params == SessionResyncParams, Result == Empty {
    /// Sends a stream a snapshot of a new epoch: its client's queue on the daemon's connection dropped output.
    static var sessionResync: Self { Self("session.resync", changesState: false) }
}

struct SessionAgentParams: Codable, Sendable {
    var agent: JSONValue?
}

struct SessionTypeParams: Codable, Sendable {
    var bytes: Data
}

struct SessionHoldParams: Codable, Sendable {
    var size: TerminalSize?
}

struct SessionCopySnapshotParams: Codable, Sendable {
    var streamId: UInt32
    var withScrollback: Bool
    /// A session of an older build does not know it and answers with the whole scrollback.
    var rowsOfTail: Int?

    init(streamId: UInt32, _ scope: TerminalCopyScope) {
        self.streamId = streamId
        withScrollback = scope != .screen
        if case .tail(let rows) = scope { rowsOfTail = rows }
    }

    var scope: TerminalCopyScope {
        guard withScrollback else { return .screen }
        return rowsOfTail.map { .tail(rows: $0) } ?? .scrollback
    }
}

struct SessionCopySnapshotAsked: Codable, Sendable {
    var epochBefore: UInt32
}

extension RPCMethod where Params == SessionAgentParams, Result == Empty {
    static var sessionAgent: Self { Self("session.agent", changesState: false) }
}

extension RPCMethod where Params == SessionTypeParams, Result == Empty {
    /// Types into the terminal: a call and not a stream, whose chunks would overtake `session.hold`.
    static var sessionType: Self { Self("session.type", changesState: false) }
}

extension RPCMethod where Params == SessionHoldParams, Result == Empty {
    static var sessionHold: Self { Self("session.hold", changesState: false) }
}

extension RPCMethod where Params == Empty, Result == TerminalAttachment {
    static var sessionCopy: Self { Self("session.copy", changesState: false) }
}

extension RPCMethod where Params == SessionCopySnapshotParams, Result == SessionCopySnapshotAsked {
    static var sessionCopySnapshot: Self { Self("session.copy.snapshot", changesState: false) }
}
