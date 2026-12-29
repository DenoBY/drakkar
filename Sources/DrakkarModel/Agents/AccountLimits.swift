#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Every pane of an agent runs on one account of it; the window and the host must tell the same time a limit starts over.
package struct AccountLimits: Sendable, Hashable {
    private var reported: [AgentKind: AgentUsage] = [:]

    package init() {}

    package subscript(agent: AgentKind) -> AgentUsage? { reported[agent] }

    package var agents: [AgentKind] { AgentKind.agents.filter { reported[$0] != nil } }

    package mutating func note(_ report: AgentUsage, by agent: AgentKind, now: Date) {
        guard report.hasLimits else { return }
        reported[agent] = (reported[agent] ?? AgentUsage()).limits(updatedBy: report, now: now)
    }

    package func limitReset(of agent: AgentKind, reporting own: AgentUsage?, at moment: Date) -> Date? {
        let usage = own.flatMap { $0.hasLimits ? $0 : nil } ?? reported[agent]
        return usage?.limitReset(now: moment)
    }
}
