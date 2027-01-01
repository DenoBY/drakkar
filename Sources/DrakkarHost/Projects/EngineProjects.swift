import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The projects of the host's machine by their ids: on this Mac those its window tells, on a server the places its host
/// keeps.
///
/// A client that names a project by its id reaches only these, in the folder the host has for it.
final class EngineProjects: Sendable {
    private let told = Mutex<WindowProjects?>(nil)
    private let places: PlaceKeeper
    private let git: CLIGitClient
    /// The agents the host starts itself; `nil` on a machine whose window does.
    private let startable: @Sendable () async -> [AgentKind]?

    private static let originReadsAtOnce = 4

    init(places: PlaceKeeper, git: CLIGitClient, startable: @escaping @Sendable () async -> [AgentKind]?) {
        self.places = places
        self.git = git
        self.startable = startable
    }

    func changed(to projects: WindowProjects) -> Bool {
        told.withLock { told in
            defer { told = projects }
            return told != projects
        }
    }

    var scratchSessions: [WindowProjects.ScratchSession] { told.withLock { $0?.scratch } ?? [] }

    func roots() async -> [URL] {
        await known().map(\.path)
    }

    func project(_ id: ProjectID) async throws(HostError) -> WindowProjects.Entry {
        guard let project = await known().first(where: { $0.id == id }) else { throw .notFound }
        return project
    }

    func project(at path: URL) async -> WindowProjects.Entry? {
        let key = PathKey.normalized(path)
        return await known().first { PathKey.normalized($0.path) == key }
    }

    func name(ofProjectAt path: String) async -> String? {
        await project(at: URL(filePath: path, directoryHint: .isDirectory))?.name
    }

    func shownName(ofProjectAt path: String) -> String {
        let folder = PathKey.plain(path)
        let told = told.withLock { $0?.projects.first { PathKey.plain($0.path) == folder }?.name }
        return told ?? URL(filePath: folder).lastPathComponent
    }

    static func obstacle(of project: WindowProjects.Entry) -> HostProject.Obstacle? {
        guard DiskFiles.kind(of: project.path) == .folder else { return .folderMissing }
        return project.isOpen ? nil : .closedOnMac
    }

    func startableAgents() async -> [AgentKind] {
        await startable() ?? told.withLock { $0?.agents } ?? []
    }

    func list() async -> HostProjectList {
        async let agents = startableAgents()
        let known = await known()
        let startable = await agents
        let obstacles = known.map(Self.obstacle)
        let origins = await origins(of: zip(known, obstacles).filter { $1 != .folderMissing }.map(\.0.path))
        let projects = zip(known, obstacles).map { project, obstacle in
            HostProject(
                id: project.id,
                name: project.name,
                path: project.path,
                origin: origins[project.path],
                lastOpened: project.lastOpened,
                obstacle: obstacle ?? (startable.isEmpty ? .noAgent : nil)
            )
        }
        return HostProjectList(projects: projects, agents: startable)
    }

    private func origins(of folders: [URL]) async -> [URL: RepositoryAddress] {
        await withTaskGroup(of: (URL, RepositoryAddress?).self) { [git] group in
            var waiting = folders.makeIterator()
            func readNext() {
                guard let folder = waiting.next() else { return }
                group.addTask {
                    let origin = (try? await git.remoteURL(name: "origin", in: folder)) ?? nil
                    return (folder, origin.flatMap(RepositoryAddress.init(origin:)))
                }
            }
            for _ in 0..<Self.originReadsAtOnce { readNext() }
            var found: [URL: RepositoryAddress] = [:]
            while let (folder, address) = await group.next() {
                found[folder] = address
                readNext()
            }
            return found
        }
    }

    private func known() async -> [WindowProjects.Entry] {
        if let told = told.withLock({ $0 }) { return told.projects }
        return await places.list().map { place in
            WindowProjects.Entry(
                id: place.project,
                name: place.path.lastPathComponent,
                path: place.path,
                lastOpened: nil,
                isOpen: true
            )
        }
    }
}
