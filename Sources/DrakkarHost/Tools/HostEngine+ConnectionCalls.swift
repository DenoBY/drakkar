import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// How the calls of connections on a server went, for its clients: the `connections` topic tells each change of the
// machine's journal of calls, which the daemon's gateway and the gateways of runs write.
extension HostEngine {
    /// How long the journal of calls stays quiet before its change is told.
    static let connectionCallsLatency = Duration.milliseconds(300)

    /// The machine's journal of calls: only a server's host keeps one, in its machine's state folder.
    nonisolated var connectionCalls: ServerConnectionCalls? {
        guard connectionStore != nil, let folder = automationParts?.folder else { return nil }
        return ServerConnectionCalls(inMachineFolder: folder, log: platform.log.in(.automations))
    }

    /// Tells the subscribers of `connections` of each call the journal notes, whoever made it; on a machine that
    /// cannot watch, only of the calls of the daemon's own gateway.
    nonisolated func followConnectionCalls(watcher: (any FolderWatcher)?) {
        guard let journal = connectionCalls else { return }
        // A folder that is not there yet is not watched: it is made before the journal is written in it.
        try? FileManager.default.createDirectory(
            at: journal.folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let changes = watcher?.changes(under: journal.folder, latency: Self.connectionCallsLatency)
        Task { [weak self] in
            await self?.primeConnectionCalls()
            guard let changes else { return }
            for await events in changes where events.contains(where: journal.isJournal) {
                guard let self else { return }
                await tellConnectionCalls()
            }
        }
    }

    /// Takes what the journal holds as told: a client gets it in the topic's snapshot.
    private func primeConnectionCalls() {
        toldConnectionCalls = connectionCalls?.records() ?? [:]
    }

    /// Tells the subscribers of `connections` of each call the journal holds that they were not told of yet.
    func tellConnectionCalls() {
        guard let records = connectionCalls?.records() else { return }
        for (name, record) in records.sorted(by: { $0.key < $1.key }) where toldConnectionCalls[name] != record {
            let news = ConnectionCallNews(connection: name, record: record)
            guard let payload = try? JSONValue(encoding: news) else { continue }
            publish(.connections, key: name, kind: ConnectionCallNews.kind, payload: payload)
        }
        toldConnectionCalls = records
    }

    /// The topic's snapshot: the last call of each connection.
    func connectionCallsSnapshot() -> JSONValue {
        let records = connectionCalls?.records() ?? [:]
        let news = records.sorted(by: { $0.key < $1.key }).map {
            ConnectionCallNews(connection: $0.key, record: $0.value)
        }
        return (try? JSONValue(encoding: news)) ?? .null
    }
}
