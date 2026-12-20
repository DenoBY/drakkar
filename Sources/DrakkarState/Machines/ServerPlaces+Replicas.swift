import DrakkarModel
import DrakkarProtocol
import Foundation

/// What ``ReplicaRunner`` brings together: the open projects' backlogs and shared settings, this Mac's under each
/// project's root here, a server's under its place's root there.
extension ServerPlaces: ReplicaRunnerDelegate {
    /// The open projects with their places on the servers, each once, then the repositories of their folders of
    /// several with only the shared settings: a member's backlog is its folder's.
    package func replicatedProjects() -> [ReplicatedProject] {
        var seen = Set<String>()
        var replicated: [ReplicatedProject] = []
        var folders: [(project: ProjectStore, places: [HostID: String])] = []
        for project in appWindows.projects where project.places.home == nil && project.owner == nil && !project.isClosed
        {
            let root = PathKey.normalized(project.project.root)
            guard seen.insert(root).inserted else { continue }
            var onServers: [HostID: String] = [:]
            for place in knownProjects.places(ofProjectAt: project.project.root)
            where place.hostId != services.thisMacId {
                onServers[place.hostId] = place.path.path(percentEncoded: false)
            }
            replicated.append(ReplicatedProject(root: root, places: onServers))
            if !project.members.isEmpty { folders.append((project, onServers)) }
        }
        // A repository open in a window of its own is replicated whole above.
        for (project, onServers) in folders {
            for member in project.members {
                let root = PathKey.normalized(member.project.root)
                guard seen.insert(root).inserted else { continue }
                var places: [HostID: String] = [:]
                for id in onServers.keys {
                    if let there = memberStore(named: member.project.root.lastPathComponent, of: project, on: id) {
                        places[id] = there.project.root.path(percentEncoded: false)
                    }
                }
                replicated.append(ReplicatedProject(root: root, places: places, data: [.sharedPreferences]))
            }
        }
        return replicated
    }

    /// The member called `name` of the folder of several `project` in its place on the machine `hostId`, as that
    /// machine lists it; `nil` while it lists none so called.
    ///
    /// Members lie on the folder's first level: their folder's name is the same in every place of it.
    private func memberStore(named name: String, of project: ProjectStore, on hostId: HostID) -> ProjectStore? {
        let place = project.place.hostId == hostId ? project : project.places.stores.first { $0.place.hostId == hostId }
        return place?.members.first { $0.project.root.lastPathComponent == name }
    }

    /// See ``ProjectMachinesApp/refreshReplicas()``.
    func refreshReplicas() {
        replicas.refresh()
    }

    /// Sends what the window changed of `data` to this Mac's host and returns once it is there.
    package func flushReplicated(_ data: ReplicatedData) async {
        switch data {
        case .backlog: await services.backlog?.flush()
        case .sharedPreferences: await services.preferences?.flush()
        }
    }
}
