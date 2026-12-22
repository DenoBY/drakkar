import AppKit
import DrakkarMachineLink
import DrakkarModel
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

extension MachineSheets {
    convenience init(places: PlaceSheets) {
        self.init(
            moveTargets: { [weak places] project, workspace in
                places?.moveTargets(of: workspace, in: project) ?? []
            },
            move: { [weak places] project, workspace, machine in
                places?.moveSheet(of: workspace, in: project, to: machine)
            },
            runningMove: { [weak places] path in places?.runningMove(of: path) },
            openFolder: { [weak places] machine in places?.openFolder(on: machine) }
        )
    }
}

extension MachineCard {
    static func show(_ form: MachineCardForm, app store: AppStore) -> any MachineCardShown {
        let card = MachineCard.of(form)
        // The app may have gone behind meanwhile, as ssh takes its time: then the card goes over Settings while
        // the user works there, as its notices do, else over the front window, where the user finds it on coming
        // back, rather than nowhere.
        let settings =
            store.appWindows.isSettingsInFront
            ? NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController } : nil
        let front = NSApp.orderedWindows.first { $0.isVisible && !($0 is NSPanel) }
        guard let window = NSApp.keyWindow ?? settings ?? front ?? NSApp.mainWindow else { return card }
        if NSApp.keyWindow == nil {
            let kind = window.windowController.map { "\(type(of: $0))" } ?? "\(type(of: window))"
            DrakkarLog(.machines)
                .notice("A card of the machines goes over \(kind): the app is behind")
        }
        card.show(in: window)
        return card
    }
}
