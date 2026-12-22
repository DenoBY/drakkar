import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol FlowsApp: NoticePostingApp, KnownProjectsApp {
    var settings: Settings { get }
    var services: StoreServices { get }
    var machines: MachineStore { get }
    var windowsApp: any ProjectWindowsApp { get }
    var settingsOfFlows: any FlowsSettings { get }
    var preferencesOfFlows: any FlowsPreferences { get }
    func serverPlace(at root: String) -> (id: HostID, store: ProjectStore)?
    func toolCaller(ofAgent agentID: String) -> AgentToolCaller?
    func noticeWindow(for project: ProjectStore) -> NoticeWindow?
}

extension AppStore: FlowsApp {
    var settingsOfFlows: any FlowsSettings { appSettings }
    var preferencesOfFlows: any FlowsPreferences { preferences }
}

@MainActor
protocol FlowsSettings: AnyObject {
    func save(_ updated: Settings) async
}

extension AppSettings: FlowsSettings {}

@MainActor
protocol FlowsPreferences: AnyObject {
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
    func projectRoots(namingFlow slug: String) -> [URL]
    func flowChoices() -> [FlowChoice]
    func namedFlowSlugs() -> Set<String>
}

extension Preferences: FlowsPreferences {}
