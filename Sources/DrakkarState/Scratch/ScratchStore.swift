import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// A session in the Scratch history.
package struct ScratchHistoryRow: Identifiable, Sendable, Hashable {
    package var id: String
    package var title: String
    package var date: Date
    /// The machine it runs on, where it resumes; `nil` for this Mac.
    package var machine: HostID?

    package init(id: String, title: String, date: Date, machine: HostID? = nil) {
        self.id = id
        self.title = title
        self.date = date
        self.machine = machine
    }
}

@MainActor
package protocol ScratchSignIns: AnyObject {
    func isSignInExpired(of agent: AgentKind, on host: HostID) -> Bool
}

/// What the Scratch window answers about itself: the UI's controller of it, or a scenario's stand-in.
package protocol ScratchWindowDelegate: AnyObject {
    /// Whether something over the window must be dealt with before it hides.
    var holdsWindow: Bool { get }
    /// Whether the window is on the desktop on screen.
    var isOnActiveDesktop: Bool { get }
}

/// The Scratch window: its tabs beside every project window, which hiding the window leaves running and a relaunch opens
/// again, and the sessions its agents ran.
@Observable
package final class ScratchStore {
    /// The window's name.
    package static let name = OpenPlace.scratchName
    /// The title of a session that has no transcript yet.
    package static let newSessionTitle = PaneModel.newSessionTitle

    package private(set) var tabs: [ScratchTab] = []
    package private(set) var activeTab: ScratchTab?
    /// True while the Scratch window is on screen, on whichever desktop.
    package private(set) var isShown = false
    /// True while the Scratch window has the keyboard; the UI keeps it current.
    package private(set) var isKey = false
    /// True when the Scratch window is to come forward with the keyboard; the UI takes it from there.
    package private(set) var wantsKeyboard = false
    /// The Scratch window, once the UI made it.
    @ObservationIgnored package weak var windowDelegate: (any ScratchWindowDelegate)?
    /// The machine of the agent's tab opened last, where a window without tabs starts its next one; `nil` for this Mac.
    package private(set) var lastMachine: HostID?
    package internal(set) var dialog: ScratchDialog?
    package private(set) var renaming: UUID?
    private var sessions: [ScratchSessionRecord] = []
    @ObservationIgnored private var historyTold: HistoryTold?
    /// Tabs closed this run, the last one last: what ⇧⌘T brings back.
    private var closedTabs: [(tab: ScratchTabRecord, place: ClosedTabPlace)] = []

    @ObservationIgnored weak var app: (any ScratchApp)? {
        didSet { servers.app = app }
    }
    @ObservationIgnored package weak var signIns: (any ScratchSignIns)?
    @ObservationIgnored let services: StoreServices
    @ObservationIgnored let servers: ScratchServers
    /// True once the saved tabs are read: they would replace one opened before that.
    private(set) var isRestored = false
    /// True when the window was asked for before the saved tabs were read.
    @ObservationIgnored private var showsOnceRestored = false
    /// The tab a banner asked for before the saved tabs were read: only they tell whether it is one of the window's.
    @ObservationIgnored private var tabToShowOnceRestored: UUID?

    private static let log = DrakkarLog(.sessions)

    init(services: StoreServices) {
        self.services = services
        servers = ScratchServers(services: services)
    }

    // MARK: - Reading

    package var keymap: [String: String] { app?.settings.keymap ?? [:] }
    package var mainAgent: AgentKind { mainAgent(on: nil) }

    package func mainAgent(on host: HostID?) -> AgentKind {
        app?.agentChoices(for: .scratch, on: host).first ?? Settings().mainAgent(for: .scratch)
    }

    package var agentChoices: [AgentKind] {
        app?.agentChoices(for: .scratch, on: nil) ?? [Settings().mainAgent(for: .scratch)]
    }

    package func agentChoices(onServerNamed name: String) -> [AgentKind] {
        app?.agentChoices(for: .scratch, onServerNamed: name) ?? [Settings().mainAgent(for: .scratch)]
    }

    package var panes: [PaneModel] { tabs.compactMap(\.pane) }

    package func tab(id: UUID) -> ScratchTab? {
        tabs.first { $0.id == id }
    }

    /// The tab whose program runs in `pane` now; `nil` for a pane it replaced and for one of no Scratch tab.
    package func tab(of pane: PaneModel) -> ScratchTab? {
        tabs.first { $0.pane === pane }
    }

    package func title(of tab: ScratchTab) -> String {
        tab.customName ?? automaticTitle(of: tab)
    }

    package func automaticTitle(of tab: ScratchTab) -> String {
        let name = tab.automaticName
        let same = tabs.prefix { $0 !== tab }.count { $0.customName == nil && $0.automaticName == name }
        return same == 0 ? name : "\(name) \(same + 1)"
    }

    /// The shell of the machine of `tab`.
    ///
    /// - Returns: The login shell of the server's user there, else the one of the settings; `nil` for the user's own on
    ///   this Mac, and while its server does not tell.
    package func shell(of tab: ScratchTab) -> String? {
        guard let host = tab.machine else { return app?.settings.shell }
        return app?.machines.serverName(of: host).flatMap { app?.machines.reached[$0]?.shell }
    }

    func noticeTitle(of tab: ScratchTab) -> String {
        "\(Self.name) · \(title(of: tab))"
    }

    func noticeSource(of pane: PaneModel) -> NoticeSource {
        let tab = tab(of: pane)
        return .scratch(agent: pane.kind, tab: tab?.id, title: tab.map(title(of:)))
    }

    /// The folder of `tab` as people read it on its machine, `~` for that machine's home; empty before the tab has one.
    package func shownFolder(of tab: ScratchTab) -> String {
        tab.folder.map { PathKey.tilde($0, home: app?.machines.home(of: tab.machine)) } ?? ""
    }

    /// Whether the user can see the window: it is on the desktop on screen, with Drakkar in front.
    ///
    /// It need not have the keyboard: the window stands beside the one the user types in.
    package var isVisible: Bool {
        guard let app, app.isAppActive, isShown else { return false }
        return windowDelegate?.isOnActiveDesktop ?? true
    }

    func isVisible(_ tab: ScratchTab) -> Bool {
        activeTab === tab && isVisible
    }

    package var status: AgentStatus {
        AgentStatus.rollup(tabs.map(\.status))
    }

    package var unseenEvent: AgentStatus? {
        let events = tabs.compactMap(\.unseenEvent)
        return events.isEmpty ? nil : AgentStatus.rollup(events)
    }

    package var defaultFolder: URL {
        (services.supportFolder ?? FileManager.default.temporaryDirectory)
            .appending(path: ScratchSettings.defaultFolderName, directoryHint: .isDirectory)
    }

    /// The value of ``ScratchSettings/folder`` that names `folder`.
    ///
    /// - Parameter folder: The folder new sessions are to start in.
    /// - Returns: `nil` for the default folder, which the settings do not name.
    package func folderSetting(naming folder: URL) -> String? {
        guard PathKey.normalized(folder) != PathKey.normalized(defaultFolder) else { return nil }
        // swiftlint:disable:next path_key_by_hand - the saved setting keeps its trailing slash: not a key
        return folder.standardizedFileURL.path(percentEncoded: false)
    }

    package var folderFromSettings: URL {
        let setting = app?.settings.scratch.folder?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !setting.isEmpty else { return defaultFolder }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return WorktreeLocation.root(setting: setting, home: home)
            ?? URL(filePath: setting, directoryHint: .isDirectory)
    }

    /// True when `folder` is there, the default one made if needed; `nil` when its machine cannot tell.
    func folderIsReady(_ folder: URL) async -> Bool? {
        switch await services.files.isFolder(folder) {
        case true?: return true
        case nil: return nil
        case false?: break
        }
        guard PathKey.normalized(folder) == PathKey.normalized(defaultFolder) else { return false }
        do {
            try services.createFolder(folder)
            return true
        } catch {
            Self.log.error("Scratch folder not made", error: error)
            return false
        }
    }

    // MARK: - History

    /// The sessions on every machine that no tab has open, newest first.
    ///
    /// Those their machine does not know any more are left out; a server that does not answer lists its sessions as it
    /// last did.
    package func history() async -> [ScratchHistoryRow] {
        var told = HistoryTold()
        await withTaskGroup(of: (HostID?, [SessionSummary]).self) { group in
            for (machine, records) in Dictionary(grouping: sessions, by: \.machine) {
                guard let store = servers.sessions(of: machine) else { continue }
                let folders = Array(Set(records.map(\.folder)))
                group.addTask { (machine, await store.sessions(in: SessionScope(directories: folders))) }
            }
            for await (machine, listed) in group {
                // A server whose list failed answers none: its sessions show as it last told them.
                if machine == nil || !listed.isEmpty { told.answered.insert(machine) }
                for summary in listed where told.byID[summary.id] == nil { told.byID[summary.id] = summary }
            }
        }
        // Read after the awaits: the sessions and the tabs may have changed meanwhile.
        rememberTitles(told.byID)
        historyTold = told
        return historyRows(of: told)
    }

    package var knownHistory: [ScratchHistoryRow]? { historyTold.map(historyRows) }

    private struct HistoryTold {
        var byID: [String: SessionSummary] = [:]
        var answered: Set<HostID?> = []
    }

    private func historyRows(of history: HistoryTold) -> [ScratchHistoryRow] {
        let open = Set(tabs.compactMap(\.session))
        let rows: [ScratchHistoryRow] = sessions.filter { !open.contains($0.id) }.compactMap { record in
            let told = history.byID[record.id].map { ScratchSessionTitle(title: $0.title, date: $0.updatedAt) }
            // A machine that answered without it no longer knows it; one that did not answer shows what it told.
            let isGone = history.answered.contains(record.machine)
            guard let known = told ?? (isGone ? nil : record.known) else { return nil }
            return ScratchHistoryRow(id: record.id, title: known.title, date: known.date, machine: record.machine)
        }
        return rows.sorted { $0.date > $1.date }
    }

    /// Keeps the title and time each server's session was listed with, for while its server does not answer.
    private func rememberTitles(_ summaries: [String: SessionSummary]) {
        var changed = false
        for index in sessions.indices where sessions[index].machine != nil {
            guard let summary = summaries[sessions[index].id] else { continue }
            let known = ScratchSessionTitle(title: summary.title, date: summary.updatedAt)
            if sessions[index].known != known {
                sessions[index].known = known
                changed = true
            }
        }
        if changed { app?.scheduleSave() }
    }

    var sessionsOfThisMac: [ScratchSessionRecord] { sessions.filter { $0.machine == nil } }

    func record(ofSession id: String) -> ScratchSessionRecord? {
        sessions.first { $0.id == id }
    }

    /// Whether `session` has a transcript on this Mac; `nil` when that cannot be told.
    func hasTranscriptHere(_ session: String) async -> Bool? {
        await services.sessions.hasTranscript(ofSession: session)
    }

    func keep(_ session: ScratchSessionRecord) {
        var session = session
        if let earlier = record(ofSession: session.id), earlier.machine == session.machine {
            session.known = earlier.known
        }
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
    }

    func forget(session id: String) {
        sessions.removeAll { $0.id == id }
    }

    /// Moves the agent's tab onto the session its pane is on now: `/clear` or a fork of a session that runs elsewhere
    /// started it instead of the old one, which stays in the history.
    ///
    /// An agent typed in a shell's tab is the shell's own: its sessions run in whatever folder the shell is in.
    func followSession(of pane: PaneModel) {
        guard let tab = tab(of: pane), tab.kind == .agent, let session = pane.sessionID else { return }
        tab.session = session
        tab.sessionTitle = nil
        keep(ScratchSessionRecord(id: session, agent: pane.kind, folder: pane.directory, machine: tab.machine))
        app?.scheduleSave()
    }

    // MARK: - Showing

    /// Brings the Scratch window forward with the keyboard, on `tab` when given.
    ///
    /// A window that was hidden without tabs starts a new agent. Before the saved tabs are read, all that happens as
    /// soon as they are.
    package func show(_ tab: ScratchTab? = nil) {
        guard isRestored else {
            showsOnceRestored = true
            return
        }
        let wasHidden = !isShown
        if wasHidden { isShown = true }
        wantsKeyboard = true
        if let tab { activate(tab) }
        if wasHidden {
            if tabs.isEmpty { newTab(.agent, on: lastMachine) } else { activeTab?.cameForward() }
            Task { _ = await history() }
        }
        app?.visibilityChanged()
    }

    /// Brings the window forward on the tab a notice names by `id`; the id of the window before it had tabs brings only
    /// the window.
    ///
    /// - Returns: False when the window has no such tab.
    func showTab(id: String) -> Bool {
        guard let uuid = UUID(uuidString: id) else { return false }
        if let tab = tab(id: uuid) {
            show(tab)
            return true
        }
        if uuid == NoticeSource.scratchTab {
            show()
            return true
        }
        if !isRestored { tabToShowOnceRestored = uuid }
        return false
    }

    /// Answers the command (⌘J): hidden shows the window, shown without the keyboard gives it the keyboard, and
    /// with the keyboard hides it.
    package func toggle() {
        if isKey { hide() } else { show() }
    }

    /// Answers the rail's icon: hides the window shown in front of the project window, else brings it forward.
    package func switchShown(isInFront: Bool) {
        if isShown, isInFront { hide() } else { show() }
    }

    /// The window came forward as ``show()`` asked.
    package func keyboardRequestHandled() {
        if wantsKeyboard { wantsKeyboard = false }
    }

    /// The Scratch window took the keyboard or lost it.
    package func windowKeyChanged(_ hasKeyboard: Bool) {
        if isKey != hasKeyboard { isKey = hasKeyboard }
        app?.visibilityChanged()
    }

    /// The desktop on screen changed, or the window moved to another one.
    package func desktopChanged() {
        app?.visibilityChanged()
    }

    /// Hides the window, unless something over it holds it there; the agent goes on.
    package func hide() {
        guard windowDelegate?.holdsWindow != true else { return }
        showsOnceRestored = false
        tabToShowOnceRestored = nil
        if isShown { isShown = false }
        if isKey { isKey = false }
        keyboardRequestHandled()
    }

    // MARK: - Tabs

    /// Opens a tab in front with a new session or a shell on `host`, `nil` for this Mac; the others go on.
    ///
    /// - Parameters:
    ///   - kind: What the tab runs.
    ///   - host: Its machine; a window without tabs starts its next agent on that of the last agent's tab, also after
    ///     a relaunch.
    /// - Returns: The tab.
    @discardableResult
    package func newTab(_ kind: ScratchTabKind, on host: HostID?) -> ScratchTab {
        newTab(running: kind == .shell ? .shell : mainAgent(on: host), on: host)
    }

    @discardableResult
    package func newTab(running program: AgentKind, on host: HostID?) -> ScratchTab {
        let kind: ScratchTabKind = program.isAgent ? .agent : .shell
        if kind == .agent { agentTabOpened(on: host) }
        let tab = ScratchTab(kind: kind, machine: host, store: self)
        if program.isAgent { tab.pickedAgent = program }
        open(tab, on: kind == .shell ? .shell : .newSession)
        return tab
    }

    /// Brings the window forward on a new session of the agent on this Mac with `text` in its prompt, not sent.
    package func ask(_ text: String) {
        let tab = newTab(.agent, on: nil)
        tab.unsentText = text
        show(tab)
    }

    /// The text for the prompt of `tab`, taken once: its agent is up, and the window types it.
    package func takeUnsentText(of tab: ScratchTab) -> String? {
        guard let text = tab.unsentText, tab.screen == .running, !tab.isStarting else { return nil }
        tab.unsentText = nil
        return text
    }

    /// Continues session `id` of the history in a new tab, in its own folder on its machine; one a tab has open comes
    /// in front instead.
    package func open(session id: String, title: String? = nil) {
        if let tab = tabs.first(where: { $0.session == id }) {
            activate(tab)
            return
        }
        guard let session = record(ofSession: id) else { return }
        agentTabOpened(on: session.machine)
        let tab = ScratchTab(kind: .agent, machine: session.machine, store: self)
        tab.session = id
        tab.sessionTitle = title ?? session.known?.title
        open(tab, on: .resume(session))
    }

    @discardableResult
    func open(_ tab: ScratchTab, on request: ScratchTab.Request, activating: Bool = true) -> Task<Void, Never>? {
        tabs.append(tab)
        let start = tab.begin(request)
        noteOpened(tab, activating: activating)
        return start
    }

    func adopt(_ tab: ScratchTab) {
        if !tabs.contains(where: { $0 === tab }) { tabs.append(tab) }
        noteOpened(tab, activating: false)
    }

    private func noteOpened(_ tab: ScratchTab, activating: Bool) {
        // A window whose only tab is behind would come forward empty.
        if activating || activeTab == nil { activate(tab) }
        app?.scheduleSave()
    }

    package func activate(_ tab: ScratchTab) {
        guard activeTab !== tab, tabs.contains(where: { $0 === tab }) else { return }
        activeTab = tab
        activeTabChanged()
        app?.scheduleSave()
    }

    /// Shows the tab `offset` places after the one in front, going around the ends.
    package func selectTab(by offset: Int) {
        guard let activeTab, let index = tabs.firstIndex(where: { $0 === activeTab }) else { return }
        activate(tabs[((index + offset) % tabs.count + tabs.count) % tabs.count])
    }

    package func move(_ tab: ScratchTab, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        let target = min(max(index, 0), tabs.count - 1)
        guard target != from else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: target)
        app?.scheduleSave()
    }

    package func beginRename(_ tab: ScratchTab) {
        activate(tab)
        renaming = tab.id
    }

    package func cancelRename() {
        if renaming != nil { renaming = nil }
    }

    /// Names `tab`; an empty name gives back its own.
    package func rename(_ tab: ScratchTab, to name: String) {
        cancelRename()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.customName = trimmed.isEmpty ? nil : trimmed
        app?.scheduleSave()
    }

    /// Closes `tab` and stops its program; its session stays in the history.
    ///
    /// The window asks before this when the tab is busy (``requestClose(_:origin:foregrounds:)``).
    package func close(_ tab: ScratchTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let place = ClosedTabPlace(of: tab.id, among: tabs.map(\.id))
        tab.close()
        closedTabs.append((tab.saved, place))
        tabs.remove(at: index)
        app?.scratchNotices.forgetNotifications(ofTab: tab.id)
        dropFromDialog(tab.id)
        if renaming == tab.id { renaming = nil }
        if activeTab === tab {
            activeTab = tabs.indices.contains(index) ? tabs[index] : tabs.last
            activeTabChanged()
        }
        app?.scheduleSave()
    }

    package var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Opens the most recently closed tab again (⇧⌘T), back in its place, on the session or in the shell's folder it had.
    package func reopenClosedTab() {
        guard let (closed, place) = closedTabs.popLast() else { return }
        // The history may have opened its session in another tab since.
        if let session = closed.session, let open = tabs.first(where: { $0.session == session }) {
            activate(open)
            return
        }
        // Under an id of its own: a notice of the closed tab opens only the window.
        let tab = ScratchTab(restoring: closed, id: UUID(), store: self)
        for index in closedTabs.indices { closedTabs[index].place.follow(closed.id, reopenedAs: tab.id) }
        tabs.insert(tab, at: place.index(in: tabs.map(\.id)))
        tab.retry()
        activate(tab)
        app?.scheduleSave()
    }

    func agentTabOpened(on host: HostID?) {
        if lastMachine != host { lastMachine = host }
    }

    private func activeTabChanged() {
        if isShown { activeTab?.cameForward() }
        app?.visibilityChanged()
    }

    // MARK: - The tabs' terminals

    /// The terminal of `pane` is up.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the window for nothing.
        if pane.launch.failure != nil { pane.launch.failure = nil }
    }

    /// The terminal of `pane` could not be created.
    package func paneDidNotStart(_ pane: PaneModel, at date: Date = Date()) {
        pane.launch.failure = date
    }

    package func paneExited(_ pane: PaneModel, code: Int32) {
        tab(of: pane)?.exited(pane, code: code)
    }

    /// A command in the shell of `pane` finished: an agent typed there is gone, even if it never said goodbye.
    package func commandFinished(in pane: PaneModel) {
        pane.shell.commandEnded()
        if pane.isInShell { app?.scratchAgentRuns.agentLeftShell(of: pane) }
    }

    /// Closes the tab of `pane`, whose shell ended, as with `exit`.
    ///
    /// An agent's tab stays, with its last screen.
    package func paneRequestedClose(_ pane: PaneModel) {
        guard let tab = tab(of: pane), tab.kind == .shell else { return }
        close(tab)
    }

    // MARK: - Saved state

    /// The tabs and sessions to save; `nil` before the first.
    var saved: ScratchState? {
        guard !tabs.isEmpty || !sessions.isEmpty || lastMachine != nil else { return nil }
        return ScratchState(
            tabs: tabs.map(\.saved),
            activeTab: activeTab?.id,
            sessions: sessions,
            lastMachine: lastMachine
        )
    }

    /// Takes the saved tabs and sessions back, `nil` when there are none; a tab starts when it first comes in front of
    /// the window on screen.
    func restore(_ state: ScratchState?) {
        if let state {
            sessions = state.sessions
            lastMachine = state.lastMachine
            tabs = state.tabs.map { saved in
                let tab = ScratchTab(restoring: saved, store: self)
                tab.startsOnceShown = true
                return tab
            }
            activeTab = state.activeTab.flatMap(tab(id:)) ?? tabs.first
        }
        isRestored = true
        let asked = tabToShowOnceRestored.flatMap(tab(id:))
        if showsOnceRestored || asked != nil {
            showsOnceRestored = false
            tabToShowOnceRestored = nil
            show(asked)
        }
    }

    var busyPlaces: [BusyPlace] { tabs.compactMap(\.busyPlace) }
}
