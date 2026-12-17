import DrakkarMachineLink
import DrakkarState
import DrakkarUI

extension SettingsModel: MachineSettings {
    package func askMachineKey(of connection: String, on machine: String) {
        page = .connections
        connectionsPage.select(connection)
        connectionsPage.dialog = .machineKey(connection: connection, machine: machine)
    }

    package func automationMoved(from row: String, to slug: String) {
        if automationsPage.selection?.slug == row { automationsPage.select(slug: slug) }
    }
}

extension WindowHooks: PlaceWindows {
    package func openMachinesSettings() {
        perform(.openSettings(page: SettingsPage.machines.rawValue))
    }

    package func openPush(of project: ProjectStore, workspace: WorkspaceModel?) {
        if let workspace { perform(.pushWorkspace(project, workspace)) } else { perform(.push(project)) }
    }

    package func openHostLog(on server: String) -> Bool {
        windows?.openHostLog(on: server) ?? false
    }

    package func openHostShell(on server: String) -> Bool {
        windows?.openHostShell(on: server) ?? false
    }
}
