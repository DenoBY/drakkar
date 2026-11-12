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

    /// The root on this Mac of the project whose place on `host` is at `path`; `nil` for a path of no known project.
    ///
    /// - Parameters:
    ///   - path: The place's root on its machine.
    ///   - host: The machine; `nil` for this Mac, whose place is the project's root.
    /// - Returns: The root.
    package func projectRoot(ofPlaceAt path: String, on host: HostID?) -> URL? {
        let key = PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
        let machine = host ?? services.thisMacId
        return knownProjects.first { project in
            project.allPlaces(thisMac: services.thisMacId).contains {
                $0.hostId == machine && PathKey.normalized($0.path) == key
            }
        }?.root
    }

    /// The store of the place at `path` on the server `host` of an open project; `nil` while its project is closed or
    /// its server has not answered this run.
    func placeStore(at path: String, on host: HostID) -> ProjectStore? {
        projectRoot(ofPlaceAt: path, on: host).flatMap { project(at: $0)?.placeStore(on: host) }
    }

    /// The root on this Mac of the project whose place on the server `host` holds `folder`, such as a workspace's.
    func projectRoot(containing folder: String, on host: HostID) -> URL? {
        let key = PathKey.normalized(URL(filePath: folder, directoryHint: .isDirectory))
        return knownProjects.first { project in
            project.places.contains { place in
                guard place.hostId == host else { return false }
                let root = PathKey.normalized(place.path)
                return key == root || key.hasPrefix(root.hasSuffix("/") ? root : root + "/")
            }
        }?.root
    }

    /// The root on `host` of the place of the project at `root` on this Mac; `nil` without one there.
    ///
    /// - Parameters:
    ///   - root: The project's root on this Mac.
    ///   - host: The machine; `nil` for this Mac.
    /// - Returns: The place's root there.
    package func placePath(ofProjectAt root: URL, on host: HostID?) -> String? {
        let machine = host ?? services.thisMacId
        return places(ofProjectAt: root).first { $0.hostId == machine }?.path.path(percentEncoded: false)
    }

    /// Reads the automations of `host` again, this Mac's for `nil`.
    package func reloadAutomations(on host: HostID?) async {
        if let host { await automations.reloadServer(host) } else { await automations.refresh() }
    }
}
