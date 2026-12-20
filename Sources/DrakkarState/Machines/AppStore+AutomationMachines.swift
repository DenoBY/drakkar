import DrakkarModel
import DrakkarProtocol
import Foundation

/// The automations of the servers in the one list of Settings › Automations.
extension AppStore {
    /// Follows the automations of each server whose host answers, and shows what was kept of the others'.
    func syncAutomationMachines() {
        var reached: [HostID: (name: String, client: HostClient)] = [:]
        for (name, reach) in machines.reached {
            if let link = machines.link(of: name) { reached[reach.hostId] = (name, link.client) }
        }
        var known: [HostID: String] = [:]
        var cached: [HostID: [AutomationEntry]] = [:]
        for server in machines.servers {
            guard let id = server.hostId.map(HostID.init(rawValue:)) else { continue }
            known[id] = server.name
            if let entries = machines.caches[id]?.automations { cached[id] = entries }
        }
        automations.syncServers(reached: reached, known: known, cached: cached)
    }

    /// The store of the place at `path` on the server `host` of an open project; `nil` while its project is closed or
    /// its server has not answered this run.
    func placeStore(at path: String, on host: HostID) -> ProjectStore? {
        knownProjects.projectRoot(ofPlaceAt: path, on: host).flatMap { project(at: $0)?.placeStore(on: host) }
    }

    /// Reads the automations of `host` again, this Mac's for `nil`.
    package func reloadAutomations(on host: HostID?) async {
        if let host { await automations.reloadServer(host) } else { await automations.refresh() }
    }
}
