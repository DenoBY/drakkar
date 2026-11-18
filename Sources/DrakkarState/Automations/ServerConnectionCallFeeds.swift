import DrakkarModel
import DrakkarProtocol
import Foundation

/// The calls of connections on each server whose host answers, as they end: each goes into this Mac's journal of
/// calls (``ConnectionsStore/noteServerCalls(_:on:)``), so a server's call shows in its card and is told as this Mac's.
final class ServerConnectionCallFeeds {
    weak var app: AppStore?
    private var feeds: [String: Feed] = [:]
    private var isStarted = false

    /// One server's following, over the client it was started on.
    private struct Feed {
        var client: HostClient
        var task: Task<Void, Never>
    }

    /// Follows the servers that answer, once the connections' files are read and their names settled.
    func start() {
        isStarted = true
        sync()
    }

    /// Stops every following, before the app quits.
    func stop() {
        isStarted = false
        feeds.values.forEach { $0.task.cancel() }
        feeds = [:]
    }

    /// Follows the servers that answer now, and stops following those that do not or were renamed.
    func sync() {
        guard isStarted, let app else { return }
        var wanted: [String: HostClient] = [:]
        for name in app.machines.reached.keys {
            if let link = app.machines.link(of: name) { wanted[name] = link.client }
        }
        for (name, feed) in feeds where wanted[name] !== feed.client {
            feed.task.cancel()
            feeds[name] = nil
        }
        for (name, client) in wanted where feeds[name] == nil {
            let calls = HostConnections(client: client).calls()
            let task = Task { [weak self] in
                for await news in calls {
                    await self?.take(news, from: name)
                }
            }
            feeds[name] = Feed(client: client, task: task)
        }
    }

    private func take(_ news: [ConnectionCallNews], from server: String) async {
        var calls: [String: ConnectionCallRecord] = [:]
        for item in news {
            calls[item.connection] = ConnectionCallRecord(at: item.at.date, failure: item.failure, caller: item.caller)
        }
        // A server renamed or gone since is followed under its new name, or not at all.
        guard let app, feeds[server] != nil else { return }
        await app.connections.noteServerCalls(calls, on: server)
    }
}
