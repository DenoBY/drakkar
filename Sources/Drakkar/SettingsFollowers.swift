import DrakkarMachineLink
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

struct SettingsFollowers {
    private let awake: SettingsAwake
    private let connectionsSync: SettingsConnectionsSync?
    private let automationMachines: SettingsAutomationMachines?

    /// Starts them; `servers` is `nil` in a run without servers, which leaves only the first.
    init(app store: AppStore, settings: SettingsModel, servers: ServerWiring?) {
        let machines = servers?.machines
        let settingsAwake = SettingsAwake(app: store, settings: settings)
        settingsAwake.start()
        awake = settingsAwake
        if let machines, let runner = store.connectionsSync {
            let connectionsSync = SettingsConnectionsSync(
                machines: machines,
                runner: runner,
                settings: settings
            ) { [weak store] root in
                let url = URL(filePath: root, directoryHint: .isDirectory)
                return store?.knownProjects.knownProject(at: url)?.name ?? url.lastPathComponent
            }
            connectionsSync.start()
            self.connectionsSync = connectionsSync
        } else {
            connectionsSync = nil
        }
        if let machines {
            let automationMachines = SettingsAutomationMachines(
                app: store,
                machines: machines,
                settings: settings
            ) { [weak places = servers?.places] machine, project in
                places?.openShell(on: machine, project: project) ?? false
            }
            automationMachines.start()
            self.automationMachines = automationMachines
        } else {
            automationMachines = nil
        }
    }
}

extension SettingsModel {
    func useThisMac(of launch: LaunchEnvironment) {
        #if DEBUG
            shownPath = launch.officialLook?.shown
        #endif
        shells = InstalledShells.onThisMac()
        flowsFolder = launch.folder.url.appending(
            path: FileFlowStore.folderName,
            directoryHint: .isDirectory
        )
        automationsFolder = launch.folder.url.appending(path: "automations", directoryHint: .isDirectory)
    }
}
