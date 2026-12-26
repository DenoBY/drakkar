import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol FlowToolsEngine: AreaEngine {
    nonisolated var adapters: HostAgentAdapters { get }
    var preferences: PreferencesStore { get }

    func toolPlace(of agentID: String) -> AgentWorkspace?
    func agentKind(ofPane agentID: String) -> AgentKind?
    var flowsCopy: FlowsCopy? { get }
    var flowChangesForMac: [FlowProposalChange] { get }
    var foldTitle: @Sendable (String) -> String { get }
    @discardableResult
    func propose(_ change: FlowProposalChange, by agent: AgentKind, agentID: String?) -> FlowProposal
}

extension HostEngine: FlowToolsEngine {
    var flowsCopy: FlowsCopy? { flows.copy }
    var flowChangesForMac: [FlowProposalChange] { flows.changesForMac }

    var foldTitle: @Sendable (String) -> String { flows.fold }
}

protocol ConnectionToolsEngine: AreaEngine {
    nonisolated var connectionsBook: (any ConnectionsBook)? { get }
    nonisolated var connectionEdits: (any ConnectionsBookEdits)? { get }
    nonisolated var machine: AutomationToolMachine { get }

    func toolPlace(of agentID: String) -> AgentWorkspace?
    func agentKind(ofPane agentID: String) -> AgentKind?
    var foldTitle: @Sendable (String) -> String { get }
    func automationsNow() -> Date

    func tellConnectionCalls()
    func tellConnectionsChanged(_ change: ConnectionBookChange)
    func freeingDeletedNames() -> ConnectionNamesFreeing
    @discardableResult
    func deleteConnection(
        _ name: String,
        by author: AgentChangeAuthor?,
        origin: String?,
        answering shown: ShownConnectionRequest?,
        stillAsked: () throws(ConnectionsBookError) -> Void
    ) async throws(ConnectionsBookError) -> Date
}

extension HostEngine: ConnectionToolsEngine {
    func automationsNow() -> Date { tools.automations.parts?.now() ?? Date() }

    func tellConnectionCalls() { connections.tellCalls(on: self) }

    func tellConnectionsChanged(_ change: ConnectionBookChange) {
        connections.tellChanged(change, on: self)
    }

    func freeingDeletedNames() -> ConnectionNamesFreeing { connections.freeingDeletedNames(on: self) }

    @discardableResult
    func deleteConnection(
        _ name: String,
        by author: AgentChangeAuthor?,
        origin: String?,
        answering shown: ShownConnectionRequest?,
        stillAsked: () throws(ConnectionsBookError) -> Void
    ) async throws(ConnectionsBookError) -> Date {
        try await connections.delete(
            name,
            by: author,
            origin: origin,
            answering: shown,
            stillAsked: stillAsked,
            on: self
        )
    }
}

protocol BacklogToolsEngine: AreaEngine {
    func publish(_ body: HostEventBody, key: String)
    func toolPlace(of agentID: String) -> AgentWorkspace?
    func sessionID(ofPane agentID: String) -> String?
}

extension HostEngine: BacklogToolsEngine {}

protocol AutomationToolsEngine: AreaEngine {
    nonisolated var adapters: HostAgentAdapters { get }
    func publish(_ body: HostEventBody, key: String)
    func toolPlace(of agentID: String) -> AgentWorkspace?
    func agentKind(ofPane agentID: String) -> AgentKind?
}

extension HostEngine: AutomationToolsEngine {}
