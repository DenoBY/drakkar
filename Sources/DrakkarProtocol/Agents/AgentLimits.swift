import DrakkarModel

package struct AgentLimits: Codable, Hashable, Sendable {
    package var agent: AgentKind
    package var fiveHour: AgentUsage.Limit?
    package var week: AgentUsage.Limit?

    package init(agent: AgentKind, fiveHour: AgentUsage.Limit?, week: AgentUsage.Limit?) {
        self.agent = agent
        self.fiveHour = fiveHour
        self.week = week
    }

    package static func list(from payload: JSONValue) -> [AgentLimits] {
        ((try? payload.decode([Lossy<AgentLimits>].self)) ?? []).compactMap(\.value)
    }
}
