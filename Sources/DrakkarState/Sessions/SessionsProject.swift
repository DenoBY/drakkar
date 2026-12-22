import DrakkarModel
import DrakkarServices
import Foundation

@MainActor
protocol SessionsProject: SessionsPlace {
    var notice: ProjectNotice? { get set }
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void)
    var sessionToShow: String? { get set }
    var sessionsPlaces: [any SessionsPlace] { get }
    var tabPlace: any SessionsPlace { get }
}

extension ProjectStore: SessionsProject {
    var sessionToShow: String? {
        get { viewState.sessionToShow }
        set { viewState.sessionToShow = newValue }
    }
    var sessionsPlaces: [any SessionsPlace] { placeGroup }
    var tabPlace: any SessionsPlace { tabStore }
}

@MainActor
protocol SessionsPlace: AnyObject {
    var model: ProjectModel { get }
    var place: ProjectPlace { get }
    var sessionScope: SessionScope { get }
    var workspacesFolders: [URL] { get }
    var isPlaceLive: Bool { get }
    var keptSessions: any SessionsKept { get }
    var askConversations: [AskConversation] { get }
    func place(of session: SessionSummary) -> SessionPlace
    func liveness(of sessionID: String, live: [AgentPresence]) -> SessionLiveness
    func goToTab(of liveness: SessionLiveness)
    func reopen(_ session: SessionSummary, as reopen: SessionReopen) async
    func showInProjectTab()
}

extension ProjectStore: SessionsPlace {
    var keptSessions: any SessionsKept { places }
    var askConversations: [AskConversation] { ask.conversations }

    func showInProjectTab() {
        let tab = tabStore
        if tab.shownStore !== self { tab.showPlace(self) }
    }
}

@MainActor
protocol SessionsKept: AnyObject {
    var listedSessions: [SessionSummary]? { get }
    func noteListed(_ sessions: [SessionSummary])
}

extension TabPlaces: SessionsKept {}
