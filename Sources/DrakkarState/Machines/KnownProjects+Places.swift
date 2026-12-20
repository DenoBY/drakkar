import DrakkarCore
import DrakkarModel
import Foundation

/// The places of the projects on the machines: this Mac's is the project's root, a server's comes with Add to and
/// goes with Remove from.
extension KnownProjects {
    /// The places of the project at `root`: this Mac's first, then the servers' in the order they came.
    package func places(ofProjectAt root: URL) -> [ProjectPlace] {
        (knownProject(at: root) ?? Project(root: root)).allPlaces(thisMac: services.thisMacId)
    }

    /// The machine of the root of the project Welcome lists at `root` when it is a server: the project lives only
    /// there; `nil` for a project of this Mac.
    package func serverOnlyHost(ofProjectAt root: URL) -> HostID? {
        guard let host = knownProject(at: root)?.rootHost, host != services.thisMacId else { return nil }
        return host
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
        return all.first { project in
            project.allPlaces(thisMac: services.thisMacId).contains {
                $0.hostId == machine && PathKey.normalized($0.path) == key
            }
        }?.root
    }

    /// The root on this Mac of the project whose place on the server `host` holds `folder`, such as a workspace's.
    func projectRoot(containing folder: String, on host: HostID) -> URL? {
        let key = PathKey.normalized(URL(filePath: folder, directoryHint: .isDirectory))
        return all.first { project in
            project.places.contains { place in
                guard place.hostId == host else { return false }
                let root = PathKey.normalized(place.path)
                return PathKey.isWithin(key, root)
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

    /// The id of the project at `root`, the same on every machine its places are on.
    package func projectId(ofProjectAt root: URL) -> ProjectID {
        (knownProject(at: root) ?? Project(root: root)).projectId
    }

    /// The URL of the `origin` of the project at `root` on this Mac; `nil` without one or a repository.
    package func origin(ofProjectAt root: URL) async -> String? {
        try? await services.git.remoteURL(name: "origin", in: root)
    }

    /// Notes that the project at `root` has a place on a server, in place of one it had there.
    ///
    /// - Parameters:
    ///   - place: The place; one on this Mac is the project's root, and is not kept.
    ///   - root: The project's root on this Mac.
    package func addPlace(_ place: ProjectPlace, toProjectAt root: URL) {
        guard place.hostId != (knownProject(at: root)?.rootHost ?? services.thisMacId) else { return }
        changeKnownProject(at: root) { project in
            project.places.removeAll { $0.hostId == place.hostId }
            project.places.append(place)
        }
        if let open = delegate?.project(at: root) { delegate?.syncPlaces(of: open) }
        connectionsSync?.placesChanged(on: place.hostId)
    }

    /// Forgets the place of the project at `root` on the machine `hostId`.
    package func removePlace(on hostId: HostID, fromProjectAt root: URL) {
        changeKnownProject(at: root) { project in
            project.places.removeAll { $0.hostId == hostId }
        }
        if let open = delegate?.project(at: root) { delegate?.syncPlaces(of: open) }
        connectionsSync?.placesChanged(on: hostId)
    }

    /// Forgets every project's place on the machine `hostId`, whose install of Drakkar a new one replaced.
    ///
    /// The projects stay, without a place there, and Add to puts one there again. A project that lives only there
    /// keeps its root.
    func forgetPlaces(on hostId: HostID) {
        let roots = all.filter { project in
            project.rootHost != hostId && project.places.contains { $0.hostId == hostId }
        }
        .map(\.root)
        for root in roots { removePlace(on: hostId, fromProjectAt: root) }
    }

    /// The root on the machine `hostId` of the place of the project at `root` on this Mac; `nil` without one.
    package func placeRoot(ofProjectAt root: String, on hostId: HostID) -> String? {
        places(ofProjectAt: URL(filePath: root, directoryHint: .isDirectory))
            .first { $0.hostId == hostId }?.path.path(percentEncoded: false)
    }

    /// Remembers the machine a workspace of the project at `root` was created on.
    package func noteWorkspaceCreated(on hostId: HostID, inProjectAt root: URL) {
        guard knownProject(at: root)?.lastWorkspaceHost != hostId else { return }
        changeKnownProject(at: root) { $0.lastWorkspaceHost = hostId }
    }

    /// Changes the Welcome entry of the project at `root`, made for it when it has none, and saves it.
    private func changeKnownProject(at root: URL, _ change: (inout Project) -> Void) {
        let key = PathKey.normalized(root)
        if let index = all.firstIndex(where: { PathKey.normalized($0.root) == key }) {
            change(&all[index])
        } else {
            var project = Project(root: root)
            change(&project)
            all.append(project)
        }
        scheduleSave()
    }
}

extension KnownProjects: ConnectionsSyncDelegate {}
