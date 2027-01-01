import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol InboxProject: InboxProjectWorkspaces, InboxProjectPanes, InboxProjectStarts {
    var project: Project { get }
    var inboxAgent: AgentKind { get }
    var isClosed: Bool { get }
    var services: StoreServices { get }
    var sessionScope: SessionScope { get }
    var isPlaceLive: Bool { get }
    var workspaceLayout: WorktreeLayout? { get }
    var screenOfInbox: any InboxProjectScreen { get }
    func placeOfInbox(on host: HostID) -> (any InboxProject)?
    func ownOrMemberOfInbox(at root: URL) -> (any InboxProject)?
    func selectInWindow()
}

@MainActor
protocol InboxProjectWorkspaces: AnyObject {
    var main: WorkspaceModel { get }
    var copies: [WorkspaceModel] { get }
    var repository: RepositoryState { get }
    func workspace(at path: URL) -> WorkspaceModel?
}

@MainActor
protocol InboxProjectPanes: AnyObject {
    var tabsOfInbox: any InboxProjectTabs { get }
    func tabs(for workspace: WorkspaceModel) -> [TabModel]
    func tab(of pane: PaneModel) -> TabModel?
    func pane(id: UUID?, session: String?) -> PaneModel?
}

@MainActor
protocol InboxProjectStarts: AnyObject {
    var creationsOfInbox: any InboxProjectCreations { get }
    var setupsOfInbox: any InboxProjectSetups { get }
    var isCheckingMerges: Bool { get }
}

extension ProjectStore: InboxProject {
    var inboxAgent: AgentKind {
        app?.agentChoices(for: .inbox, on: model.services.server?.id).first ?? appSettings.mainAgent(for: .inbox)
    }
    var screenOfInbox: any InboxProjectScreen { viewState }
    var tabsOfInbox: any InboxProjectTabs { tabState }
    var creationsOfInbox: any InboxProjectCreations { creations }
    var setupsOfInbox: any InboxProjectSetups { setups }
    var isCheckingMerges: Bool { removals.mergeCheckTask != nil }

    func placeOfInbox(on host: HostID) -> (any InboxProject)? { placeStore(on: host) }
    func ownOrMemberOfInbox(at root: URL) -> (any InboxProject)? { projectStore(at: root) }
    func selectInWindow() { app?.windowsApp.select(self, keepsInbox: false) }
}

@MainActor
protocol InboxProjectTabs: AnyObject {
    var waitsForSavedTabs: Bool { get }
    func untilOpened() async
    func tab(for workspace: WorkspaceModel) -> TabModel?
    func activate(_ tab: TabModel)
    func addTab(in path: URL, kind: AgentKind, start: AgentStart?, activating: Bool, model: String?) -> TabModel
    func removePane(_ pane: PaneModel, from tab: TabModel)
    func close(_ tab: TabModel, answer: CloseAnswer, canReopen: Bool)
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
protocol InboxProjectCreations: AnyObject {
    var agentTasks: [String: AgentTask] { get }
    func agentStage(of workspace: WorkspaceModel) -> ChildWorkspaceStage
    func forgetAgentStart(at path: URL)
    func newChildWorkspacesOfInbox(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        checksAgentSetting: Bool,
        observer: ChildCreationObserver?
    ) async -> [ChildWorkspaceResult]
}

extension WorkspaceCreation: InboxProjectCreations {
    func newChildWorkspacesOfInbox(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        checksAgentSetting: Bool,
        observer: ChildCreationObserver?
    ) async -> [ChildWorkspaceResult] {
        await newChildWorkspaces(
            parent: parent,
            requests: requests,
            checksAgentSetting: checksAgentSetting,
            notifies: false,
            observer: observer
        )
    }
}

@MainActor
protocol InboxProjectSetups: AnyObject {
    func runningSetup(at path: URL) -> String?
    func setupNeedsApproval() -> Bool
}

extension WorkspaceSetups: InboxProjectSetups {}
