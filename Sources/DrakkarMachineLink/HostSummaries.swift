import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

extension AwakeNow {
    /// The line under Keep this Mac awake from this Mac's host and the servers' working agents.
    ///
    /// - Parameters:
    ///   - status: This Mac's `AwakeStatus`.
    ///   - serverAgents: The servers' working agents, by machine.
    ///   - lid: What closing the lid does on this Mac.
    package init(
        _ status: AwakeStatus,
        serverAgents: [(machine: String, agents: Int)] = [],
        lid: Lid = .unknown
    ) {
        self.init(
            holding: status.holding,
            agents: status.agents,
            runs: status.runs,
            serverAgents: serverAgents,
            lid: lid
        )
    }
}

extension AwaySummary {
    /// What the servers did while this Mac was away, as one row of the bell and one notice; `nil` when nothing
    /// happened.
    ///
    /// - Parameters:
    ///   - summaries: Each server's summary of the notices since this Mac last saw it.
    ///   - since: When this Mac went away.
    ///   - now: The moment of the reading.
    ///   - calendar: How moments read.
    package init?(
        _ summaries: [(machine: String, summary: NoticeSummary)],
        since: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let happened = summaries.filter { $0.summary.events > 0 }
        guard !happened.isEmpty else { return nil }
        self.init(
            since: MachineTime.words(since, now: now, calendar: calendar),
            events: happened.reduce(0) { $0 + $1.summary.events },
            waiting: happened.reduce(0) { $0 + $1.summary.waiting },
            machines: happened.map(\.machine)
        )
    }
}
