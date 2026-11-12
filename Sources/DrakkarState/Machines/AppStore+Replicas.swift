import DrakkarModel
import DrakkarProtocol
import Foundation

/// What ``ReplicaRunner`` brings together: the open projects' backlogs and shared settings, this Mac's under each
/// project's root here, a server's under its place's root there.
extension AppStore {
    /// The open projects with their places on the servers, each once.
    func replicatedProjects() -> [ReplicatedProject] {
        var seen = Set<String>()
        return projects.compactMap { project -> ReplicatedProject? in
            guard project.home == nil, project.owner == nil, !project.isClosed else { return nil }
            let root = PathKey.normalized(project.project.root)
            guard seen.insert(root).inserted else { return nil }
            var onServers: [HostID: String] = [:]
            for place in places(ofProjectAt: project.project.root) where place.hostId != services.thisMacId {
                onServers[place.hostId] = place.path.path(percentEncoded: false)
            }
            return ReplicatedProject(root: root, places: onServers)
        }
    }

    /// Sends what the window changed of `data` to this Mac's host and returns once it is there.
    func flushReplicated(_ data: ReplicatedData) async {
        switch data {
        case .backlog: await services.backlog?.flush()
        case .sharedPreferences: await services.preferences?.flush()
        }
    }
}
