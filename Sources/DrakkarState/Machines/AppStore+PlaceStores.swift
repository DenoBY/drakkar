import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The stores of the projects' places on servers: one per place whose machine answered this run, made over that
/// machine's host and shown in the tab of the project's store; a project that lives only on a server has its tab's
/// own store there.
extension AppStore {
    /// The stores of the servers' places of the open projects, the tab's own of a project that lives only on a server
    /// first.
    package var placeStores: [ProjectStore] {
        projects.flatMap { project in (project.isServerPlace ? [project] : []) + project.placeStores }
    }

    /// Opens and follows the servers' places of the open projects as their machines answer and stop answering.
    func followPlaces() {
        machines.delegate = self
        let cache = services.machineCache
        tasks.append(
            Task { [weak self] in
                guard let self else { return }
                await machines.serversLoaded()
                let servers = machines.servers.compactMap { $0.hostId.map(HostID.init(rawValue:)) }
                for id in servers {
                    guard let kept = await cache?.load(id) else { continue }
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
        )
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
        // The place of the tab's own store is not another place: a project that lives only on a server follows its
        // server the way the stores of its places do.
        let own = project.place
        if project.isServerPlace {
            takeCurrentClient(project)
            follow(project, reached: reach(of: own) != nil)
        }
        let wanted = places(ofProjectAt: project.project.root).filter { $0.hostId != own.hostId }
        var kept: [ProjectStore] = []
        for place in wanted {
            let reach = reach(of: place)
            if let existing = project.placeStores.first(where: { $0.place == place }) {
                kept.append(existing)
                takeCurrentClient(existing)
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
        if let waiting = project.placeToShow, !wanted.contains(where: { $0.hostId == waiting }) {
            project.placeToShow = nil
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
        guard let (id, client) = store.services.server, let current = currentClient(of: id), current !== client,
            let server = serverServices(for: store.place)
        else { return }
        // The notes the old client did not bring to the server wait on this Mac, and go through the new one with
        // those written while the server did not answer.
        for review in ([store] + store.members).compactMap(\.review) { review.holdUntaken() }
        store.take(server.services)
        // Its watches and the following of its list went through the old client.
        store.isPlaceLive = false
        store.stopWatching()
        // The host learns through the new client where the agents of its panes work.
        placeServerAgents()
    }

    /// Shows the place the tab of `project` showed when Drakkar quit, once its store is made and the project restored.
    func showWaitingPlace(of project: ProjectStore) {
        guard let waiting = project.placeToShow, project.layoutToRestore == nil,
            let store = project.placeStores.first(where: { $0.place.hostId == waiting })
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
        guard let server = serverServices(for: place) else { return nil }
        let cached = server.cached
        let store = ProjectStore(
            project: Project(root: place.path, name: project.project.name, projectId: project.project.projectId),
            services: server.services,
            app: self
        )
        store.home = project
        store.layoutToRestore = project.takePlaceLayout(on: place.hostId, at: place.path)
        store.cachedHeldNotes = cached?.heldNotes
        if reached != nil {
            follow(store, reached: true)
        } else if let cached {
            store.showCached(cached)
            // Its tabs show in the strip, grey; their panes start once the server answers.
            if let saved = store.layoutToRestore { store.restore(saved, startingPanes: false) }
        }
        return store
    }

    /// Reads `store` again when its machine answers again, and stops its watches while the machine does not.
    private func follow(_ store: ProjectStore, reached: Bool) {
        guard store.isPlaceLive != reached else { return }
        store.isPlaceLive = reached
        // What its server lists once it answers again comes anew.
        if !reached, store.sessionsListed { store.sessionsListed = false }
        store.stopWatching()
        guard reached else {
            // What it shows now is what the window shows of the place until the machine answers.
            if let (id, _) = store.services.server { keepCache(of: id) }
            return
        }
        // Its agents' hooks drive its panes from now on; the following asks again across the server's absences.
        if let (id, client) = store.services.server { followServerAgents(of: id, client: client) }
        Task { [weak self, weak store] in
            // Re-check after await: the machine may have gone again, or the project closed.
            guard let store, store.isPlaceLive, !store.isClosed else { return }
            await self?.readPlacePreferences(of: store)
            guard store.isPlaceLive, !store.isClosed else { return }
            store.takeSavedPreferences()
            await store.load()
            guard store.isPlaceLive, !store.isClosed else { return }
            // The tabs the place had when Drakkar quit, once it lists its workspaces; those shown while the server did
            // not answer start now.
            if let saved = store.layoutToRestore {
                store.restore(saved)
            } else {
                store.startWaitingPanes()
            }
            store.followPlaceList()
            await store.placeAnswers()
        }
    }
}

extension AppStore {
    /// Keeps what the open places on the server `id` list now, beside what was kept of its places not open.
    ///
    /// - Parameters:
    ///   - id: The server.
    ///   - closing: Stores of its places that close, which the open projects may no longer list.
    func keepCache(of id: HostID, closing: [ProjectStore] = []) {
        guard let cache = services.machineCache else { return }
        let listed = placeStores.filter { store in !closing.contains { $0 === store } }
        let stores = (listed + closing).filter { $0.services.server?.id == id }
        let snapshots = stores.compactMap { store in store.services.serverHome.map { store.snapshot(home: $0) } }
        let open = Set(snapshots.map(\.root))
        let others = machines.caches[id]?.places.filter { !open.contains($0.root) } ?? []
        var kept = machines.caches[id] ?? MachineCache()
        kept.places = snapshots + others
        machines.caches[id] = kept
        Task { await cache.save(kept, for: id) }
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
        let ids = Set(places.filter { $0.review?.heldBase != nil }.compactMap { $0.services.server?.id })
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
            store.review?.holdUntaken()
        }
    }

    /// Keeps what the open places of every server answering now list, and the notes held for those that do not,
    /// before the app quits.
    func keepPlaceCaches() async {
        guard let cache = services.machineCache else { return }
        let pending = Set(cacheWrites.keys)
        for write in cacheWrites.values { write.cancel() }
        cacheWrites.removeAll()
        let kept = placeStores.filter { $0.isPlaceLive || $0.review?.heldBase != nil }
        // What waited a moment to be kept, such as how far the notices were read, is kept now too.
        let ids = Set(kept.compactMap { $0.services.server?.id }).union(pending)
        for id in ids {
            keepCache(of: id)
            if let kept = machines.caches[id] { await cache.save(kept, for: id) }
        }
    }
}

extension ProjectStore {
    /// Reads the place's workspaces again whenever its server tells that their list changed, and has the app answer the
    /// server's Deletes (``AppStore/followServerDeletes(of:client:)``).
    func followPlaceList() {
        guard let (host, client) = services.server else { return }
        app?.followServerDeletes(of: host, client: client)
        app?.followAgentSettings(of: host, client: client)
        app?.followServerStarts(of: host, client: client)
        let changes = HostWorkspaceLists(client: client).changes()
        let key = PathKey.normalized(project.root)
        placeListWatch.forEach { $0.cancel() }
        let lists = Task { [weak self] in
            for await changed in changes {
                guard let self else { return }
                if changed == nil || changed.map(PathKey.normalized) == key { self.watch.scheduleRefresh() }
            }
        }
        placeListWatch = [lists]
    }
}

extension AppStore {
    /// Follows what the server `host` tells of its Deletes and its trash through `client`, once per client: the places
    /// of one server share it, and each ask before folders go is answered once, by the place it is about.
    ///
    /// A client that follows the lists is asked by the server's Deletes: one that never answered would hold each of
    /// them for the server's whole wait.
    func followServerDeletes(of host: HostID, client: HostClient) {
        if let following = serverDeleteFollowing[host], following.client === client { return }
        serverDeleteFollowing[host]?.task.cancel()
        let deletes = HostWorkspaceDeletes(client: client)
        let news = deletes.news()
        let task = Task { [weak self] in
            for await told in news {
                if let self {
                    await self.take(told, from: deletes, on: host)
                } else if case .delete(.retiring(let retiring)) = told {
                    // The app is gone: the server waits all the same.
                    await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
                }
            }
        }
        serverDeleteFollowing[host] = (client, task)
    }

    /// Takes what the server `host` tells of its Deletes and its trash.
    private func take(_ told: HostWorkspaceDeletes.News, from deletes: HostWorkspaceDeletes, on host: HostID) async {
        switch told {
        case .purged(let purge):
            // A purge the server ran by itself ends the Undo of its Deletes here too.
            trash.took(purge)
        case .delete(.ended(let ended)):
            // Only the place whose Review asked takes it.
            for place in placeStores where place.services.server?.id == host {
                await takePlace(ended, of: place)
            }
        case .delete(.retiring(let retiring)):
            // Answered at once, in its own task: the server waits for it while the end of an earlier Delete is shown.
            Task { await self.answerServer(retiring, from: deletes, on: host) }
        }
    }

    /// Answers the server `host` before the folders of a Delete there go, once: the place's own Delete as the window's
    /// own, kept for what only the window knows; any other by retiring the tabs of the place it is about.
    private func answerServer(_ retiring: DeleteRetiring, from deletes: HostWorkspaceDeletes, on host: HostID) async {
        let places = placeStores.filter { $0.services.server?.id == host && !$0.isClosed }
        for place in places where place.review?.askedInHost.contains(retiring.delete ?? UUID()) == true {
            if await answerPlace(retiring, of: place) { return }
        }
        let key = PathKey.normalized(retiring.project)
        // Re-check after await: the place may have closed meanwhile; the server waits all the same.
        if let place = places.first(where: { PathKey.normalized($0.project.root) == key }), !place.isClosed {
            retire(Set(retiring.folders.map(PathKey.normalized)), batch: retiring.batch, in: place)
        }
        await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
    }
}

extension AppStore: MachineStoreDelegate {
    func reachChanged() {
        syncAllPlaces()
        moveServerPanesToCurrentClients()
        connectionsSync?.reachChanged()
        serverCalls.sync()
        replicas.refresh()
        hostNotices.sync()
        syncInboxMachines()
        syncAutomationMachines()
        moveCleanup.reachChanged()
        sharedFiles.reachChanged()
        agentProxy?.reachChanged()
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
    }

    func serverRemoved(_ server: SavedServer) {
        agentProxy?.removed(server)
        connectionsSync?.removed(server.name)
    }

    func hostReplaced(_ old: HostID) {
        forgetPlaces(on: old)
    }
}
