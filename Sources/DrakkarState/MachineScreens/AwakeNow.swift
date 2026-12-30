import DrakkarModel
import Foundation

/// Why this Mac is kept awake now or not, as its host's `AwakeStatus` tells it, with the servers' agents beside:
/// the line `Now: …` under Keep this Mac awake in Settings › General.
package struct AwakeNow: Hashable, Sendable {
    /// What closing the lid does, as this Mac's host tells it.
    package enum Lid: Hashable, Sendable {
        /// Closing the lid sleeps the Mac anyway.
        case sleeps
        /// A display and power are connected: the Mac stays awake with the lid closed too.
        case staysAwake
        /// The Mac has no lid, as a Mac mini.
        case noLid
        /// The Mac did not tell.
        case unknown
    }

    /// The host keeps the Mac awake, for a moment after the work too.
    package var holding: Bool
    /// This Mac's agents at work, their background work too.
    package var agents: Int
    /// This Mac's automation runs under way.
    package var runs: Int
    /// This Mac's agents that wait for an answer a paired phone may give.
    package var waiting: Int
    /// The servers' working agents, by machine: they never need this Mac awake.
    package var serverAgents: [(machine: String, agents: Int)]
    package var lid: Lid
    /// The Mac has a battery: the setting On battery too is there.
    package var hasBattery: Bool
    /// The Mac runs from its battery, on which the setting lets it sleep.
    package var sleepsOnBattery: Bool

    package init(
        holding: Bool,
        agents: Int,
        runs: Int = 0,
        waiting: Int = 0,
        serverAgents: [(machine: String, agents: Int)] = [],
        lid: Lid = .unknown,
        hasBattery: Bool = false,
        sleepsOnBattery: Bool = false
    ) {
        self.holding = holding
        self.agents = agents
        self.runs = runs
        self.waiting = waiting
        self.serverAgents = serverAgents
        self.lid = lid
        self.hasBattery = hasBattery
        self.sleepsOnBattery = sleepsOnBattery
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.holding == rhs.holding && lhs.agents == rhs.agents && lhs.runs == rhs.runs
            && lhs.waiting == rhs.waiting && lhs.lid == rhs.lid
            && lhs.hasBattery == rhs.hasBattery && lhs.sleepsOnBattery == rhs.sleepsOnBattery
            && lhs.serverAgents.map(\.machine) == rhs.serverAgents.map(\.machine)
            && lhs.serverAgents.map(\.agents) == rhs.serverAgents.map(\.agents)
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(holding)
        hasher.combine(agents)
        hasher.combine(runs)
        hasher.combine(waiting)
    }

    /// The switch's hint: what counts, and what the lid does on this Mac.
    package var hint: String {
        let counts =
            "Counts agents and automation runs on this Mac; agents on servers don't need it. The display can still "
            + "turn off."
        return switch lid {
        case .sleeps: counts + " Closing the lid still puts it to sleep."
        case .staysAwake: counts + " With the lid closed it stays awake too, while a display and power are connected."
        case .noLid: counts
        case .unknown: counts + " Closing the lid puts it to sleep unless a display and power are connected."
        }
    }

    /// True while something keeps the Mac awake: the line's dot is green, else grey.
    package var isKeeping: Bool { holding && !needs.isEmpty }

    /// What on this Mac needs it awake.
    private var needs: [String] {
        var needs: [String] = []
        if agents > 0 { needs.append(plural(agents, "agent") + " working") }
        if waiting > 0 { needs.append(plural(waiting, "agent") + " waiting for you") }
        if runs > 0 { needs.append(plural(runs, "automation run") + " going") }
        return needs
    }

    /// The line under the switch: why the Mac is kept awake now, that it may sleep on battery all the same, or that
    /// nothing here needs it.
    package var line: String {
        let needs = needs
        if holding, !needs.isEmpty {
            return "Now: keeping this Mac awake — \(SharedFilesRunner.sentence(needs)) here."
        }
        if sleepsOnBattery, !needs.isEmpty {
            return "Now: on battery, this Mac may sleep — \(SharedFilesRunner.sentence(needs)) here."
        }
        let elsewhere = serverAgents.filter { $0.agents > 0 }
        guard !elsewhere.isEmpty else { return "Now: nothing works on this Mac." }
        let total = elsewhere.reduce(0) { $0 + $1.agents }
        let machines = elsewhere.map(\.machine).joined(separator: ", ")
        return "Now: nothing works on this Mac. \(plural(total, "agent")) work\(total == 1 ? "s" : "") on "
            + "\(machines); \(total == 1 ? "it doesn't" : "they don't") need this Mac awake."
    }
}
