import DrakkarModel
import Foundation

@MainActor
package protocol WindowCoordinatorApp: InboxOpeningApp {
    var hostTerminals: any HostLogTerminals { get }
    var projectWindows: [WindowModel] { get }
    var agentPrograms: AgentPrograms { get }
    func openChosenFolder(_ folder: URL, in window: WindowModel?) async
}

extension AppStore: WindowCoordinatorApp {
    package var projectWindows: [WindowModel] { appWindows.windows }
    package func openChosenFolder(_ folder: URL, in window: WindowModel?) async { await open(folder, in: window) }
}
