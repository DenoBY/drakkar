import DrakkarModel
import DrakkarProtocol
import Foundation

/// The machines of the automations: where they run, their places and their folders as people read them there.
extension AppStore {
    /// The store of the place at `path` on the server `host` of an open project; `nil` while its project is closed or
    /// its server has not answered this run.
    func placeStore(at path: String, on host: HostID) -> ProjectStore? {
        knownProjects.projectRoot(ofPlaceAt: path, on: host).flatMap {
            appWindows.project(at: $0)?.placeStore(on: host)
        }
    }

    /// The home folder of the machine the automation of `entry` runs on; `nil` when a server's is not known.
    package func home(ofAutomation entry: AutomationEntry) -> URL? {
        machines.home(of: automations.machine(ofRow: entry.slug))
    }

    /// The folder of the automation of `entry` as people read it on its machine, `~` for that machine's home.
    package func shownFolder(ofAutomation entry: AutomationEntry) -> String {
        PathKey.tilde(entry.folder, home: home(ofAutomation: entry))
    }

    /// Reads the automations of `host` again, this Mac's for `nil`.
    package func reloadAutomations(on host: HostID?) async {
        if let host { await automations.reloadServer(host) } else { await automations.refresh() }
    }
}
