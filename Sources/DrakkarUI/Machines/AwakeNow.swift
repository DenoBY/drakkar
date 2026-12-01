import Foundation

/// Why this Mac is kept awake now or not, as its host's `AwakeStatus` tells it, with the servers' agents beside:
/// the line `Now: …` under Keep this Mac awake in Settings › General.
package struct AwakeNow: Hashable, Sendable {
    /// What closing the lid does, as the power manager tells it.
    package enum Lid: Hashable, Sendable {
        /// Closing the lid sleeps the Mac anyway.
        case sleeps
        /// A display and power are connected: the Mac stays awake with the lid closed too.
        case staysAwake
        /// The Mac has no lid, as a Mac mini.
        case noLid
        /// The Mac did not tell.
        case unknown

        /// The lid as the power manager's root domain tells it.
        ///
        /// - Parameters:
        ///   - clamshell: Its `AppleClamshellState`, which only a Mac with a lid has; `nil` when it is not there.
        ///   - causesSleep: Its `AppleClamshellCausesSleep`, false while a display and power are connected; `nil` when
        ///     it is not there.
        package init(clamshell: Bool?, causesSleep: Bool?) {
            switch (clamshell, causesSleep) {
            case (nil, _): self = .noLid
            case (_, true?): self = .sleeps
            case (_, false?): self = .staysAwake
            case (_, nil): self = .unknown
            }
        }
    }

    /// The host keeps the Mac awake, for a moment after the work too.
    package var holding: Bool
    /// This Mac's agents at work, their background work too.
    package var agents: Int
    /// This Mac's automation runs under way.
    package var runs: Int
    /// The servers' working agents, by machine: they never need this Mac awake.
    package var serverAgents: [(machine: String, agents: Int)]
    package var lid: Lid

    package init(
        holding: Bool,
        agents: Int,
        runs: Int = 0,
        serverAgents: [(machine: String, agents: Int)] = [],
        lid: Lid = .unknown
    ) {
        self.holding = holding
        self.agents = agents
        self.runs = runs
        self.serverAgents = serverAgents
        self.lid = lid
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.holding == rhs.holding && lhs.agents == rhs.agents && lhs.runs == rhs.runs && lhs.lid == rhs.lid
            && lhs.serverAgents.map(\.machine) == rhs.serverAgents.map(\.machine)
            && lhs.serverAgents.map(\.agents) == rhs.serverAgents.map(\.agents)
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(holding)
        hasher.combine(agents)
        hasher.combine(runs)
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
    package var isKeeping: Bool { holding && agents + runs > 0 }

    /// The line under the switch: why the Mac is kept awake now, or that nothing here needs it.
    package var line: String {
        if isKeeping {
            var parts: [String] = []
            if agents > 0 { parts.append(Self.count(agents, "agent") + " working") }
            if runs > 0 { parts.append(Self.count(runs, "automation run") + " going") }
            return "Now: keeping this Mac awake — \(parts.joined(separator: " and ")) here."
        }
        let elsewhere = serverAgents.filter { $0.agents > 0 }
        guard !elsewhere.isEmpty else { return "Now: nothing works on this Mac." }
        let total = elsewhere.reduce(0) { $0 + $1.agents }
        let machines = elsewhere.map(\.machine).joined(separator: ", ")
        return "Now: nothing works on this Mac. \(Self.count(total, "agent")) work\(total == 1 ? "s" : "") on "
            + "\(machines); \(total == 1 ? "it doesn't" : "they don't") need this Mac awake."
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }
}
