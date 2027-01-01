import DrakkarProtocol

struct AgentViews {
    private var sights: [String: Set<String>] = [:]
    private var unsent: Set<String> = []
    private var typed: Set<String> = []

    /// How many panes it keeps: a client that dies without forgetting its panes would otherwise grow it for ever.
    static let limit = 1024

    func isInSight(_ agentID: String) -> Bool { sights[agentID] != nil }

    func hasUnsentText(_ agentID: String) -> Bool { unsent.contains(agentID) || hasTypedText(agentID) }

    func hasTypedText(_ agentID: String) -> Bool { typed.contains(agentID) }

    mutating func take(_ view: AgentViewParams, from origin: String) {
        let agentID = view.agentID
        if view.isInSight, sights[agentID] != nil || sights.count < Self.limit {
            sights[agentID, default: []].insert(origin)
        } else {
            leave(agentID, origin)
        }
        if !view.hasUnsentText {
            unsent.remove(agentID)
        } else if unsent.count < Self.limit {
            unsent.insert(agentID)
        }
    }

    mutating func textTyped(_ agentID: String) {
        if typed.count < Self.limit { typed.insert(agentID) }
    }

    mutating func promptSent(_ agentID: String) {
        unsent.remove(agentID)
        typed.remove(agentID)
    }

    mutating func clientGone(_ origin: String) -> [String] {
        let seen = sights.filter { $0.value.contains(origin) }.map(\.key)
        for agentID in seen { leave(agentID, origin) }
        return seen.filter { !isInSight($0) }
    }

    mutating func forget(_ agentID: String) {
        sights[agentID] = nil
        unsent.remove(agentID)
        typed.remove(agentID)
    }

    private mutating func leave(_ agentID: String, _ origin: String) {
        sights[agentID]?.remove(origin)
        if sights[agentID]?.isEmpty == true { sights[agentID] = nil }
    }
}
