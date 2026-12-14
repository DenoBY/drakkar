#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent whose save made an automation or a connection wait for Allow.
///
/// It only explains the yellow block: it approves nothing, and it counts only for the version that agent saved.
package struct AgentChangeAuthor: Sendable, Hashable, Codable {
    package var agent: AgentKind
    /// Where the agent ran: its project's name, or Scratch.
    package var place: String
    package var savedAt: Date

    /// How the yellow block names Scratch, the place of its agent.
    package static let scratch = "Scratch"

    private enum CodingKeys: String, CodingKey {
        case agent, place
        case savedAt = "saved_at"
    }

    package init(agent: AgentKind, place: String, savedAt: Date) {
        self.agent = agent
        self.place = place
        self.savedAt = savedAt
    }
}
