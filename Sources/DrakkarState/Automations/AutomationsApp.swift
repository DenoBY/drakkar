import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

@MainActor
protocol AutomationNoticesApp: AnyObject {
    var noticeCenter: NoticeCenter { get }
    var settingsOrAppNoticeWindow: NoticeWindow? { get }
}

extension AppStore: AutomationNoticesApp {
    var settingsOrAppNoticeWindow: NoticeWindow? {
        appWindows.isSettingsInFront ? .settings : appNoticeWindow
    }
}

@MainActor
protocol AutomationsApp: AutomationNoticesApp, MachineCachesApp, AgentRequestOriginApp, MachineAgents {
    var inboxOfAutomations: any AutomationsInbox { get }
    var connectionsOfAutomations: any AutomationsConnections { get }
    var services: StoreServices { get }
    var settings: Settings { get }
}

extension AppStore: AutomationsApp {
    var inboxOfAutomations: any AutomationsInbox { inbox }
    var connectionsOfAutomations: any AutomationsConnections { connections }
}

@MainActor
protocol AutomationsInbox: AnyObject {
    func noteAutomationsChanged()
    func noteRunsChanged()
    func projectName(atPath path: String) -> String
    func tick() async
    func writesEnded() async
}

extension InboxStore: AutomationsInbox {}

@MainActor
protocol AutomationsConnections: AnyObject {
    var snapshot: ConnectionsSnapshot { get }
    func stopReason(of automation: Automation) -> String?
    func missingConnections(of automation: Automation) -> [String]
}

extension ConnectionsStore: AutomationsConnections {}
