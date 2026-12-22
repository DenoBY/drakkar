import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// How the calls of connections on a machine went, for its clients: the `connections` topic tells each change of the
// machine's journal of calls, which the engine's gateway and the gateways of runs write.
extension EngineConnections {
    /// How long the journal of calls stays quiet before its change is told.
    static let callsLatency = Duration.milliseconds(300)

    /// Tells the subscribers of `connections` of each call the journal notes, whoever made it; on a machine that
    /// cannot watch, only of the calls of the engine's own gateway.
    static func followCalls(for engine: some ConnectionsEngine, watcher: (any FolderWatcher)?) {
        guard let journal = engine.connectionsBook?.callJournal else { return }
        let folder = journal.deletingLastPathComponent()
        // A folder that is not there yet is not watched: it is made before the journal is written in it.
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let changes = watcher?.changes(under: folder, latency: callsLatency)
        engine.background.follow { [weak engine] in
            await engine?.isolated { $0.connections.primeCalls(on: $0) }
            guard let changes else { return }
            for await events in changes
            where events.contains(where: { $0.touches(journal) }) {
                guard let engine else { return }
                await engine.isolated { $0.connections.tellCalls(on: $0) }
            }
        }
    }

    /// Takes what the journal holds as told: a client gets it in the topic's snapshot.
    private func primeCalls(on engine: isolated some ConnectionsEngine) {
        toldCalls = engine.connectionsBook?.callRecords() ?? [:]
    }

    /// Tells the subscribers of `connections` of each call the journal holds that they were not told of yet.
    func tellCalls(on engine: isolated some ConnectionsEngine) {
        guard let records = engine.connectionsBook?.callRecords() else { return }
        for (name, record) in records.sorted(by: { $0.key < $1.key }) where toldCalls[name] != record {
            engine.publish(.connectionCall(ConnectionCallNews(connection: name, record: record)), key: name)
        }
        toldCalls = records
    }

    /// The snapshot of `connections`: the last call of each connection.
    func callsSnapshot(on engine: isolated some ConnectionsEngine) -> JSONValue {
        let records = engine.connectionsBook?.callRecords() ?? [:]
        let news = records.sorted(by: { $0.key < $1.key }).map {
            ConnectionCallNews(connection: $0.key, record: $0.value)
        }
        return (try? JSONValue(encoding: news)) ?? .null
    }

    /// The snapshot of `connectionSignIns`: the server's sign-ins as told.
    var signInsSnapshot: JSONValue {
        let states = toldSignIns.keys.sorted().compactMap { toldSignIns[$0] }
        return (try? JSONValue(encoding: states)) ?? .null
    }

    /// Tells the subscribers of `connectionSignIns` of each change of the server's sign-ins, whoever made it: the
    /// daemon's calls and renewals at once, a run's renewal through the watch of their folder.
    static func followSignIns(
        of store: ConnectionStore?,
        for engine: some ConnectionsEngine,
        watcher: (any FolderWatcher)?
    ) {
        guard let store else { return }
        let (triggers, trigger) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        engine.background.follow {
            for await _ in store.changes { trigger.yield() }
        }
        if let folder = store.signIns.folder, let watcher {
            // A folder that is not there yet is not watched.
            try? FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let changes = watcher.changes(under: folder, latency: callsLatency)
            engine.background.follow {
                for await events in changes
                where events.contains(where: { $0.path.hasSuffix(".json") || $0.flags.contains(.mustRescan) }) {
                    trigger.yield()
                }
            }
        }
        // One teller at a time: two would tell what each read, the older last.
        engine.background.follow { [weak engine] in
            await engine?.isolated { await $0.connections.tellSignIns(of: store, quietly: true, on: $0) }
            for await _ in triggers {
                guard let engine else { return }
                await engine.isolated { await $0.connections.tellSignIns(of: store, quietly: false, on: $0) }
            }
        }
    }

    /// Tells the subscribers of `connectionSignIns` of each sign-in that changed since they were last told; `quietly`
    /// only takes them as told, for a client to get in the topic's snapshot.
    private func tellSignIns(of store: ConnectionStore, quietly: Bool, on engine: isolated some ConnectionsEngine) async
    {
        let states = Dictionary(
            await store.signInStates().map { ($0.connection, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let told = toldSignIns
        if !quietly {
            for name in Set(states.keys).union(told.keys).sorted() where states[name] != told[name] {
                engine.publish(.connectionSignIn(states[name] ?? .none(of: name)), key: name)
            }
        }
        toldSignIns = states
    }
}
