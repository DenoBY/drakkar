import DrakkarModel
import DrakkarProtocol
import Foundation

/// The notices of one machine's host as they come: its `notices` topic, and `notices.list` after the place this Mac
/// knows of, after each change and each connect.
///
/// What a listing brings that the host posted before the connection's handshake happened while this Mac was not
/// connected: it is ``Delivery/missed``. What it posted since is ``Delivery/live``. The place listed up to goes to
/// ``onPosition`` to be kept for the next run.
final class NoticeFeed {
    /// What one listing changed.
    struct Delivery: Sendable, Hashable {
        /// The notices posted while this Mac looked, oldest first.
        var live: [HostNotice] = []
        /// The notices posted while this Mac was not connected, oldest first.
        var missed: [HostNotice] = []
        /// The notices this Mac knew of that stand no more.
        var dismissed: [HostNotice] = []
        /// True when the listing told every notice standing: nothing is known to be missed since this Mac last looked.
        var complete = false
    }

    let host: HostID
    let client: HostClient
    /// Gets each listing's change.
    var onDelivery: ((Delivery) -> Void)?
    /// Gets the place listed up to after each listing that moved it.
    var onPosition: ((NoticePosition) -> Void)?
    private var ledger: NoticeLedger
    private var tasks: [Task<Void, Never>] = []
    private var listing: Task<Void, Never>?
    private var listsAgain = false

    /// - Parameters:
    ///   - host: The machine.
    ///   - client: The client of its host.
    ///   - position: The place listed up to in an earlier run; `nil` takes what stands as known.
    init(host: HostID, client: HostClient, position: NoticePosition?) {
        self.host = host
        self.client = client
        ledger = NoticeLedger(position: position)
    }

    /// The notices standing as last listed, oldest first.
    var standing: [HostNotice] {
        ledger.notices
    }

    /// Follows the host's notices until ``stop()``.
    func start() {
        guard tasks.isEmpty else { return }
        let client = client
        let deliveries = client.follow([.notices], afterLag: .fromSnapshots)
        tasks.append(
            Task { [weak self] in
                for await _ in await client.connections() { self?.list() }
            }
        )
        tasks.append(Task { [weak self] in for await _ in deliveries { self?.list() } })
    }

    /// Stops following; a listing under way ends without a word.
    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        listing?.cancel()
        listing = nil
    }

    /// Lists what changed now, and waits until that listing, and any it called for, ended.
    func listed() async {
        list()
        while let current = listing { await current.value }
    }

    /// Dismisses notices on the host, so every client drops them; a failure leaves them standing.
    func dismiss(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let notices = HostNotices(client: client)
        Task { try? await notices.dismiss(ids) }
    }

    /// Lists what changed after the place known, once at a time: a change during a listing lists once more after it.
    private func list() {
        guard listing == nil else {
            listsAgain = true
            return
        }
        listing = Task { [weak self] in
            await self?.listOnce()
            guard let self, !Task.isCancelled else { return }
            listing = nil
            if listsAgain {
                listsAgain = false
                list()
            }
        }
    }

    private func listOnce() async {
        guard case .connected(let result, .compatible) = await client.state else { return }
        let position = ledger.position
        guard let listing = try? await HostNoticeList(client: client).standing(after: position) else { return }
        // Re-check after await: the feed may have stopped meanwhile.
        guard !Task.isCancelled, let change = ledger.take(listing) else { return }
        if ledger.position != position, let moved = ledger.position { onPosition?(moved) }
        guard !change.isEmpty else { return }
        onDelivery?(Self.delivery(of: change, connectedAt: result.hostTime))
    }

    /// The change of a listing as this Mac takes it: what the host posted before the connection's handshake was
    /// missed.
    static func delivery(of change: NoticeLedger.Change, connectedAt: Timestamp) -> Delivery {
        Delivery(
            live: change.posted.filter { $0.at >= connectedAt },
            missed: change.posted.filter { $0.at < connectedAt },
            dismissed: change.dismissed,
            complete: change.complete
        )
    }
}
