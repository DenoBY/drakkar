import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// How the calls of connections on a machine went, for its clients: the `connections` topic tells each change of the
// machine's journal of calls, which the engine's gateway and the gateways of runs write.
extension HostEngine {
    /// How long the journal of calls stays quiet before its change is told.
    static let connectionCallsLatency = Duration.milliseconds(300)

    /// Tells the subscribers of `connections` of each call the journal notes, whoever made it; on a machine that
    /// cannot watch, only of the calls of the engine's own gateway.
    nonisolated func followConnectionCalls(watcher: (any FolderWatcher)?) {
        guard let journal = connections?.callJournal else { return }
        let folder = journal.deletingLastPathComponent()
        // A folder that is not there yet is not watched: it is made before the journal is written in it.
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let changes = watcher?.changes(under: folder, latency: Self.connectionCallsLatency)
        background.follow { [weak self] in
            await self?.primeConnectionCalls()
            guard let changes else { return }
            for await events in changes
            where events.contains(where: { $0.touches(journal) }) {
                guard let self else { return }
                await tellConnectionCalls()
            }
        }
    }

    /// Takes what the journal holds as told: a client gets it in the topic's snapshot.
    private func primeConnectionCalls() {
        connectionNews.toldCalls = connections?.callRecords() ?? [:]
    }

    /// Tells the subscribers of `connections` of each call the journal holds that they were not told of yet.
    func tellConnectionCalls() {
        guard let records = connections?.callRecords() else { return }
        for (name, record) in records.sorted(by: { $0.key < $1.key }) where connectionNews.toldCalls[name] != record {
            publish(.connectionCall(ConnectionCallNews(connection: name, record: record)), key: name)
        }
        connectionNews.toldCalls = records
    }

    /// The snapshot of `connections`: the last call of each connection.
    func connectionCallsSnapshot() -> JSONValue {
        let records = connections?.callRecords() ?? [:]
        let news = records.sorted(by: { $0.key < $1.key }).map {
            ConnectionCallNews(connection: $0.key, record: $0.value)
        }
        return (try? JSONValue(encoding: news)) ?? .null
    }

    /// The snapshot of `connectionSignIns`: the server's sign-ins as told.
    func connectionSignInsSnapshot() -> JSONValue {
        let states = connectionNews.toldSignIns.keys.sorted().compactMap { connectionNews.toldSignIns[$0] }
        return (try? JSONValue(encoding: states)) ?? .null
    }

    /// Tells the subscribers of `connectionSignIns` of each change of the server's sign-ins, whoever made it: the
    /// daemon's calls and renewals at once, a run's renewal through the watch of their folder.
    nonisolated func followSignIns(of store: ConnectionStore?, watcher: (any FolderWatcher)?) {
        guard let store else { return }
        let (triggers, trigger) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        background.follow {
            for await _ in store.changes { trigger.yield() }
        }
        if let folder = store.signIns.folder, let watcher {
            // A folder that is not there yet is not watched.
            try? FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let changes = watcher.changes(under: folder, latency: Self.connectionCallsLatency)
            background.follow {
                for await events in changes
                where events.contains(where: { $0.path.hasSuffix(".json") || $0.flags.contains(.mustRescan) }) {
                    trigger.yield()
                }
            }
        }
        // One teller at a time: two would tell what each read, the older last.
        background.follow { [weak self] in
            await self?.tellSignIns(of: store, quietly: true)
            for await _ in triggers {
                guard let self else { return }
                await tellSignIns(of: store, quietly: false)
            }
        }
    }

    /// Tells the subscribers of `connectionSignIns` of each sign-in that changed since they were last told; `quietly`
    /// only takes them as told, for a client to get in the topic's snapshot.
    private func tellSignIns(of store: ConnectionStore, quietly: Bool) async {
        let states = Dictionary(
            await store.signInStates().map { ($0.connection, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let told = connectionNews.toldSignIns
        if !quietly {
            for name in Set(states.keys).union(told.keys).sorted() where states[name] != told[name] {
                publish(.connectionSignIn(states[name] ?? .none(of: name)), key: name)
            }
        }
        connectionNews.toldSignIns = states
    }
}
