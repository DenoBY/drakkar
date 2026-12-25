package struct AgentSeat: Sendable, Hashable, Codable {
    package var pane: String
    package var session: String?

    package init(pane: String, session: String? = nil) {
        self.pane = pane
        self.session = session
    }
}

package struct OpenAgent: Sendable, Hashable {
    package var seat: AgentSeat
    package var hasExited: Bool

    package init(pane: String, session: String?, hasExited: Bool = false) {
        seat = AgentSeat(pane: pane, session: session)
        self.hasExited = hasExited
    }
}

/// The conversation that asked for a child workspace or a subagent's copy: no `/clear`, fork or `/resume` changes it,
/// only who stands in for it.
package struct AgentRequester: Sendable, Hashable {
    package var pane: String?
    package var session: String?
    package var standIn: AgentSeat?

    package init(pane: String? = nil, session: String? = nil, standIn: AgentSeat? = nil) {
        self.pane = pane
        self.session = session
        self.standIn = standIn
    }

    /// The pane of the conversation that asked, wherever it is open; else of its stand-in; else `nil`, and what is for
    /// it waits.
    package func holder(among open: [OpenAgent]) -> String? {
        holder(among: open.filter { !$0.hasExited }.map(\.seat)) ?? holder(among: open.map(\.seat))
    }

    private func holder(among open: [AgentSeat]) -> String? {
        if let creator = Self.pane(on: session, preferring: pane, among: open) { return creator }
        let successor = standIn?.pane ?? pane
        return Self.pane(on: standIn?.session, preferring: successor, among: open)
            ?? open.first { $0.pane == successor }?.pane
    }

    private static func pane(on session: String?, preferring noted: String?, among open: [AgentSeat]) -> String? {
        guard let session else { return nil }
        let panes = open.filter { $0.session == session }.map(\.pane)
        return panes.first { $0 == noted } ?? panes.min()
    }

    package func following(
        pane: String,
        from old: String,
        to session: String,
        among open: [OpenAgent]
    ) -> AgentRequester {
        var moved = self
        if session == self.session {
            moved.standIn = nil
            return moved
        }
        let before = open.filter { $0.seat.pane != pane } + [OpenAgent(pane: pane, session: old)]
        if holder(among: before) == pane { moved.standIn = AgentSeat(pane: pane, session: session) }
        return moved
    }
}
