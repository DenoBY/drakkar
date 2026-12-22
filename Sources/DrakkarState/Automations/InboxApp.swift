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
    var placeStores: [ProjectStore] { get }
    var windowsOfInbox: any InboxWindows { get }
    var automationsOfInbox: any InboxAutomations { get }
    var connectionsOfInbox: any InboxConnections { get }
    var backlogsOfInbox: any InboxBacklogs { get }
    func placeStore(at path: String, on host: HostID) -> ProjectStore?
    func open(_ folder: URL, in window: WindowModel?, focus: Bool) async -> ProjectStore?
    func folderExists(_ url: URL) async -> Bool
    func canShowInbox() async -> Bool
    func reloadAutomations(on host: HostID?) async
    func isFinishingByUser(_ workspaceKey: String, inProjectAt root: URL) -> Bool
    func closeInboxScreens()
    func tabs(of project: ProjectStore) -> any InboxProjectTabs
    func screen(of project: ProjectStore) -> any InboxProjectScreen
}

extension AppStore: InboxApp {
    var windowsOfInbox: any InboxWindows { appWindows }
    var automationsOfInbox: any InboxAutomations { automations }
    var connectionsOfInbox: any InboxConnections { connections }
    var backlogsOfInbox: any InboxBacklogs { backlogs }

    func isFinishingByUser(_ workspaceKey: String, inProjectAt root: URL) -> Bool {
        appWindows.stores(at: root).contains { $0.removals.finishingByUser.contains(workspaceKey) }
    }

    func closeInboxScreens() {
        for project in appWindows.projects { project.viewState.closeInbox() }
    }

    func tabs(of project: ProjectStore) -> any InboxProjectTabs { project.tabState }
    func screen(of project: ProjectStore) -> any InboxProjectScreen { project.viewState }
}

@MainActor
protocol InboxProjectTabs: AnyObject {
    var waitsForSavedTabs: Bool { get }
    func untilOpened() async
    func tab(for workspace: WorkspaceModel) -> TabModel?
    func activate(_ tab: TabModel)
    func removePane(_ pane: PaneModel, from tab: TabModel)
    func close(_ tab: TabModel, answer: CloseAnswer)
    func keepsRetiredPane(_ id: UUID) -> Bool
}

extension ProjectTabs: InboxProjectTabs {}

@MainActor
protocol InboxProjectScreen: AnyObject {
    var mode: WorkMode { get set }
    func show(_ mode: WorkMode)
    func showSession(_ id: String)
}

extension ProjectViewState: InboxProjectScreen {}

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
protocol InboxServerAgents: AnyObject {
    func launchInboxServerAgent(in pane: PaneModel, item: UUID, session: String, on host: HostID, client: HostClient)
    func placeServerAgents()
}

extension ServerAgents: InboxServerAgents {}
