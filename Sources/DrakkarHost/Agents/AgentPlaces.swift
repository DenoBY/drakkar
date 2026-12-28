import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace of each agent pane of the host's machine, as its clients placed it: from the agent's start, the
/// open of its terminal or `agent.place`, until `agent.forget`.
///
/// It is the host's answer to which workspace an agent works in: a hook's `cwd` is only where the agent stands, and
/// the agent may leave its folder.
final class AgentPlaces: Sendable {
    private let placements = Mutex<[String: AgentPlacement]>([:])
    /// Forgotten ones, the last at the end: their processes may still tell of them.
    private let closed = Mutex<[String]>([])

    /// How many panes it keeps: a client that dies without forgetting its panes would otherwise grow it for ever.
    static let limit = 1024

    /// Keeps `placement`, replacing the pane's earlier one.
    func place(_ placement: AgentPlacement) {
        closed.withLock { $0.removeAll { $0 == placement.agentID } }
        placements.withLock { placements in
            if placements[placement.agentID] == nil, placements.count >= Self.limit,
                let any = placements.keys.first
            {
                placements[any] = nil
            }
            placements[placement.agentID] = placement
        }
    }

    /// Forgets the pane `agentID`.
    func forget(_ agentID: String) {
        _ = placements.withLock { $0.removeValue(forKey: agentID) }
        closed.withLock { closed in
            closed.removeAll { $0 == agentID }
            closed.append(agentID)
            if closed.count > Self.limit { closed.removeFirst() }
        }
    }

    func isClosed(_ agentID: String) -> Bool {
        closed.withLock { $0.contains(agentID) }
    }

    /// Whether the pane `agentID` is placed, in a workspace or in none.
    func isPlaced(_ agentID: String) -> Bool {
        placements.withLock { $0[agentID] != nil }
    }

    /// The workspace of each pane placed in one, by pane.
    func all() -> [String: AgentWorkspace] {
        placements.withLock { $0.compactMapValues(\.workspace) }
    }

    /// The workspace of the pane `agentID`, `nil` for one placed in none or not placed.
    func workspace(of agentID: String) -> AgentWorkspace? {
        placements.withLock { $0[agentID]?.workspace }
    }

    func inboxItem(of agentID: String) -> UUID? {
        placements.withLock { $0[agentID]?.inboxItem }
    }

    /// Several when two clients go on with it, or one left without a word.
    func agents(ofInboxItem id: UUID) -> [String] {
        placements.withLock { $0.values.filter { $0.inboxItem == id }.map(\.agentID) }
    }
}
