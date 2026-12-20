import DrakkarModel
import DrakkarServices
import Foundation

/// Why a folder of a server, or of this Mac while its project is being moved to the Trash, does not open as a project of
/// its own.
package enum ServerFolderRefusal: Error, Hashable, Sendable {
    /// The folder's path is the root of another project already: two projects never share one.
    case taken(project: String)
    /// The server neither answers nor was read before: there is nothing to show of the folder.
    case notReached(server: String)
    /// The folder's project is being moved to the Trash, or deleted on `server`: opened, it would lose what its purge
    /// erases.
    case beingErased(project: String, server: String?)
}

/// What the store of a place on a server is made over: the services there and what this Mac kept of the place.
struct ServerStoreParts {
    var services: StoreServices
    /// What this Mac last knew of the place, `nil` when nothing.
    var cached: PlaceSnapshot?
    /// Whether the server answers now.
    var isReached: Bool
}

/// The tab of a project that lives only on a server, which waits at launch for its server's last known state.
struct ServerTabToRestore {
    /// The window it was in, while that window is still there.
    weak var window: WindowModel?
    /// Which of the saved windows it was in, and where that window was: the tabs of one window that has no other
    /// project left share one window made anew.
    var windowIndex: Int
    var frame: WindowGeometry?
    /// Its place among the window's project tabs.
    var index: Int
    var layout: ProjectLayout
    /// Whether it was the tab its window showed.
    var wasSelected: Bool
}

/// The projects that live only on a server: the store of their tab reads their folder there, as the store of a
/// server's place of a project of this Mac does, and follows the server's answers the same way.
extension AppStore {
    /// The machine of the root of the project Welcome lists at `root` when it is a server: the project lives only
    /// there; `nil` for a project of this Mac.
    package func serverOnlyHost(ofProjectAt root: URL) -> HostID? {
        guard let host = knownProjects.knownProject(at: root)?.rootHost, host != services.thisMacId else { return nil }
        return host
    }

    /// Opens the folder `path` of the server `host` as a project of its own, or the project already open there.
    ///
    /// - Parameters:
    ///   - path: The folder as the server spells it.
    ///   - host: The server.
    ///   - id: The project's id: the one the server keeps for the folder, else a new one.
    ///   - window: Where a project not open yet goes; `nil` for the first window, or a new one.
    /// - Returns: The project's store, or why it does not open.
    @discardableResult
    package func openOnServer(_ path: URL, on host: HostID, project id: ProjectID, in window: WindowModel? = nil)
        -> Result<ProjectStore, ServerFolderRefusal>
    {
        if let known = knownProjects.knownProject(at: path), known.rootHost != host {
            return .failure(.taken(project: known.name))
        }
        if let open = project(at: path) {
            guard open.place.hostId == host else { return .failure(.taken(project: open.project.name)) }
            knownProjects.noteOpened(path)
            select(open)
            return .success(open)
        }
        if let refusal = projectTrash.purgeRefusal(at: path, on: host) { return .failure(refusal) }
        var project = knownProjects.knownProject(at: path) ?? Project(root: path, projectId: id)
        project.rootHost = host
        let layout = knownProjects.takeSavedLayout(for: path)
        guard let store = makeServerTab(project, layout: layout) else {
            if let layout { knownProjects.keepLayouts([layout]) }
            return .failure(.notReached(server: machines.serverName(of: host) ?? "The server"))
        }
        let target = window ?? windows.first ?? makeWindow(frame: nil)
        target.projects.append(store)
        target.selectedProjectID = store.id
        target.isInboxOpen = false
        remember(store.project)
        syncPlaces(of: store)
        select(store)
        scheduleSave()
        return .success(store)
    }

    /// Opens the project Welcome lists at `root` that lives only on a server: as the server tells it, else as this Mac
    /// last kept it.
    @discardableResult
    package func openListedOnServer(_ root: URL, in window: WindowModel? = nil)
        -> Result<ProjectStore, ServerFolderRefusal>
    {
        guard let known = knownProjects.knownProject(at: root), let host = known.rootHost else {
            return .failure(.notReached(server: "Its server"))
        }
        return openOnServer(root, on: host, project: known.projectId, in: window)
    }

    /// The store of the tab of `project`, which lives only on its root's server: live when the server answers, else
    /// from what this Mac last knew of the folder there; `nil` when it knew nothing.
    private func makeServerTab(_ project: Project, layout: ProjectLayout?) -> ProjectStore? {
        guard let host = project.rootHost,
            let server = serverServices(for: ProjectPlace(hostId: host, path: project.root))
        else { return nil }
        let store = ProjectStore(project: project, services: server.services, app: self)
        store.tabState.layoutToRestore = layout
        store.places.pendingLayouts = layout?.places ?? []
        if layout?.shownPlace != nil { store.places.toShow = layout?.shownPlace.map(HostID.init(rawValue:)) }
        store.places.cachedHeldNotes = server.cached?.heldNotes
        if !server.isReached, let cached = server.cached {
            store.places.showCached(cached)
            // Its tabs show grey; their panes start once the server answers.
            if let layout { store.restore(layout, startingPanes: false) }
        }
        return store
    }

    /// Opens the tabs of projects that live only on a server, as the last run left them, once the windows are restored
    /// and the servers' caches read, whichever comes last: each that its server answers or this Mac kept something of
    /// comes back in its window; the others wait on Welcome, where their layouts are kept meanwhile.
    func restoreServerTabs() {
        guard serverCachesRead, !restoring else { return }
        let waiting = serverTabsToRestore
        serverTabsToRestore = []
        var made: [Int: WindowModel] = [:]
        for tab in waiting {
            // The layout kept on Welcome meanwhile, else the saved one; a project opened since keeps its own.
            let layout = knownProjects.takeSavedLayout(for: tab.layout.root) ?? tab.layout
            guard serverOnlyHost(ofProjectAt: tab.layout.root) != nil,
                let known = knownProjects.knownProject(at: tab.layout.root),
                project(at: tab.layout.root) == nil, let store = makeServerTab(known, layout: layout)
            else {
                knownProjects.keepLayouts([layout])
                continue
            }
            let window: WindowModel
            if let kept = tab.window, windows.contains(where: { $0 === kept }) {
                window = kept
            } else {
                window = made[tab.windowIndex] ?? makeWindow(frame: tab.frame)
                made[tab.windowIndex] = window
            }
            window.projects.insert(store, at: min(tab.index, window.projects.count))
            if tab.wasSelected || window.selectedProject == nil { window.selectedProjectID = store.id }
            syncPlaces(of: store)
        }
        // A window whose shown project did not come back shows its first.
        for window in windows where window.selectedProject == nil {
            window.selectedProjectID = window.projects.first?.id
        }
        if !waiting.isEmpty { scheduleSave() }
    }

    /// The services of the store of `place` on its server, and what this Mac kept of the place there: `nil` when the
    /// server neither answers nor was read before.
    func serverServices(for place: ProjectPlace) -> ServerStoreParts? {
        let reached = machines.serverName(of: place.hostId).flatMap { name in
            machines.reached[name].flatMap { $0.hostId == place.hostId ? (name, $0) : nil }
        }
        let name = reached?.0 ?? machines.serverName(of: place.hostId)
        let root = place.path.path(percentEncoded: false)
        let cached = machines.caches[place.hostId]?.places.first { $0.root == root }
        let home = reached?.1.home ?? cached.map { URL(filePath: $0.home, directoryHint: .isDirectory) }
        guard let name, let home, reached != nil || cached != nil, let link = machines.link(of: name),
            let services = services.onServer(place.hostId, client: link.client, home: home, name: name)
        else { return nil }
        return ServerStoreParts(services: services, cached: cached, isReached: reached != nil)
    }

    /// The server's home folder, as its host told it or this Mac last kept it; `nil` when not known.
    package func serverHome(of host: HostID) -> String? {
        if let name = machines.serverName(of: host), let reach = machines.reached[name], reach.hostId == host {
            return reach.home.path(percentEncoded: false)
        }
        return machines.caches[host]?.places.first?.home
    }

    /// The home folder of the machine `host` names, this Mac for `nil`; `nil` when a server's is not known.
    package func home(of host: HostID?) -> URL? {
        guard let host, host != services.thisMacId else { return .homeDirectory }
        return serverHome(of: host).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// `path` as people read it on the machine `host` names, this Mac for `nil`: `~` for that machine's home, in full
    /// when its home is not known.
    package func shownPath(_ path: URL, on host: HostID?) -> String {
        PathKey.tilde(path, home: home(of: host))
    }

    /// The home folder of the machine the automation of `entry` runs on; `nil` when a server's is not known.
    package func home(ofAutomation entry: AutomationEntry) -> URL? {
        home(of: automations.machine(ofRow: entry.slug))
    }

    /// The folder of the automation of `entry` as people read it on its machine, `~` for that machine's home.
    package func shownFolder(ofAutomation entry: AutomationEntry) -> String {
        PathKey.tilde(entry.folder, home: home(ofAutomation: entry))
    }
}
