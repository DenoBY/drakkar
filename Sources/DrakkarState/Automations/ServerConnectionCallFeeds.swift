import DrakkarModel
import DrakkarProtocol
import Foundation

/// The calls of connections on this Mac and on each server whose host answers, as they end.
///
/// This Mac's engine tells the calls its journal holds, whoever made them (``ConnectionCallLog/take(_:)``). A
/// server's go into that journal (``ConnectionCallLog/noteServerCalls(_:on:)``), so a server's call shows in its card
/// and is told as this Mac's. The server's own sign-ins to MCP servers come the same way
/// (``ConnectionSignInsStore/take(_:from:)``).
final class ServerConnectionCallFeeds {
    weak var app: (any ServerConnectionCallsApp)?
    private var feeds: [String: Feed] = [:]
    private var thisMac: Task<Void, Never>?
    private var isStarted = false

    /// One server's following, over the client it was started on.
    private struct Feed {
        var client: HostClient
        var task: Task<Void, Never>
        var signIns: Task<Void, Never>

        func cancel() {
            task.cancel()
            signIns.cancel()
        }
    }

    /// Follows this Mac and the servers that answer, once the connections' files are read and their names settled.
    func start() {
        isStarted = true
        if thisMac == nil, let client = app?.machines.thisMac.client {
            let batches = HostConnections(client: client).callBatches()
            thisMac = Task { [weak self] in
                for await batch in batches {
                    await self?.app?.connections.callLog.take(batch)
                }
            }
        }
        sync()
    }

    /// Stops every following, before the app quits.
    func stop() {
        isStarted = false
        thisMac?.cancel()
        thisMac = nil
        feeds.values.forEach { $0.cancel() }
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
            feed.cancel()
            feeds[name] = nil
        }
        for (name, client) in wanted where feeds[name] == nil {
            let calls = HostConnections(client: client).calls()
            let task = Task { [weak self] in
                for await news in calls {
                    await self?.take(news, from: name)
                }
            }
            let changes = HostConnections(client: client).signInChanges()
            let signIns = Task { [weak self] in
                for await news in changes {
                    guard let self, feeds[name] != nil else { return }
                    self.app?.connections.signIns.take(news, from: name)
                }
            }
            feeds[name] = Feed(client: client, task: task, signIns: signIns)
        }
    }

    private func take(_ news: [ConnectionCallNews], from server: String) async {
        var calls: [String: ConnectionCallRecord] = [:]
        for item in news {
            calls[item.connection] = ConnectionCallRecord(at: item.at.date, failure: item.failure, caller: item.caller)
        }
        // A server renamed or gone since is followed under its new name, or not at all.
        guard let app, feeds[server] != nil else { return }
        await app.connections.callLog.noteServerCalls(calls, on: server)
    }
}
