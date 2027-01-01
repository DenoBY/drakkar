import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What the servers' notices tell the machine list.
@MainActor
package protocol HostNoticeRelayDelegate: AnyObject {
    /// Takes each server's notices as they come and go, for its troubles: the notices posted, then those dismissed.
    func noticesChanged(of host: HostID, posted: [HostNotice], dismissed: [HostNotice])
    /// Takes what the server posted while this Mac was not connected, as one summary.
    func cameBack(host: HostID, _ summary: NoticeSummary)
}

@MainActor
protocol HostNoticeRelayApp: NoticePostingApp, MachineCachesApp {
    var services: StoreServices { get }
    var windowsApp: any ProjectWindowsApp { get }
    var agentsOfNotices: any HostNoticeAgents { get }
    var agentNotices: any HostNoticeAgentNotices { get }
    var projectsOfNotices: any HostNoticeProjects { get }
    var devices: DevicesStore { get }
    func noticeWindow(for project: ProjectStore) -> NoticeWindow?
    func open(_ folder: URL, in window: WindowModel?, focus: Bool) async -> ProjectStore?
    func showTab(id: String)
}

extension AppStore: HostNoticeRelayApp {
    var agentsOfNotices: any HostNoticeAgents { agentRuns }
    var agentNotices: any HostNoticeAgentNotices { appNotices }
    var projectsOfNotices: any HostNoticeProjects { knownProjects }
}

@MainActor
protocol HostNoticeAgents: AnyObject {
    func runningAgent(_ agentID: String) -> RunningAgent?
}

extension AgentRuns: HostNoticeAgents {}

@MainActor
protocol HostNoticeAgentNotices: AnyObject {
    func notifyAgent(_ kind: AgentStateNotice.Kind, of pane: PaneModel, about news: NoticeNews) -> UUID?
    func agentSeenElsewhere(_ agentID: String)
}

extension AppNotices: HostNoticeAgentNotices {}

@MainActor
protocol HostNoticeProjects: AnyObject {
    func knownProject(at root: URL) -> Project?
    func projectRoot(containing folder: String, on host: HostID) -> URL?
}

extension KnownProjects: HostNoticeProjects {}

/// The notices of every machine's host in the window: this Mac's and each server's, one feed each.
///
/// An agent's notice its host posts while this Mac looks shows as the window showed its own: in the stack, a banner,
/// or the history, by the same settings and with the pane's words. What a server posted while this Mac was away is
/// told as one summary (``HostNoticeRelayDelegate/cameBack(host:_:)``). A notice the user answers here, by closing it,
/// acting on it or opening its tab, is dismissed on its host, so every other client drops it too; one dismissed there
/// leaves the window here.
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

    weak var app: (any HostNoticeRelayApp)?
    let asks: PendingAsksStore
    let terminalCovers = TerminalCovers()
    private(set) lazy var presence = UserPresenceTelling { [weak self] in
        self?.app?.noticeCenter.sinceLastInput() ?? UserPresence.awayAfter
    }
    private var presenceFollowing: ObservationLoop?
    /// Gets what the servers posted: their notices as they come and go, and what they posted while this Mac was away.
    package weak var delegate: (any HostNoticeRelayDelegate)?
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
    private var questionsInSight: [Key: Task<Void, Never>] = [:]
    /// The notices of servers' agents with no pane on this Mac, by the tab their notice stands for: Go to opens it.
    private var unplaced: [UUID: Unplaced] = [:]
    /// The tabs of ``unplaced``, oldest first: the history keeps no more of them than ``shownLimit``.
    private var unplacedOrder: [UUID] = []
    private var isStopped = false
    /// True once the servers' caches were read: a server's feed starts from the place its cache keeps.
    private(set) var serversReady = false

    /// The most host notices whose window notice is remembered: the history keeps fewer.
    static let shownLimit = 512

    init(asks: PendingAsksStore) {
        self.asks = asks
    }

    /// Follows the notices of this Mac and of each server whose host is known, from where the last run read up to.
    func start() {
        guard let app, !isStopped else { return }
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
        questionsInSight.values.forEach { $0.cancel() }
        questionsInSight = [:]
        asks.stop()
        terminalCovers.stop()
        presenceFollowing = nil
        presence.stop()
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
        asks.follow(wanted)
        terminalCovers.follow(wanted)
        let thisMac = app.services.thisMacId
        presenceFollowing = ObservationLoop { [weak self, weak app, wanted] in
            guard let self, let app else { return }
            presence.follow(wanted.filter { $0.key != thisMac || !app.devices.isKnownToHaveNone })
        }
        for (id, feed) in feeds where wanted[id] !== feed.client {
            feed.stop()
            feeds[id] = nil
        }
        for (id, client) in wanted where feeds[id] == nil {
            let feed = NoticeFeed(
                host: id,
                client: client,
                position: position(of: id),
                onDelivery: { [weak self] delivery in self?.take(delivery, of: id) },
                onShown: { [weak self] shown in self?.take(shown) },
                onPosition: { [weak self] position in self?.keep(position, of: id) }
            )
            feeds[id] = feed
            feed.start()
        }
    }

    // MARK: - Where each machine was read up to

    /// The place this Mac read the notices of `host` up to, as the cache keeps it.
    private func position(of host: HostID) -> NoticePosition? {
        guard let place = app?.machines.caches[host]?.notices else { return nil }
        return NoticePosition(journal: place.journal, seq: place.seq)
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
        delivery.seenElsewhere.forEach(app.agentNotices.agentSeenElsewhere)
        for notice in delivery.live { present(notice, of: host) }
        if host != app.services.thisMacId {
            delegate?.noticesChanged(of: host, posted: delivery.live + delivery.missed, dismissed: delivery.dismissed)
        }
        // What this Mac's own host kept from before the app started is old news: its agents ended with it.
        guard host != app.services.thisMacId, !delivery.complete, !delivery.missed.isEmpty else { return }
        delegate?.cameBack(host: host, NoticeSummary(of: delivery.missed))
    }

    private func take(_ shown: NoticeShown) {
        app?.noticeCenter.shownOnDevice(shown.inboxItem.map(NoticeNews.inboxItem) ?? .host(shown.id))
    }

    /// Shows an agent's notice as the window shows its own, once the pane shows the status it tells; a server's agent
    /// with no pane here is shown by what the notice says.
    private func present(_ notice: HostNotice, of host: HostID) {
        guard let kind = Self.kind(of: notice.kind), let agentID = notice.agentID else { return }
        guard let pane = app?.agentsOfNotices.runningAgent(agentID)?.pane else {
            if host != app?.services.thisMacId { presentUnplaced(notice, kind, of: host) }
            return
        }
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
        guard let pane = app?.agentsOfNotices.runningAgent(agentID)?.pane else { return }
        show(waiting.kind, of: pane, key: waiting.key)
    }

    private func show(_ kind: AgentStateNotice.Kind, of pane: PaneModel, key: Key) {
        guard let app else { return }
        guard let local = app.agentNotices.notifyAgent(kind, of: pane, about: .host(key.id)) else {
            if kind == .needsYou, !pane.isQuietAfterRestore { return askAgainOnceAway(pane, key: key) }
            // Not shown: the user looks at the agent, or it is a restored session's old news. Over on every client.
            feeds[key.host]?.dismiss([key.id])
            return
        }
        remember(local, for: key)
    }

    /// The user may have left just before the question: it stays on the host and shows here once they are away, unless
    /// the agent got its answer.
    private func askAgainOnceAway(_ pane: PaneModel, key: Key) {
        questionsInSight[key]?.cancel()
        questionsInSight[key] = Task { [weak self, weak pane] in
            while !Task.isCancelled, let pane, let left = self?.askIfAway(pane, key: key) {
                try? await Task.sleep(for: left)
            }
        }
    }

    private func askIfAway(_ pane: PaneModel, key: Key) -> Duration? {
        guard let app, Self.shows(.needsYou, pane) else {
            questionsInSight[key] = nil
            return nil
        }
        let left = app.noticeCenter.timeUntilUserIsAway
        guard left == .zero else { return left }
        questionsInSight[key] = nil
        if let local = app.agentNotices.notifyAgent(.needsYou, of: pane, about: .host(key.id)) {
            remember(local, for: key)
        }
        return nil
    }

    // MARK: - Agents with no pane here

    /// A server's agent with no pane on this Mac whose notice shows: what Go to opens.
    struct Unplaced {
        var host: HostID
        var agentID: String
        /// The root on this Mac of its project, `nil` when no known project has its folder there.
        var project: URL?
    }

    /// Shows the notice of a server's agent with no pane here, by its own words: its project and folder, what it said.
    private func presentUnplaced(_ notice: HostNotice, _ kind: AgentStateNotice.Kind, of host: HostID) {
        guard let app, let agentID = notice.agentID else { return }
        let key = Key(host: host, id: notice.id)
        guard shown[key] == nil else { return }
        let project = notice.folder.flatMap { app.projectsOfNotices.projectRoot(containing: $0, on: host) }
        let projectName = project.flatMap { app.projectsOfNotices.knownProject(at: $0)?.name }
        let folder = notice.folder.map { ($0 as NSString).lastPathComponent }
        let tab = UUID()
        unplaced[tab] = Unplaced(host: host, agentID: agentID, project: project)
        unplacedOrder.append(tab)
        while unplacedOrder.count > Self.shownLimit { unplaced[unplacedOrder.removeFirst()] = nil }
        let place = [projectName, notice.title ?? folder].compactMap(\.self).joined(separator: " · ")
        // swiftlint:disable:next default_agent_fallback - the server's notice names no agent
        let agent = notice.agent ?? .impliedAgent
        let local = app.noticeCenter.post(
            .agent(
                AgentStateNotice(
                    kind: kind,
                    agent: agent,
                    place: place.isEmpty ? agent.displayName : place,
                    body: AppNotices.notificationBody(kind, detail: notice.body)
                )
            ),
            category: kind.category,
            from: NoticeSource(
                project: project,
                projectName: projectName,
                tab: tab,
                tabTitle: notice.title ?? folder,
                agent: notice.agent
            ),
            in: project.flatMap(app.windowsApp.project(at:)).flatMap(app.noticeWindow(for:)) ?? app.appNoticeWindow,
            about: .host(key.id)
        )
        remember(local, for: key)
    }

    /// Go to on the notice of a server's agent with no pane here: opens its project, whose place on the server shows
    /// the agent's tab once it lists it.
    ///
    /// - Returns: False when `tab` stands for no such agent.
    func goToUnplaced(_ tab: UUID) -> Bool {
        guard let agent = unplaced[tab] else { return false }
        guard let app, let root = agent.project else { return true }
        Task { [weak app] in
            guard let app else { return }
            guard await app.open(root, in: nil, focus: true) != nil else { return }
            let clock = ContinuousClock()
            let deadline = clock.now + Self.placeWait
            while clock.now < deadline {
                if let place = app.agentsOfNotices.runningAgent(agent.agentID)?.place {
                    app.showTab(id: place.tab.id.uuidString)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return true
    }

    /// How long Go to waits for the agent's tab to show in its place on the server.
    static let placeWait = Duration.seconds(15)

    private func remember(_ local: UUID, for key: Key) {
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
        questionsInSight.removeValue(forKey: key)?.cancel()
        guard let local = shown.removeValue(forKey: key) else { return }
        shownBack[local] = nil
        app?.noticeCenter.withdraw(local)
    }

    /// The user answered a notice of the window: the one of a host notice goes on its host too.
    func answered(_ local: UUID) {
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
        case .finished: pane.ownDisplayStatus == .done || pane.ownDisplayStatus.isWaiting
        case .failed: pane.displayStatus == .error
        case .limit: pane.displayStatus.isLimit
        case .workspacesCreated: true
        }
    }
}
