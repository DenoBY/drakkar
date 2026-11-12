import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The notices of every machine's host in the window: this Mac's and each server's, one feed each.
///
/// An agent's notice its host posts while this Mac looks shows as the window showed its own: in the stack, a banner,
/// or the history, by the same settings and with the pane's words. What a server posted while this Mac was away is
/// told as one summary (``onAway``). A notice the user answers here, by closing it, acting on it or opening its tab,
/// is dismissed on its host, so every other client drops it too; one dismissed there leaves the window here.
package final class HostNoticeRelay {
    /// A notice of a machine: its host and its id there.
    struct Key: Hashable {
        var host: HostID
        var id: UUID
    }

    /// An agent's notice that came before the pane took the event it tells of: it waits for the pane's status.
    struct Held {
        var key: Key
        var kind: AgentStateNotice.Kind
        var until: Task<Void, Never>
    }

    weak var app: AppStore?
    /// Gets what each server posted while this Mac was not connected, as one summary.
    package var onAway: ((HostID, NoticeSummary) -> Void)?
    /// How long an agent's notice waits for its pane to show the status it tells: past it, it shows anyway.
    var holdLimit = Duration.seconds(1)
    private(set) var feeds: [HostID: NoticeFeed] = [:]
    /// The window's notice of each host notice it shows, and back.
    private var shown: [Key: UUID] = [:]
    private var shownBack: [UUID: Key] = [:]
    /// The window's notices of ``shownBack``, oldest first.
    private var shownOrder: [UUID] = []
    /// Agents' notices waiting for their panes, by pane.
    private var held: [String: Held] = [:]
    private var isStopped = false
    /// True once the servers' caches were read: a server's feed starts from the place its cache keeps.
    private var serversReady = false

    /// The most host notices whose window notice is remembered: the history keeps fewer.
    static let shownLimit = 512

    /// Follows the notices of this Mac and of each server whose host is known, from where the last run read up to.
    func start() {
        guard let app, !isStopped else { return }
        app.noticeCenter.onAnswered = { [weak self] id in self?.answered(id) }
        let thisMac = app.services.thisMacId
        guard let cache = app.services.machineCache, app.machines.caches[thisMac] == nil else {
            sync()
            return
        }
        Task { [weak self] in
            let kept = await cache.load(thisMac)
            // Re-check after await: the cache may have been kept meanwhile, and the app may have stopped.
            guard let self, let app = self.app else { return }
            if let kept, app.machines.caches[thisMac] == nil { app.machines.caches[thisMac] = kept }
            sync()
        }
    }

    /// Stops every feed, before the app quits.
    func stop() {
        isStopped = true
        feeds.values.forEach { $0.stop() }
        feeds = [:]
        held.values.forEach { $0.until.cancel() }
        held = [:]
    }

    /// The servers' caches were read: their feeds may start.
    func serversLoaded() {
        serversReady = true
        sync()
    }

    /// Lists every machine's notices now, and waits until the window took what changed.
    package func caughtUp() async {
        for feed in Array(feeds.values) { await feed.listed() }
    }

    /// Starts the feeds of machines added since, and stops those of machines gone.
    func sync() {
        guard let app, !isStopped else { return }
        var wanted: [HostID: HostClient] = [app.services.thisMacId: app.machines.thisMac.client]
        for server in app.machines.servers where serversReady {
            guard let id = server.hostId.map(HostID.init(rawValue:)), let link = app.machines.link(of: server.name)
            else { continue }
            wanted[id] = link.client
        }
        for (id, feed) in feeds where wanted[id] !== feed.client {
            feed.stop()
            feeds[id] = nil
        }
        for (id, client) in wanted where feeds[id] == nil {
            let feed = NoticeFeed(host: id, client: client, position: position(of: id))
            feed.onDelivery = { [weak self] delivery in self?.take(delivery, of: id) }
            feed.onPosition = { [weak self] position in self?.keep(position, of: id) }
            feeds[id] = feed
            feed.start()
        }
    }

    // MARK: - Where each machine was read up to

    /// The place this Mac read the notices of `host` up to, as the cache keeps it; a server's from the machine list
    /// when its cache has none, as a Drakkar before the cache kept it.
    private func position(of host: HostID) -> NoticePosition? {
        guard let app else { return nil }
        if let place = app.machines.caches[host]?.notices {
            return NoticePosition(journal: place.journal, seq: place.seq)
        }
        let server = app.machines.servers.first { $0.hostId == host.rawValue }
        guard let journal = server?.noticeJournal else { return nil }
        return NoticePosition(journal: journal, seq: server?.noticeSeq ?? 0)
    }

    private func keep(_ position: NoticePosition, of host: HostID) {
        guard let app else { return }
        var cache = app.machines.caches[host] ?? MachineCache()
        cache.notices = NoticePlace(journal: position.journal, seq: position.seq)
        app.machines.caches[host] = cache
        app.keepCacheSoon(of: host)
    }

    // MARK: - From the hosts

    func take(_ delivery: NoticeFeed.Delivery, of host: HostID) {
        guard let app else { return }
        for notice in delivery.dismissed { withdraw(Key(host: host, id: notice.id)) }
        for notice in delivery.live { present(notice, of: host) }
        // What this Mac's own host kept from before the app started is old news: its agents ended with it.
        guard host != app.services.thisMacId, !delivery.complete, !delivery.missed.isEmpty else { return }
        onAway?(host, NoticeSummary(of: delivery.missed))
    }

    /// Shows an agent's notice as the window shows its own, once the pane shows the status it tells.
    private func present(_ notice: HostNotice, of host: HostID) {
        guard let kind = Self.kind(of: notice.kind), let agentID = notice.agentID,
            let pane = app?.runningAgent(agentID)?.pane
        else { return }
        let key = Key(host: host, id: notice.id)
        held.removeValue(forKey: agentID)?.until.cancel()
        guard Self.shows(kind, pane) else {
            let limit = holdLimit
            let until = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.showHeld(agentID)
            }
            held[agentID] = Held(key: key, kind: kind, until: until)
            return
        }
        show(kind, of: pane, key: key)
    }

    /// Shows the notice that waits for `pane`, once its status tells what the notice does.
    func paneChanged(_ pane: PaneModel) {
        guard let waiting = held[pane.agentID], Self.shows(waiting.kind, pane) else { return }
        showHeld(pane.agentID)
    }

    private func showHeld(_ agentID: String) {
        guard let waiting = held.removeValue(forKey: agentID) else { return }
        waiting.until.cancel()
        guard let pane = app?.runningAgent(agentID)?.pane else { return }
        show(waiting.kind, of: pane, key: waiting.key)
    }

    private func show(_ kind: AgentStateNotice.Kind, of pane: PaneModel, key: Key) {
        guard let app else { return }
        guard let local = app.notifyAgent(kind, of: pane) else {
            // Not shown: the user looks at the agent, or it is a restored session's old news. Over on every client.
            feeds[key.host]?.dismiss([key.id])
            return
        }
        if let earlier = shownBack.removeValue(forKey: local) { shown[earlier] = nil }
        shown[key] = local
        shownBack[local] = key
        shownOrder.removeAll { $0 == local }
        shownOrder.append(local)
        while shownOrder.count > Self.shownLimit {
            if let gone = shownBack.removeValue(forKey: shownOrder.removeFirst()) { shown[gone] = nil }
        }
    }

    /// The host dismissed a notice: another client answered it, or its agent is at work again.
    private func withdraw(_ key: Key) {
        if let waiting = held.first(where: { $0.value.key == key }) {
            waiting.value.until.cancel()
            held[waiting.key] = nil
        }
        guard let local = shown.removeValue(forKey: key) else { return }
        shownBack[local] = nil
        app?.noticeCenter.withdraw(local)
    }

    /// The user answered a notice of the window: the one of a host notice goes on its host too.
    private func answered(_ local: UUID) {
        guard let key = shownBack.removeValue(forKey: local) else { return }
        shown[key] = nil
        feeds[key.host]?.dismiss([key.id])
    }

    // MARK: - Rules

    /// The window's notice of an agent's host notice; `nil` for one of no agent.
    static func kind(of kind: HostNotice.Kind) -> AgentStateNotice.Kind? {
        switch kind {
        case .done: .finished
        case .failed: .failed
        case .limit: .limit
        case .needsYou: .needsYou
        default: nil
        }
    }

    /// True when `pane` shows the status a notice of `kind` tells: its words are the pane's.
    static func shows(_ kind: AgentStateNotice.Kind, _ pane: PaneModel) -> Bool {
        switch kind {
        case .needsYou: pane.displayStatus == .needsYou
        case .finished: pane.ownDisplayStatus == .done
        case .failed: pane.displayStatus == .error
        case .limit: pane.displayStatus.isLimit
        case .workspacesCreated: true
        }
    }
}
