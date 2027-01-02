import DrakkarModel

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
    /// The machine's agents that wait for an answer a paired device may give, not counted in ``agents``; `nil` when none
    /// does.
    package var waiting: Int?
    /// What closing the machine's lid does; `nil` for a machine that does not tell, as a server.
    package var lid: MachineLid?
    /// What powers the machine; `nil` for a machine that does not tell, as a server.
    package var power: MachinePower?
    /// The user's setting: keep the machine awake on battery too; `nil` for a machine without a battery.
    package var onBattery: Bool?

    package init(
        enabled: Bool,
        canHold: Bool,
        holding: Bool,
        agents: Int,
        runs: Int,
        waiting: Int? = nil,
        lid: MachineLid? = nil,
        power: MachinePower? = nil,
        onBattery: Bool? = nil
    ) {
        self.enabled = enabled
        self.canHold = canHold
        self.holding = holding
        self.agents = agents
        self.runs = runs
        self.waiting = waiting
        self.lid = lid
        self.power = power
        self.onBattery = onBattery
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        canHold = try container.decode(Bool.self, forKey: .canHold)
        holding = try container.decode(Bool.self, forKey: .holding)
        agents = try container.decode(Int.self, forKey: .agents)
        runs = try container.decode(Int.self, forKey: .runs)
        waiting = try container.decodeIfPresent(Int.self, forKey: .waiting)
        lid = try container.decodeIfPresent(Lossy<MachineLid>.self, forKey: .lid)?.value
        power = try container.decodeIfPresent(Lossy<MachinePower>.self, forKey: .power)?.value
        onBattery = try container.decodeIfPresent(Bool.self, forKey: .onBattery)
    }

    /// The `machine` topic's key of the status.
    package static let eventKey = "awake"
}

/// What closing a machine's lid does, as its power manager tells: keeping the machine awake holds off only its own
/// sleep, not the lid's.
package enum MachineLid: String, Codable, Hashable, Sendable {
    /// Closing the lid sleeps the machine.
    case sleeps
    /// A display and power are connected: the machine stays awake with its lid closed too.
    case staysAwake
    /// The machine has no lid, as a Mac mini.
    case noLid
}

package enum MachinePower: String, Codable, Hashable, Sendable {
    /// It has a battery and runs from the mains.
    case mains
    case battery
    /// The machine has no battery of its own, as a Mac mini, behind a UPS too.
    case noBattery

    package var hasBattery: Bool { self != .noBattery }
}

/// A call of the `power.*` group: keeping the host's machine awake.
///
/// The method is `power.<name>`; its params are the call itself.
package enum PowerCall: Codable, Hashable, Sendable {
    /// The host's ``AwakeStatus``.
    case status
    /// Turns the user's setting on or off, `onBattery` for the machine's battery too, `nil` to leave that as it is;
    /// answers with the ``AwakeStatus`` after it.
    case keepAwake(enabled: Bool, onBattery: Bool? = nil)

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
    package func keepAwake(_ setting: KeepAwake) async throws(HostError) -> AwakeStatus {
        try await call(.keepAwake(enabled: setting.enabled, onBattery: setting.onBattery))
    }

    /// The host's ``AwakeStatus`` each time it changes, the current one first and again whenever the following
    /// starts over; followed until the caller stops.
    ///
    /// - Parameter retryDelay: How long to wait before asking again for a subscription the host failed.
    /// - Returns: The statuses, in the host's order.
    package func statuses(retryDelay: Duration = .seconds(1)) -> AsyncStream<AwakeStatus> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.machine], afterLag: .fromSnapshots, retryDelay: retryDelay) {
                    if let status = Self.status(in: delivery) { continuation.yield(status) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The status `delivery` tells, `nil` for one that tells none.
    private static func status(in delivery: EventDelivery) -> AwakeStatus? {
        switch delivery {
        case .snapshot(_, let snapshots):
            guard case .object(let fields)? = snapshots.first(where: { $0.topic == .machine })?.payload else {
                return nil
            }
            return try? fields[AwakeStatus.eventKey]?.decode(AwakeStatus.self)
        case .event(let event):
            guard event.key == AwakeStatus.eventKey, case .awake(let status) = event.body else { return nil }
            return status
        }
    }

    private func call(_ call: PowerCall) async throws(HostError) -> AwakeStatus {
        try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }
}
