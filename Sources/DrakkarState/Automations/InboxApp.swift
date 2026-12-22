import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol InboxApp: NoticePostingApp, KnownProjectsApp {
    var settings: Settings { get }
    var services: StoreServices { get }
    var machinesApp: any ProjectMachinesApp { get }
    var trash: TrashKeeper { get }
    var placeStores: [ProjectStore] { get }
    var windowsOfInbox: any InboxWindows { get }
    var automationsOfInbox: any InboxAutomations { get }
    var connectionsOfInbox: any InboxConnections { get }
    var backlogsOfInbox: any InboxBacklogs { get }
    var purgesOfInbox: any InboxProjectPurges { get }
    func placeStore(at path: String, on host: HostID) -> ProjectStore?
    func open(_ folder: URL, in window: WindowModel?, focus: Bool) async -> ProjectStore?
    func folderExists(_ url: URL) async -> Bool
    func canShowInbox() async -> Bool
    func reloadAutomations(on host: HostID?) async
}

extension AppStore: InboxApp {
    var windowsOfInbox: any InboxWindows { appWindows }
    var automationsOfInbox: any InboxAutomations { automations }
    var connectionsOfInbox: any InboxConnections { connections }
    var backlogsOfInbox: any InboxBacklogs { backlogs }
    var purgesOfInbox: any InboxProjectPurges { projectTrash }
}

@MainActor
protocol InboxPanesApp: NoticePostingApp {
    var machines: MachineStore { get }
    var inbox: InboxStore { get }
    var agentRunsApp: any ProjectAgentRunsApp { get }
    var windowsOfInbox: any InboxWindows { get }
    var connectionsOfInbox: any InboxConnections { get }
    var serverAgentsOfInbox: any InboxServerAgents { get }
}

extension AppStore: InboxPanesApp {
    var serverAgentsOfInbox: any InboxServerAgents { serverAgents }
}

@MainActor
protocol InboxWindows: AnyObject {
    var isActive: Bool { get }
    var projects: [ProjectStore] { get }
    func project(at root: URL) -> ProjectStore?
    func projectOrMember(at root: URL) -> ProjectStore?
    func stores(at root: URL) -> [ProjectStore]
    func select(_ project: ProjectStore, keepsInbox: Bool)
}

extension AppWindows: InboxWindows {}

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
protocol InboxProjectPurges: AnyObject {
    func purgeRefusal(at root: URL, on machine: HostID?) -> ServerFolderRefusal?
}

extension ProjectTrash: InboxProjectPurges {}

@MainActor
protocol InboxServerAgents: AnyObject {
    func launchInboxServerAgent(in pane: PaneModel, item: UUID, session: String, on host: HostID, client: HostClient)
    func placeServerAgents()
}

extension ServerAgents: InboxServerAgents {}
