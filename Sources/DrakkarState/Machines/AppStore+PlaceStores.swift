import DrakkarModel
import DrakkarProtocol
import Foundation

/// The stores of the projects' places on servers: one per place whose machine answered this run, made over that
/// machine's host and shown in the tab of the project's store on this Mac.
extension AppStore {
    /// The stores of the servers' places of the open projects.
    package var placeStores: [ProjectStore] {
        projects.flatMap(\.placeStores)
    }

    /// Opens and follows the servers' places of the open projects as their machines answer and stop answering.
    func followPlaces() {
        machines.onReachChange = { [weak self] in self?.syncAllPlaces() }
        guard let cache = services.machineCache else { return }
        tasks.append(
            Task { [weak self] in
                guard let self else { return }
                await machines.serversLoaded()
                for id in machines.servers.compactMap({ $0.hostId.map(HostID.init(rawValue:)) }) {
                    guard let kept = await cache.load(id), machines.caches[id] == nil else { continue }
                    machines.caches[id] = kept
                }
                syncAllPlaces()
            }
        )
    }

    /// Brings the place stores of every open project in line with their places and machines.
    func syncAllPlaces() {
        for project in projects { syncPlaces(of: project) }
    }

    /// Makes a store for each place of `project` on a server whose host answered, closes those of places gone, and
    /// reads a place again once its machine answers again.
    ///
    /// A place whose machine stops answering keeps its store, which shows what it last read.
    func syncPlaces(of project: ProjectStore) {
        guard project.home == nil, project.owner == nil, !project.isClosed, window(of: project) != nil else { return }
        let wanted = places(ofProjectAt: project.project.root).filter { $0.hostId != services.thisMacId }
        var kept: [ProjectStore] = []
        for place in wanted {
            let reach = machines.serverName(of: place.hostId).flatMap { name in
                machines.reached[name].flatMap { $0.hostId == place.hostId ? (name, $0) : nil }
            }
            if let existing = project.placeStores.first(where: { $0.place == place }) {
                kept.append(existing)
                follow(existing, reached: reach != nil)
                continue
            }
            if let store = makePlaceStore(place, of: project, reached: reach) {
                kept.append(store)
            }
        }
        for gone in project.placeStores where !kept.contains(where: { $0 === gone }) { gone.close() }
        if let shown = project.shownPlace, !kept.contains(where: { $0 === shown }) { project.shownPlace = nil }
        if !kept.elementsEqual(project.placeStores, by: ===) { project.placeStores = kept }
    }

    /// The store of `place`, made over its server: live when the server answers, else from what this Mac last knew
    /// of the place; `nil` when it knew nothing.
    private func makePlaceStore(
        _ place: ProjectPlace,
        of project: ProjectStore,
        reached: (name: String, reach: ServerReach)?
    ) -> ProjectStore? {
        let name = reached?.name ?? machines.serverName(of: place.hostId)
        let root = place.path.path(percentEncoded: false)
        let cached = machines.caches[place.hostId]?.places.first { $0.root == root }
        let home = reached?.reach.home ?? cached.map { URL(filePath: $0.home, directoryHint: .isDirectory) }
        guard let name, let home, reached != nil || cached != nil, let link = machines.link(of: name),
            let placeServices = services.onServer(place.hostId, client: link.client, home: home, name: name)
        else { return nil }
        let store = ProjectStore(
            project: Project(root: place.path, name: project.project.name, projectId: project.project.projectId),
            services: placeServices,
            app: self
        )
        store.home = project
        if reached != nil {
            follow(store, reached: true)
        } else if let cached {
            store.showCached(cached)
        }
        return store
    }

    /// Reads `store` again when its machine answers again, and stops its watches while the machine does not.
    private func follow(_ store: ProjectStore, reached: Bool) {
        guard store.isPlaceLive != reached else { return }
        store.isPlaceLive = reached
        store.stopWatching()
        guard reached else {
            // What it shows now is what the window shows of the place until the machine answers.
            if let (id, _) = store.services.server { keepCache(of: id) }
            return
        }
        Task { [weak store] in
            // Re-check after await: the machine may have gone again, or the project closed.
            guard let store, store.isPlaceLive, !store.isClosed else { return }
            await store.load()
            guard store.isPlaceLive, !store.isClosed else { return }
            store.followPlaceList()
        }
    }
}

extension AppStore {
    /// Keeps what the open places on the server `id` list now, beside what was kept of its places not open.
    func keepCache(of id: HostID) {
        guard let cache = services.machineCache else { return }
        let stores = placeStores.filter { $0.services.server?.id == id }
        let snapshots = stores.compactMap { store in store.services.serverHome.map { store.snapshot(home: $0) } }
        let open = Set(snapshots.map(\.root))
        let others = machines.caches[id]?.places.filter { !open.contains($0.root) } ?? []
        let kept = MachineCache(places: snapshots + others)
        machines.caches[id] = kept
        Task { await cache.save(kept, for: id) }
    }

    /// Keeps what the open places of every server answering now list, before the app quits.
    func keepPlaceCaches() async {
        guard let cache = services.machineCache else { return }
        let ids = Set(placeStores.filter(\.isPlaceLive).compactMap { $0.services.server?.id })
        for id in ids {
            keepCache(of: id)
            if let kept = machines.caches[id] { await cache.save(kept, for: id) }
        }
    }
}

extension ProjectStore {
    /// Reads the place's workspaces again whenever its server tells that their list changed.
    func followPlaceList() {
        guard let (_, client) = services.server else { return }
        let changes = HostWorkspaceLists(client: client).changes()
        let key = PathKey.normalized(project.root)
        placeListWatch?.cancel()
        placeListWatch = Task { [weak self] in
            for await changed in changes {
                guard let self else { return }
                if changed == nil || changed.map(PathKey.normalized) == key { self.scheduleRefresh() }
            }
        }
    }
}
