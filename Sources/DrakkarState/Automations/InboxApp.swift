import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol InboxApp: NoticePostingApp, KnownProjectsApp, MachineCachesApp, ProjectPurgesApp {
    var settings: Settings { get }
    var services: StoreServices { get }
    var trash: TrashKeeper { get }
    var placesOfInbox: [any InboxProject] { get }
    var windowsOfInbox: any InboxWindows { get }
    var automationsOfInbox: any InboxAutomations { get }
    var connectionsOfInbox: any InboxConnections { get }
    var backlogsOfInbox: any InboxBacklogs { get }
    func placeOfInbox(at path: String, on host: HostID) -> (any InboxProject)?
    func openForInbox(_ folder: URL) async -> (any InboxProject)?
    func folderExists(_ url: URL) async -> Bool
    func canShowInbox() async -> Bool
    func reloadAutomations(on host: HostID?) async
    func isFinishingByUser(_ workspaceKey: String, inProjectAt root: URL) -> Bool
    func closeInboxScreens()
}

extension AppStore: InboxApp {
    var placesOfInbox: [any InboxProject] { placeStores }
    var windowsOfInbox: any InboxWindows { appWindows }
    var automationsOfInbox: any InboxAutomations { automations }
    var connectionsOfInbox: any InboxConnections { connections }
    var backlogsOfInbox: any InboxBacklogs { backlogs }

    func placeOfInbox(at path: String, on host: HostID) -> (any InboxProject)? { placeStore(at: path, on: host) }

    func openForInbox(_ folder: URL) async -> (any InboxProject)? {
        await open(folder, in: nil, focus: false)
    }

    func isFinishingByUser(_ workspaceKey: String, inProjectAt root: URL) -> Bool {
        appWindows.stores(at: root).contains { $0.removals.finishingByUser.contains(workspaceKey) }
    }

    func closeInboxScreens() {
        for project in appWindows.projects { project.viewState.closeInbox() }
    }
}

@MainActor
protocol InboxPanesApp: NoticePostingApp {
    var settings: Settings { get }
    var machines: MachineStore { get }
    var inbox: InboxStore { get }
    var agentRunsApp: any ProjectAgentRunsApp { get }
    var windowsOfInbox: any InboxWindows { get }
    var connectionsOfInbox: any InboxConnections { get }
    var serverAgentsOfInbox: any InboxServerAgents { get }
    func placeAgentsOfInbox()
}

extension AppStore: InboxPanesApp {
    var serverAgentsOfInbox: any InboxServerAgents { serverAgents }

    func placeAgentsOfInbox() { agentRuns.placeAgents() }
}

@MainActor
protocol InboxWindows: AnyObject {
    var isActive: Bool { get }
    func projectOfInbox(at root: URL) -> (any InboxProject)?
    func projectOrMemberOfInbox(at root: URL) -> (any InboxProject)?
    func storesOfInbox(at root: URL) -> [any InboxProject]
}

extension AppWindows: InboxWindows {
    func projectOfInbox(at root: URL) -> (any InboxProject)? { project(at: root) }
    func projectOrMemberOfInbox(at root: URL) -> (any InboxProject)? { projectOrMember(at: root) }
    func storesOfInbox(at root: URL) -> [any InboxProject] { stores(at: root) }
}

@MainActor
protocol InboxAutomations: AnyObject {
    var entries: [AutomationEntry] { get }
    func entry(id: UUID) -> AutomationEntry?
    func runningRuns(of id: UUID) -> [AutomationRun]
    func show(_ id: UUID, page: AutomationShowRequest.Page)
    func refresh() async
    func runNow(_ id: UUID) async throws(AutomationActionError)
}

extension AutomationsStore: InboxAutomations {}

@MainActor
protocol InboxConnections: AnyObject {
    var snapshot: ConnectionsSnapshot { get }
    func entry(named name: String) -> ConnectionEntry?
    func automationEnvironment(of automation: Automation) async -> [String: String]
}

extension ConnectionsStore: InboxConnections {}

@MainActor
protocol InboxBacklogs: AnyObject {
    func backlog(atRoot root: URL) -> BacklogStore
}

extension Backlogs: InboxBacklogs {}

@MainActor
protocol InboxServerAgents: AnyObject {
    func launchInboxServerAgent(in pane: PaneModel, item: UUID, session: String, on host: HostID, client: HostClient)
    func tellView(_ view: AgentViewParams, of pane: PaneModel, again: Bool)
    func wasIdleEnd(of pane: PaneModel) async -> Bool
}

extension ServerAgents: InboxServerAgents {}
