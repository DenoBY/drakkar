import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol SettingsToolsEngine: ToolProjectEngine {
    var settingsTools: SettingsTools { get }
    var maker: DiskWorkspaceMaker { get }
    var runLog: WorkspaceRunFile { get }
    nonisolated var machine: AutomationToolMachine { get }

    func publish(_ body: HostEventBody, key: String)
    func subscribers(of topic: EventTopic) -> Set<String>
    func toolPlace(of agentID: String) -> AgentWorkspace?

    func mainBranch(of root: URL) async -> String
    func memberLayout(of root: URL, folder: WorktreeLayout) async throws -> WorktreeLayout
    func keepGroup(_ group: WorkspaceGroup) async

    var macSettings: MacAgentSettings? { get }
    var foldersBeingRemoved: Set<String> { get }
    var waitingStarts: [String: WaitingChild] { get }
    func isNamedByCreation(_ key: String) -> Bool

    var applyLifetime: Duration { get }
    func applying(_ apply: WorkspaceToolApply, words: ApplyWords, for window: WindowCall) -> AgentToolAnswer
    func forgetLostApply(_ apply: UUID)

    func deleteTrial(_ trial: ToolWorkspace, in project: ToolProject, agentID: String) async -> String
    func deleteTrialGroup(_ record: WorkspaceGroup, named name: String, agentID: String) async -> String
    func agentDelete(_ target: AgentDeleteTarget, _ ask: AgentDeleteAsk) async -> AgentToolAnswer
}

extension HostEngine: SettingsToolsEngine {
    var settingsTools: SettingsTools { tools.settings }

    nonisolated var machine: AutomationToolMachine { role.machine }

    func isNamedByCreation(_ key: String) -> Bool {
        creations.starts.reserved.contains(key) || creations.starts.made[key] != nil
    }

    var applyLifetime: Duration { tools.applies.lifetime }

    func forgetLostApply(_ apply: UUID) { tools.applies.forgetLost(apply) }

    func deleteTrial(_ trial: ToolWorkspace, in project: ToolProject, agentID: String) async -> String {
        await tools.workspaces.deleteTrial(trial, in: project, agentID: agentID, on: self)
    }

    func deleteTrialGroup(_ record: WorkspaceGroup, named name: String, agentID: String) async -> String {
        await tools.workspaces.deleteTrialGroup(record, named: name, agentID: agentID, on: self)
    }

    func agentDelete(_ target: AgentDeleteTarget, _ ask: AgentDeleteAsk) async -> AgentToolAnswer {
        await tools.workspaces.agentDelete(target, ask, on: self)
    }
}
