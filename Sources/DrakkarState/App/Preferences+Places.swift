import DrakkarModel
import DrakkarProtocol
import Foundation

/// The one way to a server's preferences of its places: every place there reads, changes and follows them through
/// the same storage, so a read sends first what any place of the server changed, and nothing waits in another's.
struct ServerPreferences {
    /// The client the storage reaches the server through.
    let client: HostClient
    let storage: any ProjectPreferencesStorage
    /// Reads them again whenever another client or a sync changed them there; `nil` until the server first answered.
    var following: Task<Void, Never>?
}

/// What a server keeps about the projects' places there: read from it when it answers, followed while it does, and
/// changed there, so its agents and its replicas go by the same.
extension Preferences {
    /// Keeps `entry` of a server's place on its server.
    func rememberOnServer(_ entry: ProjectPreferences, of place: (id: HostID, store: ProjectStore)) {
        let key = PathKey.normalized(entry.root)
        var entries = placePreferences[place.id] ?? []
        let previous = entries.last { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: entry.root)
        entries.removeAll { PathKey.normalized($0.root) == key }
        if !entry.isEmpty { entries.append(entry) }
        placePreferences[place.id] = entries
        var kept = entry
        // The host finds the entry by the root it is kept under.
        kept.root = previous.root
        preferencesStorage(of: place.store)?.keep(kept, previous: previous)
    }

    /// Reads what the server of `place` keeps about its places, before the place reads its own, and follows its
    /// changes from then on.
    func readPlacePreferences(of place: ProjectStore) async {
        guard let (id, _) = place.services.server, let storage = preferencesStorage(of: place) else { return }
        if serverPreferences[id]?.following == nil {
            let changes = storage.changes()
            serverPreferences[id]?.following = Task { [weak self] in
                for await _ in changes { await self?.reloadPlacePreferences(of: id, from: storage) }
            }
        }
        await reloadPlacePreferences(of: id, from: storage)
    }

    /// Sends what waits to go to the preferences of the machine of `store` and returns once it is there.
    func flushPreferences(of store: ProjectStore) async {
        if store.services.server == nil {
            await storage?.flush()
        } else {
            await preferencesStorage(of: store)?.flush()
        }
    }

    /// Sends what waits to go to the preferences of the servers that answer and returns once it is there, before the
    /// app quits; what waits for a server known offline stays unsent, as when its call fails.
    func flushServerPreferences() async {
        let kept = serverPreferences.values
        for server in kept {
            server.following?.cancel()
            guard machines.isReached(through: server.client) else { continue }
            await server.storage.flush()
        }
    }

    /// The storage of the preferences on the server of `place`: the first place's of the server, kept until a place
    /// of the server's current client asks, which takes over what waits in it.
    private func preferencesStorage(of place: ProjectStore) -> (any ProjectPreferencesStorage)? {
        guard let (id, client) = place.services.server else { return nil }
        // A place made before its server's link was replaced keeps an old client: it goes through the kept storage.
        if let kept = serverPreferences[id], kept.client === client || delegate?.currentClient(of: id) !== client {
            return kept.storage
        }
        guard let storage = place.services.preferences else { return nil }
        if let kept = serverPreferences[id] {
            kept.following?.cancel()
            kept.storage.handOver(to: storage)
        }
        serverPreferences[id] = ServerPreferences(client: client, storage: storage)
        return storage
    }

    /// Reads what the server `id` keeps about its places; a change made here meanwhile wins, and a read that fails
    /// leaves what was read before.
    private func reloadPlacePreferences(of id: HostID, from storage: any ProjectPreferencesStorage) async {
        while true {
            let before = placePreferences[id]
            let read = await storage.load()
            // Re-check after await: a change made meanwhile went out after the read began.
            guard placePreferences[id] == before else { continue }
            guard let read else {
                return DrakkarLog(.app)
                    .error("Reading a server's preferences failed; they stay as they are")
            }
            placePreferences[id] = read
            for place in delegate?.placeStores ?? [] where place.services.server?.id == id {
                for store in [place] + place.members { store.takeSavedPreferences() }
            }
            return
        }
    }
}
