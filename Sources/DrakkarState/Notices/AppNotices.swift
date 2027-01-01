import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the app's notices need from the app: the stores of the places, the windows of the notices, the clock, and the
/// answer to a click on a macOS banner.
@MainActor
protocol AppNoticesDelegate: AnyObject {
    var placeStores: [ProjectStore] { get }
    var now: () -> Date { get }
    var appNoticeWindow: NoticeWindow? { get }
    func noticeWindow(for project: ProjectStore) -> NoticeWindow?
    func projectNoticeWindow(of project: ProjectStore) -> NoticeWindow?
    func open(_ activation: BannerNotification.Activation)
}

/// What the app tells the user: the agents' notices and macOS notifications, the terminals', the setups', the
/// machines' and the workspace settings agents saved.
@Observable
package final class AppNotices {
    /// Tabs with a macOS notification, for the Dock badge.
    package internal(set) var pendingNotifications = 0
    /// Whether macOS lets Drakkar show banners, as last read: at launch, when Drakkar becomes active, and when
    /// Settings › Notifications shows.
    package internal(set) var notificationPermission = NotificationPermission.notDetermined
    /// Reads of ``notificationPermission`` started, so one that ends after a later one does not undo it.
    @ObservationIgnored private var permissionReads = 0
    /// Agents' saves of workspace settings Undo can still revert, oldest first.
    @ObservationIgnored var workspaceSettingsChanges: [AgentWorkspaceSettingsChange] = []
    /// Tab identifier → the pane that raised its latest notification, focused on a click.
    @ObservationIgnored private(set) var notifiedPanes: [String: UUID] = [:]
    /// The panes whose sessions ended with their server lately, by host, gathered into one notice
    /// (``sessionEndedWithMachine(_:of:at:)``).
    @ObservationIgnored var endedSessions: [HostID: EndedSessions] = [:]
    /// Tells that a server's host started anew under the sessions of panes.
    @ObservationIgnored package weak var machineRestarts: (any MachineRestartDelegate)?
    /// The app's updates, for the links of their notices.
    ///
    /// The composition root sets it.
    @ObservationIgnored package weak var updates: AppUpdates?
    let services: StoreServices
    let noticeCenter: NoticeCenter
    let preferences: Preferences
    let scratch: ScratchStore
    let inbox: InboxStore
    let inboxPanes: InboxPanes
    /// The notices of every machine's host: its agents' in the window, what a server did while this Mac was away.
    package let hostNotices: HostNoticeRelay
    /// This Mac's agents, whose panes the agents' notices name.
    let agentRuns: AgentRuns
    /// The open projects, and whether the user sees a tab.
    let appWindows: AppWindows
    /// The app, which knows the places and the windows of the notices.
    @ObservationIgnored weak var delegate: (any AppNoticesDelegate)?

    init(
        services: StoreServices,
        noticeCenter: NoticeCenter,
        preferences: Preferences,
        scratch: ScratchStore,
        inbox: InboxStore,
        inboxPanes: InboxPanes,
        hostNotices: HostNoticeRelay,
        agentRuns: AgentRuns,
        appWindows: AppWindows
    ) {
        self.services = services
        self.noticeCenter = noticeCenter
        self.preferences = preferences
        self.scratch = scratch
        self.inbox = inbox
        self.inboxPanes = inboxPanes
        self.hostNotices = hostNotices
        self.agentRuns = agentRuns
        self.appWindows = appWindows
    }

    var placeStores: [ProjectStore] { delegate?.placeStores ?? [] }
    var appNoticeWindow: NoticeWindow? { delegate?.appNoticeWindow }

    func now() -> Date {
        delegate?.now() ?? Date()
    }

    func noticeWindow(for project: ProjectStore) -> NoticeWindow? {
        delegate?.noticeWindow(for: project)
    }

    func projectNoticeWindow(of project: ProjectStore) -> NoticeWindow? {
        delegate?.projectNoticeWindow(of: project)
    }

    func listen() -> [Task<Void, Never>] {
        let notifier = services.notifier
        return [
            Task { [weak self] in
                _ = await notifier.requestAuthorization()
                self?.refreshNotificationPermission()
                for await activation in notifier.activations {
                    self?.delegate?.open(activation)
                }
            },
            Task { [weak self] in
                for await count in await notifier.pendingCounts() {
                    self?.pendingNotifications = count
                }
            },
        ]
    }
}

extension AppNotices: AgentViewer {
    var userIsAway: Bool { noticeCenter.userIsAway }

    func isInSight(agent agentID: String) -> Bool {
        guard let agent = agentRuns.runningAgent(agentID) else { return false }
        if let place = agent.place { return appWindows.isVisible(place.tab, in: place.project) }
        if let item = inboxPanes.item(of: agent.pane) { return inboxPanes.isInSight(ofItem: item) }
        return scratch.tab(of: agent.pane).map(scratch.isVisible) ?? false
    }
}

extension AppNotices {
    /// Tells the user that the agent of `pane` needs them, finished or failed, as its host told, unless they look at
    /// it: in its tab, Scratch or the Inbox, with a key or the mouse used within ``UserPresence/awayAfter``.
    ///
    /// The category's settings say where: the window, a macOS banner while Drakkar is in the background, or
    /// only the history.
    ///
    /// - Returns: The notice; `nil` when none was posted, as the user sees the agent or it is a restored session's
    ///   old news.
    func notifyAgent(_ kind: AgentStateNotice.Kind, of pane: PaneModel, about news: NoticeNews) -> UUID? {
        guard let agent = agentRuns.runningAgent(pane.agentID), !pane.isQuietAfterRestore,
            !isInSight(agent: pane.agentID) || userIsAway
        else { return nil }
        let told = Told(kind: kind, news: news)
        if let place = agent.place {
            return notify(told, project: place.project, tab: place.tab, pane: place.pane)
        } else if inboxPanes.item(of: pane) != nil {
            return inboxPanes.notify(kind, pane: pane, about: news)
        }
        return notifyScratch(told, pane: pane)
    }

    private struct Told {
        let kind: AgentStateNotice.Kind
        let news: NoticeNews
    }

    private func notify(_ told: Told, project: ProjectStore, tab: TabModel, pane: PaneModel) -> UUID {
        notifiedPanes[tab.id.uuidString] = pane.id
        return post(
            told,
            of: pane,
            place: project.noticeTitle(of: tab),
            from: project.noticeSource(of: tab, agent: pane.kind),
            in: noticeWindow(for: project)
        )
    }

    private func notifyScratch(_ told: Told, pane: PaneModel) -> UUID? {
        guard let tab = scratch.tab(of: pane) else { return nil }
        return post(
            told,
            of: pane,
            place: scratch.noticeTitle(of: tab),
            from: scratch.noticeSource(of: pane),
            in: appNoticeWindow
        )
    }

    private func post(
        _ told: Told,
        of pane: PaneModel,
        place: String,
        from source: NoticeSource,
        in window: NoticeWindow?
    ) -> UUID {
        let kind = told.kind
        let ask = kind == .needsYou ? pane.ask : nil
        let detail =
            switch kind {
            case .needsYou: ask?.line
            case .limit: pane.status.limitResetsAt.map { UsageText.resetPhrase($0, now: now()) }
            case .finished, .failed, .workspacesCreated: pane.statusDetail
            }
        let body = Self.notificationBody(kind, detail: detail)
        return noticeCenter.post(
            .agent(AgentStateNotice(kind: kind, agent: pane.kind, place: place, body: body, ask: ask)),
            category: kind.category,
            from: source,
            in: window,
            about: told.news
        )
    }

    /// Tells the user that the agent of `parent` created child workspaces, unless they look at its tab.
    ///
    /// The category's settings say where it shows; Show opens the tab of the agent that asked. The main checkout holds several tabs, so another one of its tabs
    /// in front does not count as watching.
    ///
    /// - Parameters:
    ///   - names: The names the children got, in the order asked.
    ///   - parent: The workspace whose agent asked, or the main checkout.
    ///   - project: The project of `parent`.
    ///   - asker: The tab of the agent that asked; `nil` takes the last tab of `parent`.
    func notifyCreated(_ names: [String], parent: WorkspaceModel, in project: ProjectStore, asker: TabModel? = nil) {
        let asking = asker.flatMap { tab in project.tabs.contains { $0 === tab } ? tab : nil }
        guard !names.isEmpty, let tab = asking ?? project.tabState.tab(for: parent),
            !appWindows.isVisible(tab, in: project)
        else {
            return
        }
        let agent = tab.agentPane?.kind ?? project.mainAgent
        let notice = AgentStateNotice(
            kind: .workspacesCreated,
            agent: agent,
            place: project.noticeTitle(of: tab),
            body: Self.createdBody(names, by: agent)
        )
        noticeCenter.post(
            .agent(notice),
            category: notice.kind.category,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project)
        )
    }

    /// `Claude created 3 workspaces · login-form, token-refresh, api-auth`.
    static func createdBody(_ names: [String], by agent: AgentKind) -> String {
        let count = plural(names.count, "workspace")
        return "\(agent.displayName) created \(count) · " + names.joined(separator: ", ")
    }

    /// The second line of a notification.
    package static func notificationBody(_ kind: AgentStateNotice.Kind, detail: String?) -> String {
        switch kind {
        case .needsYou: detail ?? AgentAsk.waitingLine
        case .finished: "Finished"
        case .failed: "Failed" + (detail.flatMap(AgentTurnWords.failureReason).map { " · \($0)" } ?? "")
        case .limit: AgentTurnWords.usageLimit(detail)
        case .workspacesCreated: detail ?? ""
        }
    }

    /// Takes back the notification and the notices of a tab the user can no longer go to: it closed, or
    /// its agent was retired and has no row for a ring.
    func forgetNotifications(of tab: TabModel) {
        forgetNotifications(ofTab: tab.id)
    }

    func forgetNotifications(ofTab tab: UUID) {
        noticeCenter.tabSeen(tab)
        clearBanners(ofTab: tab)
    }

    private func clearBanners(ofTab tab: UUID) {
        let id = tab.uuidString
        Task { [services] in await services.notifier.clear(tabID: id) }
    }

    func agentSeenElsewhere(_ agentID: String) {
        guard let agent = agentRuns.runningAgent(agentID) else { return }
        if let place = agent.place {
            place.project.markSeen(place.pane, of: place.tab)
            if place.project.unseenEvent(of: place.tab) == nil { clearBanners(ofTab: place.tab.id) }
        } else if let tab = scratch.tab(of: agent.pane) {
            tab.markSeen()
            clearBanners(ofTab: tab.id)
        }
    }

    /// Re-reads which notifications are still in Notification Center, once Drakkar is in front.
    package func refreshNotifications() {
        Task { [services] in await services.notifier.refreshPending() }
        refreshNotificationPermission()
    }

    /// Re-reads whether macOS lets Drakkar show banners: the user may have changed it in System Settings.
    package func refreshNotificationPermission() {
        permissionReads += 1
        let read = permissionReads
        Task { [weak self, services] in
            let permission = await services.notifier.permission()
            // Re-check after await: a read started later has the newer answer.
            guard let self, read == self.permissionReads else { return }
            self.notificationPermission = permission
        }
    }
}

extension AppNotices {
    /// Tells that a shared line changed on several machines: Choose… leads to the project's Workspace settings.
    func tellSharedFilesConflict(_ conflict: SharedFilesConflict, of tab: ProjectStore) {
        let project =
            appWindows.projects.first { $0 === tab }
            ?? appWindows.projects.first {
                PathKey.normalized($0.project.root) == PathKey.normalized(conflict.project)
            }
        noticeCenter.post(
            .sharedFiles(conflict),
            category: .app,
            from: project?.noticeSource ?? NoticeSource(projectName: conflict.projectName),
            in: project.flatMap(projectNoticeWindow) ?? appNoticeWindow
        )
    }
}
