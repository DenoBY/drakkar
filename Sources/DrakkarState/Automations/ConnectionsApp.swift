import DrakkarModel
import Foundation

@MainActor
protocol ConnectionsApp: AutomationNoticesApp, KnownProjectsApp, AgentRequestOriginApp {
    var machines: MachineStore { get }
    var windowsApp: any ProjectWindowsApp { get }
    var connectionsSync: ConnectionsSyncRunner? { get }
    var automationsOfConnections: any ConnectionsAutomations { get }
}

extension AppStore: ConnectionsApp {
    var automationsOfConnections: any ConnectionsAutomations { automations }
}

@MainActor
protocol ConnectionsAutomations: AnyObject {
    var isLoaded: Bool { get }
    var entries: [AutomationEntry] { get }
    var ownEntries: [AutomationEntry] { get }
    @discardableResult
    func edit(
        _ slug: String,
        shown: String?,
        edits: [AutomationFolderEdit]
    ) async throws(AutomationActionError) -> AutomationEntry
    func followRenames(_ renames: [ConnectionRename], inRequestOf slug: String) async throws(AutomationActionError)
}

extension AutomationsStore: ConnectionsAutomations {}

@MainActor
protocol ServerConnectionCallsApp: AnyObject {
    var machines: MachineStore { get }
    var connections: ConnectionsStore { get }
}

extension AppStore: ServerConnectionCallsApp {}
