import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol RemovalsEngine: AreaEngine {
    var removals: EngineRemovals { get }
    var deleter: WorkspaceDeleter { get }
    var merger: WorkspaceMerger { get }
    nonisolated var groups: WorkspaceGroupStore { get }
    nonisolated var lists: WorkspaceLists { get }
    nonisolated var places: AgentPlaces { get }
    var preferences: PreferencesStore { get }
    var runLog: WorkspaceRunFile { get }
    var macSettings: MacAgentSettings? { get }

    func publish(_ body: HostEventBody, key: String)
    func subscribers(of topic: EventTopic) -> Set<String>
    func appliesWindowActions(_ origin: String) -> Bool
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)

    func deleteAgents() -> WorkspaceDeleter.Agents
    func mergeAgents() -> WorkspaceMerger.Agents
    func busyStatuses(in folders: Set<String>, besides: String?) -> [AgentStatus]
    func onlyIdleAgentsPlaced(in keys: Set<String>) -> Bool
    func followedAgent(of agentID: String) -> AgentKind

    var projectsBeingAdded: Set<String> { get }
    func stopWork(in folders: [URL]) async -> WorkspaceHold?
    func tellRunning(_ running: [String: WorkspaceRunning]?, by origin: String)

    func noteInBacklog(_ ended: DeleteEnded)
    func noteMergedInBacklog(of request: MergeRequest, into target: MergeTarget, commit: String?) async
    func noteMergedInBacklog(project: URL, workspace: URL, into target: MergeTarget, commit: String?) async
    func noteMergedInBacklog(of group: WorkspaceGroup, commit: String?) async
}

extension HostEngine: RemovalsEngine {
    func deleteAgents() -> WorkspaceDeleter.Agents { turns.deleteAgents(on: self) }

    func mergeAgents() -> WorkspaceMerger.Agents { turns.mergeAgents(on: self) }

    func busyStatuses(in folders: Set<String>, besides: String?) -> [AgentStatus] {
        turns.busyStatuses(in: folders, besides: besides)
    }

    func onlyIdleAgentsPlaced(in keys: Set<String>) -> Bool { turns.onlyIdleAgentsPlaced(in: keys) }

    var projectsBeingAdded: Set<String> { creations.starts.adding }

    func tellRunning(_ running: [String: WorkspaceRunning]?, by origin: String) {
        tools.settings.tellRunning(running, by: origin)
    }
}
