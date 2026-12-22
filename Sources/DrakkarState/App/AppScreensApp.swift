import DrakkarModel
import Foundation

@MainActor
package protocol AppScreensApp: QuitApp {
    var connectionsPageRequests: any ConnectionsPageRequests { get }
    var automationsPageRequests: any AutomationsPageRequests { get }
}

extension AppStore: AppScreensApp {
    package var connectionsPageRequests: any ConnectionsPageRequests { connections }
    package var automationsPageRequests: any AutomationsPageRequests { automations }
}

@MainActor
package protocol ConnectionsPageRequests: AnyObject {
    var isPageToShow: Bool { get }
    var connectionToShow: String? { get }
    func entry(named name: String) -> ConnectionEntry?
    func pageShown()
}

extension ConnectionsStore: ConnectionsPageRequests {}

@MainActor
package protocol AutomationsPageRequests: AnyObject {
    var automationToShow: AutomationShowRequest? { get }
    func showHandled()
}

extension AutomationsStore: AutomationsPageRequests {}
