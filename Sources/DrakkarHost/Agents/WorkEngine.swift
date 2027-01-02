import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol WorkEngine: AreaEngine {
    var work: EngineWork { get }
    nonisolated var adapters: HostAgentAdapters { get }
    nonisolated var places: AgentPlaces { get }
    nonisolated var lists: WorkspaceLists { get }
    nonisolated var editScopes: EditScopes { get }
    nonisolated var hookOrder: HookOrder { get }

    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String)
    nonisolated func queueWork(_ told: ToldWork)
    nonisolated func waitForQueued() async

    var openTurns: [String: AgentTurn] { get }
    var turnEntries: [String: AgentTurns.Entry] { get }
    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func turnNow() -> Date
    func wakeGrace(of kind: AgentKind) -> Duration
    func followedAgent(of agentID: String) -> AgentKind
    func sessionAddress(among agentIDs: [String], from sender: String) -> AgentSessionAddress?
    func takeFound(_ fact: AgentTurnFact, of agentID: String)

    var waitingStarts: [String: WaitingChild] { get }
    func flowRules(ofProject project: URL, agent: AgentKind) async -> String?
}

extension HostEngine: WorkEngine {
    nonisolated var hookOrder: HookOrder { hooks.order }

    var openTurns: [String: AgentTurn] { turns.open }

    var turnEntries: [String: AgentTurns.Entry] { turns.entries }

    func turnEntry(of agentID: String) -> AgentTurns.Entry? { turns[agentID] }

    func turnNow() -> Date { turns.timings.now() }

    func turnInstant() -> ContinuousClock.Instant { turns.timings.instant() }

    func wakeGrace(of kind: AgentKind) -> Duration { turns.wakeGrace(of: kind) }

    func followedAgent(of agentID: String) -> AgentKind { turns.kind(of: agentID) }

    func sessionAddress(among agentIDs: [String], from sender: String) -> AgentSessionAddress? {
        turns.sessionAddress(among: agentIDs, from: sender)
    }

    func takeFound(_ fact: AgentTurnFact, of agentID: String) {
        turns.take(fact, of: agentID, origin: nil, on: self)
    }

    var waitingStarts: [String: WaitingChild] { creations.starts.waiting }

    func flowRules(ofProject project: URL, agent: AgentKind) async -> String? {
        await flows.rules(ofProject: project, agent: agent, on: self)
    }
}
