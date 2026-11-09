/// Whether a host keeps its machine from sleeping on its own, and why: the `machine` topic's `awake` event and the
/// answer of `power.*`.
///
/// Only the work of the host's own machine counts: a server's agents never keep a Mac awake.
package struct AwakeStatus: Codable, Hashable, Sendable {
    /// The user's setting: keep the machine awake while its agents and automations work.
    package var enabled: Bool
    /// True when the machine can be kept awake: a Mac can, a server has no sleep to hold off.
    package var canHold: Bool
    /// True while the host keeps the machine awake, for a moment after the work too.
    package var holding: Bool
    /// The machine's agents at work, their background work too.
    package var agents: Int
    /// The machine's automation runs under way.
    package var runs: Int

    package init(enabled: Bool, canHold: Bool, holding: Bool, agents: Int, runs: Int) {
        self.enabled = enabled
        self.canHold = canHold
        self.holding = holding
        self.agents = agents
        self.runs = runs
    }

    /// The `machine` topic's key of the status.
    package static let eventKey = "awake"
}

/// A call of the `power.*` group: keeping the host's machine awake.
///
/// The method is `power.<name>`; its params are the call itself.
package enum PowerCall: Codable, Hashable, Sendable {
    /// The host's ``AwakeStatus``.
    case status
    /// Turns the user's setting on or off; answers with the ``AwakeStatus`` after it.
    case keepAwake(enabled: Bool)

    /// The method's name.
    package var method: String {
        switch self {
        case .status: "power.status"
        case .keepAwake: "power.keepAwake"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .status: false
        case .keepAwake: true
        }
    }
}

extension PowerCall: NamedCall {}

/// Keeping one machine awake, through `power.*`.
package struct HostPower: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// Whether the host keeps its machine awake, and why.
    package func status() async throws(HostError) -> AwakeStatus {
        try await call(.status)
    }

    /// Turns keeping the machine awake while it works on or off.
    ///
    /// - Returns: The status after it.
    package func keepAwake(_ enabled: Bool) async throws(HostError) -> AwakeStatus {
        try await call(.keepAwake(enabled: enabled))
    }

    private func call(_ call: PowerCall) async throws(HostError) -> AwakeStatus {
        try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }
}
