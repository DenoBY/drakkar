import DrakkarModel
import DrakkarProtocol
import Foundation

/// The notices of one machine's host as they come: its `notices` topic, and `notices.list` after the place this Mac
/// knows of, after each change and each connect.
///
/// What a listing brings that the host posted before the connection's handshake happened while this Mac was not
/// connected: it is ``Delivery/missed``. What it posted since is ``Delivery/live``, and so is everything after a drop
/// shorter than ``shortDrop``: the user was away for no time. The place listed up to goes to ``onPosition`` to be kept
/// for the next run.
final class NoticeFeed {
    /// The longest drop after which what the host posted meanwhile still shows as it comes, not as a summary.
    static let shortDrop: TimeInterval = 60
    /// How often the feed notes that its host is still connected, to tell how long a drop lasted.
    static let heartbeat = Duration.seconds(5)
    private static let log = DrakkarLog(.system)

    /// What one listing changed.
    struct Delivery: Sendable, Hashable {
        /// The notices posted while this Mac looked, oldest first.
        var live: [HostNotice] = []
        /// The notices posted while this Mac was not connected, oldest first.
        var missed: [HostNotice] = []
        /// The notices this Mac knew of that stand no more.
        var dismissed: [HostNotice] = []
        var seenElsewhere: Set<String> = []
        /// True when the listing told every notice standing: nothing is known to be missed since this Mac last looked.
        var complete = false
    }

    let host: HostID
    let client: HostClient
    /// Gets each listing's change.
    private let onDelivery: (Delivery) -> Void
    private let onShown: (NoticeShown) -> Void
    /// Gets the place listed up to after each listing that moved it.
    private let onPosition: (NoticePosition) -> Void
    private var ledger: NoticeLedger
    private var tasks: [Task<Void, Never>] = []
    private var listing: Task<Void, Never>?
    private var listsAgain = false
    private var dismissedHere: Set<UUID> = []
    /// How long each drop of the connection lasted, as this Mac saw it.
    private var drops = DropWatch()
    /// The current moment.
    private let now: () -> Date

    /// - Parameters:
    ///   - host: The machine.
    ///   - client: The client of its host.
    ///   - position: The place listed up to in an earlier run; `nil` takes what stands as known.
    ///   - now: The current moment.
    ///   - onDelivery: Gets each listing's change.
    ///   - onShown: Gets what a device put before the user, maybe before the listing with its notice.
    ///   - onPosition: Gets the place listed up to after each listing that moved it.
    init(
        host: HostID,
        client: HostClient,
        position: NoticePosition?,
        now: @escaping () -> Date = Date.init,
        onDelivery: @escaping (Delivery) -> Void,
        onShown: @escaping (NoticeShown) -> Void,
        onPosition: @escaping (NoticePosition) -> Void
    ) {
        self.host = host
        self.client = client
        ledger = NoticeLedger(position: position)
        self.now = now
        self.onDelivery = onDelivery
        self.onShown = onShown
        self.onPosition = onPosition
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
                for await _ in await client.connections() {
                    await self?.lookAtConnection()
                    self?.list()
                }
            }
        )
        tasks.append(
            Task { [weak self] in
                for await delivery in deliveries {
                    if case .event(let event) = delivery, case .noticeShown(let shown) = event.body {
                        self?.onShown(shown)
                    } else {
                        self?.list()
                    }
                }
            }
        )
        tasks.append(
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.lookAtConnection()
                    try? await Task.sleep(for: Self.heartbeat)
                }
            }
        )
    }

    /// Notes that the host is connected now, and through which handshake.
    private func lookAtConnection() async {
        guard case .connected(let result, .compatible) = await client.state else { return }
        drops.saw(result.hostTime, at: now())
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
        dismissedHere.formUnion(ids)
        Task {
            do {
                try await notices.dismiss(ids)
            } catch {
                dismissedHere.subtract(ids)
                Self.log.error("Dismissing notices on the host failed", error: error)
            }
        }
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
        drops.saw(result.hostTime, at: now())
        let position = ledger.position
        let listing: HostNoticeList.Listing
        do {
            listing = try await HostNoticeList(client: client).standing(after: position)
        } catch {
            // The next change or connect lists again.
            if !Task.isCancelled { Self.log.error("Listing notices failed", error: error) }
            return
        }
        // Re-check after await: the feed may have stopped meanwhile.
        guard !Task.isCancelled, let change = ledger.take(listing) else { return }
        if ledger.position != position, let moved = ledger.position { onPosition(moved) }
        guard !change.isEmpty else { return }
        let afterShortDrop = drops.isAfterShortDrop(result.hostTime)
        var delivery = Self.delivery(of: change, connectedAt: result.hostTime, afterShortDrop: afterShortDrop)
        delivery.seenElsewhere.formUnion(change.seen.filter { dismissedHere.remove($0.id) == nil }.map(\.agentID))
        delivery.seenElsewhere.subtract(change.posted.compactMap(\.agentID))
        onDelivery(delivery)
    }

    /// The change of a listing as this Mac takes it: what the host posted before the connection's handshake was
    /// missed, unless the drop before it was short.
    static func delivery(
        of change: NoticeLedger.Change,
        connectedAt: Timestamp,
        afterShortDrop: Bool = false
    ) -> Delivery {
        Delivery(
            live: change.posted.filter { afterShortDrop || $0.at >= connectedAt },
            missed: change.posted.filter { !afterShortDrop && $0.at < connectedAt },
            dismissed: change.dismissed,
            complete: change.complete
        )
    }
}

/// How long the drops of one host's connection lasted, as this Mac saw them: each handshake is a connection, and one
/// seen within ``NoticeFeed/shortDrop`` of the last sight of the one before came after a short drop.
struct DropWatch: Sendable, Hashable {
    /// The handshake seen last, and when it was last seen.
    private var connection: Timestamp?
    private var lastSeen: Date?
    /// The handshakes that came after a short drop.
    private var short: Set<Timestamp> = []

    /// The host is connected through the handshake of `connection`, at `moment`.
    mutating func saw(_ connection: Timestamp, at moment: Date) {
        if connection != self.connection {
            if self.connection != nil, let lastSeen, moment.timeIntervalSince(lastSeen) < NoticeFeed.shortDrop {
                short.insert(connection)
            }
            self.connection = connection
        }
        lastSeen = moment
    }

    /// True when the handshake of `connection` came after a short drop; the first of a run never does.
    func isAfterShortDrop(_ connection: Timestamp) -> Bool {
        short.contains(connection)
    }
}
