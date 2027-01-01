import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What the servers' places need from the app: the stores it makes and those of the places, a save once the tabs
/// changed and the window of its notices.
@MainActor
protocol ServerPlacesDelegate: AnyObject {
    var placeStores: [ProjectStore] { get }
    var restoring: Bool { get }
    var appNoticeWindow: NoticeWindow? { get }
    func remember(_ project: Project)
    func scheduleSave()
    /// Makes the store of `project` open in this app, over `services`; `home` is the project whose tab shows it.
    func makeStore(of project: Project, services: StoreServices, home: ProjectStore?) -> ProjectStore
}

/// What the servers' places need from the agents of their panes: following them through a server's current client.
@MainActor
protocol ServerPlacesAgentsDelegate: AnyObject {
    func followServerAgents(of host: HostID, client: HostClient)
    func followServerStarts(of host: HostID, client: HostClient)
    func placeServerAgents()
    func moveServerPanesToCurrentClients()
}

/// The servers' part of the app: the stores of the projects' places there and of the projects that live only there,
/// what this Mac keeps of them, and what follows the servers as they answer.
///
/// A place's store is made once its machine answered this run, over that machine's host, and shows in the tab of the
/// project's store; a project that lives only on a server has its tab's own store there.
package final class ServerPlaces {
    /// The writes of servers' caches waiting a moment for the Review notes held for them to stop changing.
    private var cacheWrites: [HostID: Task<Void, Never>] = [:]
    /// The last change of the caches on disk: the next goes after it, so a removed server's stays removed.
    private var cacheChange: Task<Void, Never>?
    /// The tabs of projects that live only on a server, waiting at launch for what is known of their servers.
    var serverTabsToRestore: [ServerTabToRestore] = []
    /// True once the servers and what this Mac kept of them are read: the tabs of projects that live only on a server
    /// can open.
    var serverCachesRead = false
    /// The hosts' logs of servers no open project has a place on, in windows of their own.
    package let hostLogs = HostLogPanes()
    /// The shells of Open terminal on <server> of a move, for a server no open project has a place on.
    package let hostShells = HostLogPanes(program: .shell)
    /// Brings the calls of connections on the servers into this Mac's journal of calls.
    let serverCalls = ServerConnectionCallFeeds()
    /// Brings the open projects' backlogs and shared settings on this Mac and on their servers together.
    package let replicas: ReplicaRunner
    /// Ends the moves of workspaces left in the machines' journals.
    package let moveCleanup: MoveCleanupRunner
    let services: StoreServices
    package let machines: MachineStore
    let knownProjects: KnownProjects
    let preferences: Preferences
    /// Keeps a folder whose project is being erased from opening.
    let projectTrash: ProjectTrash
    let appSettings: AppSettings
    let noticeCenter: NoticeCenter
    let hostNotices: HostNoticeRelay
    let inbox: InboxStore
    let automations: AutomationsStore
    let connections: ConnectionsStore
    let connectionsSync: ConnectionsSyncRunner?
    let agentProxy: AgentProxyStore?
    let serverDevices: ServerDevicesRunner
    package let sharedFiles: SharedFilesRunner
    /// The open projects and their windows.
    let appWindows: AppWindows
    /// The app, which makes the stores.
    weak var delegate: (any ServerPlacesDelegate)?
    /// The agents of the places' panes, which follow a server's client.
    weak var agentsDelegate: (any ServerPlacesAgentsDelegate)?

    init(
        services: StoreServices,
        machines: MachineStore,
        knownProjects: KnownProjects,
        preferences: Preferences,
        projectTrash: ProjectTrash,
        appSettings: AppSettings,
        noticeCenter: NoticeCenter,
        hostNotices: HostNoticeRelay,
        inbox: InboxStore,
        automations: AutomationsStore,
        connections: ConnectionsStore,
        connectionsSync: ConnectionsSyncRunner?,
        agentProxy: AgentProxyStore?,
        serverDevices: ServerDevicesRunner,
        sharedFiles: SharedFilesRunner,
        appWindows: AppWindows
    ) {
        self.services = services
        self.machines = machines
        self.knownProjects = knownProjects
        self.preferences = preferences
        self.projectTrash = projectTrash
        self.appSettings = appSettings
        self.noticeCenter = noticeCenter
        self.hostNotices = hostNotices
        self.inbox = inbox
        self.automations = automations
        self.connections = connections
        self.connectionsSync = connectionsSync
        self.agentProxy = agentProxy
        self.serverDevices = serverDevices
        self.sharedFiles = sharedFiles
        self.appWindows = appWindows
        replicas = ReplicaRunner(machines: machines)
        moveCleanup = MoveCleanupRunner(machines: machines)
        replicas.delegate = self
        moveCleanup.delegate = self
    }

    var placeStores: [ProjectStore] { delegate?.placeStores ?? [] }
}

extension ServerPlaces {
    /// Opens and follows the servers' places of the open projects as their machines answer and stop answering.
    func followPlaces() -> Task<Void, Never> {
        machines.delegate = self
        let cache = services.machineCache
        return Task { [weak self] in
            guard let self else { return }
            await machines.serversLoaded()
            let servers = machines.servers.compactMap { $0.hostId.map(HostID.init(rawValue:)) }
            for id in servers {
                guard let kept = await cache?.load(id), keepsCache(of: id) else { continue }
                // Re-check after await: what was kept meanwhile is newer than the file.
                machines.caches[id] = machines.caches[id].map { kept.overlaid(with: $0) } ?? kept
            }
            // The projects that live only on a server come back in their windows, from what their server tells
            // or this Mac kept of it, once the windows are restored too.
            serverCachesRead = true
            restoreServerTabs()
            syncAllPlaces()
            // The servers' notices are read from the place their caches keep.
            hostNotices.serversLoaded()
            syncInboxMachines()
            syncAutomationMachines()
            moveCleanup.reachChanged()
        }
    }

    /// Follows the Inbox of each server whose host answers, and shows what was kept of the others'.
    func syncInboxMachines() {
        var reached: [HostID: HostClient] = [:]
        for (name, reach) in machines.reached {
            if let link = machines.link(of: name) { reached[reach.hostId] = link.client }
        }
        var cached: [HostID: [InboxItem]] = [:]
        for id in machines.servers.compactMap({ $0.hostId.map(HostID.init(rawValue:)) }) {
            if let items = machines.caches[id]?.inbox { cached[id] = items }
        }
        inbox.syncServers(reached: reached, cached: cached)
    }

    private func syncServerStarts() {
        for (name, reach) in machines.reached {
            guard let link = machines.link(of: name) else { continue }
            agentsDelegate?.followServerStarts(of: reach.hostId, client: link.client)
        }
    }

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

    /// Brings the place stores of every open project in line with their places and machines.
    func syncAllPlaces() {
        for project in appWindows.projects { syncPlaces(of: project) }
    }

    /// Makes a store for each place of `project` on a server whose host answered, closes those of places gone, and
    /// reads a place again once its machine answers again.
    ///
    /// A place whose machine stops answering keeps its store, which shows what it last read.
    func syncPlaces(of project: ProjectStore) {
        guard project.places.home == nil, project.owner == nil, !project.isClosed, appWindows.window(of: project) != nil
        else {
            return
        }
        // The place of the tab's own store is not another place: a project that lives only on a server follows its
        // server the way the stores of its places do.
        let own = project.place
        if project.isServerPlace {
            takeCurrentClient(project)
            follow(project, reached: reach(of: own) != nil)
        }
        let wanted = knownProjects.places(ofProjectAt: project.project.root).filter { $0.hostId != own.hostId }
        var kept: [ProjectStore] = []
        for place in wanted {
            let reach = reach(of: place)
            if let existing = project.places.stores.first(where: { $0.place == place }) {
                kept.append(existing)
                takeCurrentClient(existing)
                follow(existing, reached: reach != nil)
                continue
            }
            if let store = makePlaceStore(place, of: project, reached: reach) {
                kept.append(store)
            }
        }
        for gone in project.places.stores where !kept.contains(where: { $0 === gone }) { gone.close() }
        if let shown = project.places.shown, !kept.contains(where: { $0 === shown }) { project.places.shown = nil }
        if !kept.elementsEqual(project.places.stores, by: ===) { project.places.stores = kept }
        if let waiting = project.places.toShow, !wanted.contains(where: { $0.hostId == waiting }) {
            project.places.toShow = nil
        }
        showWaitingPlace(of: project)
        replicas.refresh()
    }

    /// The server of `place` with what its host told, while it answers as the machine of the place.
    private func reach(of place: ProjectPlace) -> (name: String, reach: ServerReach)? {
        machines.serverName(of: place.hostId).flatMap { name in
            machines.reached[name].flatMap { $0.hostId == place.hostId ? (name, $0) : nil }
        }
    }

    /// Moves `store` onto the client the link of its server keeps now, when it was made with another.
    ///
    /// The link was replaced, as after the server was removed and added again, and the old client never connects
    /// again. The store keeps its tabs, panes and panels, and reads its place again through the new client.
    private func takeCurrentClient(_ store: ProjectStore) {
        guard let (id, client) = store.services.server, let current = machines.currentClient(of: id),
            current !== client,
            let server = ServerStoreParts(for: store.place, machines: machines, services: services)
        else { return }
        // The notes the old client did not bring to the server wait on this Mac, and go through the new one with
        // those written while the server did not answer.
        for review in ([store] + store.members).compactMap(\.review) { review.notebook.holdUntaken() }
        store.take(server.services)
        // Its watches and the following of its list went through the old client.
        store.places.isLive = false
        store.stopWatching()
        // The host learns through the new client where the agents of its panes work.
        agentsDelegate?.placeServerAgents()
    }

    /// Shows the place the tab of `project` showed when Drakkar quit, once its store is made and the project restored.
    func showWaitingPlace(of project: ProjectStore) {
        guard let waiting = project.places.toShow, project.tabState.layoutToRestore == nil,
            let store = project.places.stores.first(where: { $0.place.hostId == waiting })
        else { return }
        project.showPlace(store)
    }

    /// The store of `place`, made over its server: live when the server answers, else from what this Mac last knew
    /// of the place; `nil` when it knew nothing.
    private func makePlaceStore(
        _ place: ProjectPlace,
        of project: ProjectStore,
        reached: (name: String, reach: ServerReach)?
    ) -> ProjectStore? {
        guard let server = ServerStoreParts(for: place, machines: machines, services: services), let delegate else {
            return nil
        }
        let cached = server.cached
        let store = delegate.makeStore(
            of: Project(root: place.path, name: project.project.name, projectId: project.project.projectId),
            services: server.services,
            home: project
        )
        store.tabState.layoutToRestore = project.places.takeLayout(on: place.hostId, at: place.path)
        store.places.cachedHeldNotes = cached?.heldNotes
        if reached != nil {
            follow(store, reached: true)
        } else if let cached {
            store.places.showCached(cached)
            // Its tabs show in the strip, grey; their panes start once the server answers.
            if let saved = store.tabState.layoutToRestore { store.restore(saved, startingPanes: false) }
        }
        return store
    }

    /// Reads `store` again when its machine answers again, and stops its watches while the machine does not.
    private func follow(_ store: ProjectStore, reached: Bool) {
        guard store.places.isLive != reached else { return }
        store.places.isLive = reached
        // What its server lists once it answers again comes anew.
        if !reached, store.places.sessionsListed { store.places.sessionsListed = false }
        store.stopWatching()
        guard reached else {
            // What it shows now is what the window shows of the place until the machine answers.
            if let (id, _) = store.services.server { keepCache(of: id) }
            return
        }
        // Its agents' hooks drive its panes from now on; the following asks again across the server's absences.
        if let (id, client) = store.services.server { agentsDelegate?.followServerAgents(of: id, client: client) }
        Task { [weak self, weak store] in
            // Re-check after await: the machine may have gone again, or the project closed.
            guard let store, store.places.isLive, !store.isClosed else { return }
            await self?.preferences.readPlacePreferences(of: store)
            guard store.places.isLive, !store.isClosed else { return }
            store.takeSavedPreferences()
            await store.load()
            guard store.places.isLive, !store.isClosed else { return }
            // The tabs the place had when Drakkar quit, once it lists its workspaces; those shown while the server did
            // not answer start now.
            if let saved = store.tabState.layoutToRestore {
                store.restore(saved)
            } else {
                store.tabState.startWaitingPanes()
            }
            store.places.followList()
            await store.placeAnswers()
        }
    }
}

extension ServerPlaces {
    /// Keeps what the open places on the server `id` list now, beside what was kept of its places not open.
    ///
    /// - Parameters:
    ///   - id: The server.
    ///   - closing: Stores of its places that close, which the open projects may no longer list.
    func keepCache(of id: HostID, closing: [ProjectStore] = []) {
        guard services.machineCache != nil, keepsCache(of: id) else { return }
        let listed = placeStores.filter { store in !closing.contains { $0 === store } }
        let stores = (listed + closing).filter { $0.services.server?.id == id }
        let snapshots = stores.compactMap { store in store.services.serverHome.map { store.places.snapshot(home: $0) } }
        let open = Set(snapshots.map(\.root))
        let others = machines.caches[id]?.places.filter { !open.contains($0.root) } ?? []
        var kept = machines.caches[id] ?? MachineCache()
        kept.places = snapshots + others
        machines.caches[id] = kept
        changeCaches { [kept] cache in await cache.save(kept, for: id) }
    }

    package func unsentNoteCount(onServer name: String) -> Int {
        guard let id = machines.servers.first(where: { $0.name == name })?.hostId.map(HostID.init(rawValue:)) else {
            return 0
        }
        keepCache(of: id)
        return machines.caches[id]?.places.reduce(0) { $0 + ($1.heldNotes?.unsentCount ?? 0) } ?? 0
    }

    private func keepsCache(of id: HostID) -> Bool {
        id == services.thisMacId || machines.serverName(of: id) != nil
    }

    private func changeCaches(_ change: @escaping @Sendable (any MachineCacheStoring) async -> Void) {
        guard let cache = services.machineCache else { return }
        cacheChange = Task { [previous = cacheChange] in
            await previous?.value
            await change(cache)
        }
    }

    private func forgetCache(of id: HostID) {
        guard !keepsCache(of: id) else { return }
        cacheWrites.removeValue(forKey: id)?.cancel()
        machines.caches[id] = nil
        changeCaches { cache in await cache.forget(id) }
    }

    /// Keeps the cache of the server `id` a moment from now, once: the notes held for it change as they are typed.
    func keepCacheSoon(of id: HostID) {
        guard cacheWrites[id] == nil else { return }
        cacheWrites[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            cacheWrites[id] = nil
            keepCache(of: id)
        }
    }

    /// Keeps the notes held for the servers of `places` now, before their stores close.
    func keepHeldNotes(of places: [ProjectStore]) {
        let ids = Set(places.filter { $0.review?.notebook.heldBase != nil }.compactMap { $0.services.server?.id })
        for id in ids {
            cacheWrites.removeValue(forKey: id)?.cancel()
            keepCache(of: id, closing: places)
        }
    }

    /// Sends what waits to go to the Review notes of the places of the servers that answer and returns once it is
    /// there, before the app quits; what a server known offline, or one that did not take it, did not take waits on
    /// this Mac in its cache, as the notes written while it does not answer.
    func flushServerNotes() async {
        for store in placeStores.flatMap({ [$0] + $0.members }) {
            guard let (_, client) = store.services.server, let review = store.review else { continue }
            if machines.isReached(through: client) { await review.services?.notes?.flush() }
            // Re-check after await: the review may have gone with its project.
            store.review?.notebook.holdUntaken()
        }
    }

    /// Keeps what the open places of every server answering now list, and the notes held for those that do not,
    /// before the app quits.
    func keepPlaceCaches() async {
        let pending = Set(cacheWrites.keys)
        for write in cacheWrites.values { write.cancel() }
        cacheWrites.removeAll()
        let kept = placeStores.filter { $0.places.isLive || $0.review?.notebook.heldBase != nil }
        // What waited a moment to be kept, such as how far the notices were read, is kept now too.
        let ids = Set(kept.compactMap { $0.services.server?.id }).union(pending)
        for id in ids { keepCache(of: id) }
        await cacheChange?.value
    }
}

extension ServerPlaces: MachineStoreDelegate {
    func reachChanged() {
        syncAllPlaces()
        agentsDelegate?.moveServerPanesToCurrentClients()
        connectionsSync?.reachChanged()
        serverCalls.sync()
        replicas.refresh()
        hostNotices.sync()
        syncInboxMachines()
        syncAutomationMachines()
        syncServerStarts()
        moveCleanup.reachChanged()
        sharedFiles.reachChanged()
        agentProxy?.reachChanged()
        serverDevices.reachChanged()
    }

    func syncConnectionsChanged(of name: String) {
        connectionsSync?.consentChanged(name)
    }

    func serverRenamed(_ old: String, to new: String) {
        hostLogs.renamed(old, to: new)
        hostShells.renamed(old, to: new)
        connectionsSync?.renamed(old, to: new)
        connections.signIns.serverRenamed(old, to: new)
        moveCleanup.renamed(old, to: new)
        agentProxy?.renamed(old, to: new)
        serverDevices.renamed(old, to: new)
    }

    func serverRemoved(_ server: SavedServer) {
        agentProxy?.removed(server)
        connectionsSync?.removed(server.name)
        if let host = server.hostId.map(HostID.init(rawValue:)) {
            serverDevices.left(host)
            forgetCache(of: host)
        }
        // A server that did not answer changed nothing in what answers: what follows it still has to let it go.
        reachChanged()
    }

    func hostReplaced(_ old: HostID) {
        knownProjects.forgetPlaces(on: old)
        serverDevices.left(old)
        forgetCache(of: old)
    }
}

extension ServerPlaces: ProjectMachinesApp {}

@MainActor
protocol MachineCachesApp: AnyObject {
    var machines: MachineStore { get }
    func keepCacheSoon(of id: HostID)
}

extension AppStore: MachineCachesApp {
    func keepCacheSoon(of id: HostID) { serverPlaces.keepCacheSoon(of: id) }
}
