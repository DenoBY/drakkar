import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The protocol version: grows with an incompatible change, which additive changes are not.
package enum ProtocolVersion {
    /// The version this build speaks.
    package static let current = 1
}

/// A protocol feature a side announces in `initialize`; the connection uses the ones both announce.
///
/// New frame kinds and other non-additive features come only behind a capability. A capability
/// this build does not know still decodes.
package struct Capability: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The capabilities of a client of this build: version 1 needs none.
    package static let current: Set<Capability> = []
    /// The capabilities of a host of this build.
    ///
    /// What only a host can do a client reads in its handshake, not in ``Compatibility``, which keeps what both
    /// announce.
    package static let ofHost: Set<Capability> = [
        .pendingAsks, .terminalControl, .projects, .conversations, .changes, .agentActions, .limits,
        .pastedFiles, .inboxRows, .workspaceMenu, .agentWorktrees, .openTabs, .workspaceSetups, .push,
        .terminalTail, .firstFiles, .modelOfChat, .queueSend,
    ]

    /// The host tells what its agents ask on the topic `pendingAsks` and takes answers.
    ///
    /// No client announces it: whose answers a host takes goes by the connection, never by a client's word.
    package static let pendingAsks = Capability(rawValue: "pendingAsks")
    package static let terminalControl = Capability(rawValue: "terminalControl")
    package static let projects = Capability(rawValue: "projects")
    package static let conversations = Capability(rawValue: "conversations")
    package static let changes = Capability(rawValue: "changes")
    package static let agentActions = Capability(rawValue: "agentActions")
    package static let limits = Capability(rawValue: "limits")
    /// `terminal.paste.upload` works on every machine, not only on a server.
    package static let pastedFiles = Capability(rawValue: "pastedFiles")
    package static let inboxRows = Capability(rawValue: "inboxRows")
    package static let workspaceMenu = Capability(rawValue: "workspaceMenu")
    package static let agentWorktrees = Capability(rawValue: "agentWorktrees")
    package static let openTabs = Capability(rawValue: "openTabs")
    package static let workspaceSetups = Capability(rawValue: "workspaceSetups")
    /// The host sends notifications to paired devices, once they say of what (`push.settings`).
    package static let push = Capability(rawValue: "push")
    package static let terminalTail = Capability(rawValue: "terminalTail")
    package static let firstFiles = Capability(rawValue: "firstFiles")
    package static let modelOfChat = Capability(rawValue: "modelOfChat")
    package static let queueSend = Capability(rawValue: "queueSend")
}

/// Wall-clock time on the wire: whole milliseconds since 1970, the same on every platform.
package struct Timestamp: RawRepresentable, Codable, Hashable, Comparable, Sendable {
    package let rawValue: Int64

    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// The time of `date`, to the millisecond; the first or last there is for one past them.
    package init(_ date: Date) {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        rawValue = Int64(exactly: milliseconds) ?? (milliseconds < 0 ? .min : .max)
    }

    /// The time as a `Date`.
    package var date: Date { Date(timeIntervalSince1970: Double(rawValue) / 1000) }

    package static func < (lhs: Timestamp, rhs: Timestamp) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What a client is; a kind this build does not know still decodes.
package struct ClientKind: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package static let mac = ClientKind(rawValue: "mac")
    package static let ios = ClientKind(rawValue: "ios")
}

/// The client in `initialize`.
package struct ClientInfo: Codable, Hashable, Sendable {
    package var kind: ClientKind
    /// The stable id of the client installation.
    package var id: String
    /// The name the user knows the client by.
    package var name: String

    package init(kind: ClientKind, id: String, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }
}

/// The params of `host.initialize`.
package struct InitializeParams: Codable, Hashable, Sendable {
    package var protocolVersion: Int
    /// The client's build: a Mac and its hosts match it exactly.
    package var build: String
    package var client: ClientInfo
    package var capabilities: Set<Capability>
    /// The client's connection: one per ``HostClient``, kept across its reconnects, so the app and another
    /// program of the same installation are told each other's changes.
    package var connection: UUID

    package init(
        protocolVersion: Int,
        build: String,
        client: ClientInfo,
        capabilities: Set<Capability>,
        connection: UUID = UUID()
    ) {
        self.protocolVersion = protocolVersion
        self.build = build
        self.client = client
        self.capabilities = capabilities
        self.connection = connection
    }
}

/// The result of `host.initialize`.
package struct InitializeResult: Codable, Hashable, Sendable {
    package var hostId: HostID
    package var build: String
    package var protocolVersion: Int
    package var capabilities: Set<Capability>
    /// The operating system, such as `linux` or `macos`.
    package var os: String
    /// The CPU architecture, such as `x86_64` or `aarch64`.
    package var arch: String
    /// The host's wall clock when it answered, to judge the skew between machines.
    package var hostTime: Timestamp
    /// The run of the host's memory of `requestKey` results: another run has forgotten them, so a
    /// change sent to an earlier one is not sent again.
    package var runId: UUID
    /// The home folder of the host's user, which a Location starting with `~/` names there; `nil` from a host that
    /// does not tell.
    package var home: String?
    /// The login shell of the host's user, which a terminal of no program runs there; `nil` from a host that does not
    /// tell.
    package var shell: String?
    /// The folder the agents and terminals of Scratch start in on the host, which makes it as the first of them does
    /// (`agent.run`, `terminal.open`); `nil` from a host that launches no agents of its own, such as this Mac's, whose
    /// window keeps its own.
    package var scratch: String?

    package init(
        hostId: HostID,
        build: String,
        protocolVersion: Int,
        capabilities: Set<Capability>,
        os: String,
        arch: String,
        hostTime: Timestamp,
        runId: UUID,
        home: String? = nil,
        shell: String? = nil,
        scratch: String? = nil
    ) {
        self.hostId = hostId
        self.build = build
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.os = os
        self.arch = arch
        self.hostTime = hostTime
        self.runId = runId
        self.home = home
        self.shell = shell
        self.scratch = scratch
    }
}

/// How a client may use a host after the handshake.
package enum Compatibility: Sendable, Hashable {
    /// Every method, with the capabilities both sides announced.
    case compatible(capabilities: Set<Capability>)
    /// Only `host.*` methods until the host is updated: a Mac matches its hosts' build exactly.
    case hostUpdateNeeded
    /// Only `host.*` methods: the protocol versions differ, so nothing else can be read.
    case protocolMismatch

    /// Judges the answer to a client's `initialize`.
    ///
    /// - Parameters:
    ///   - result: The host's answer.
    ///   - params: What the client sent.
    ///   - requiresExactBuild: Whether the client needs the host's build to be its own, as a Mac
    ///     does; a client updated on its own schedule, as iOS is, goes by version and capabilities.
    /// - Returns: The compatibility.
    package static func judge(
        _ result: InitializeResult,
        for params: InitializeParams,
        requiresExactBuild: Bool
    ) -> Compatibility {
        if requiresExactBuild, result.build != params.build { return .hostUpdateNeeded }
        if result.protocolVersion != params.protocolVersion { return .protocolMismatch }
        return .compatible(capabilities: result.capabilities.intersection(params.capabilities))
    }

    /// Whether a method of `group` may be called.
    package func allows(group: Substring) -> Bool {
        if case .compatible = self { return true }
        return group == "host"
    }
}
