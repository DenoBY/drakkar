import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol ScratchApp: AnyObject {
    var settings: Settings { get }
    var machines: MachineStore { get }
    var isAppActive: Bool { get }
    var scratchAgentRuns: any ScratchAgentRuns { get }
    var scratchServerAgents: any ScratchServerAgents { get }
    func scheduleSave()
    func visibilityChanged()
}

extension AppStore: ScratchApp {
    var isAppActive: Bool { appWindows.isActive }
    var scratchAgentRuns: any ScratchAgentRuns { agentRuns }
    var scratchServerAgents: any ScratchServerAgents { serverAgents }
}

@MainActor
protocol ScratchAgentRuns: AnyObject {
    func launchAgent(in pane: PaneModel, start: AgentStart?)
    func agentExited(_ pane: PaneModel, code: Int32)
    func endSubagentSessions(of panes: [PaneModel])
    func agentsStopped(_ panes: [PaneModel])
    func scratchStatusChanged(of pane: PaneModel, from before: AgentStatus)
}

extension AgentRuns: ScratchAgentRuns {}

@MainActor
protocol ScratchServerAgents: AnyObject {
    func launchScratchServerAgent(in pane: PaneModel, start: AgentStart, on host: HostID, client: HostClient)
    func placeServerAgents()
}

extension ServerAgents: ScratchServerAgents {}
