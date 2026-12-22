import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// Why the Scratch agent did not start.
package enum ScratchStartFailure: Sendable, Hashable {
    /// The folder its session runs in is gone, or the default one could not be made; `home` is the home folder of
    /// its machine, `nil` when not known.
    case folderNotFound(URL, home: URL?)
    /// Its process ended before the agent reported anything.
    case exited(code: Int32)
    /// The terminal refused to start.
    case terminalRefused
    /// Its settings could not be written, or the hook server does not listen.
    case hooksUnavailable
    /// Whether its conversation can go on could not be told: the machine is not connected.
    case notConnected
    /// The server refused to start it, as its host told why.
    case refused(String)

    /// True when the settings of Scratch can be behind it: the folder they name, or a mode the agent refuses.
    package var isAboutSettings: Bool {
        switch self {
        case .folderNotFound, .exited: true
        case .terminalRefused, .hooksUnavailable, .notConnected, .refused: false
        }
    }

    /// The line under the title.
    package var reason: String {
        switch self {
        case .folderNotFound(let folder, let home): "folder not found: \(PathKey.tilde(folder, home: home))"
        // 0 is often the code of the `login` wrapper around the program: it says nothing about how that ended.
        case .exited(let code): code == 0 ? "exited" : "exited with code \(code)"
        case .terminalRefused: "the terminal could not start"
        case .hooksUnavailable: "hook settings not available"
        case .notConnected: "Not connected — couldn't check this conversation."
        case .refused(let words): words
        }
    }
}

/// What the Scratch window shows under its header.
package enum ScratchScreen: Sendable, Hashable {
    /// Nothing to run yet.
    case starting
    /// The terminal of ``ScratchStore/pane``.
    case running
    /// The agent's program was not found.
    case agentMissing(AgentMissing)
    /// The agent did not start.
    case didNotStart(ScratchStartFailure)
    /// The agent ended after it started, such as with `/exit`.
    case ended
}

/// A session in the Scratch history.
package struct ScratchHistoryRow: Identifiable, Sendable, Hashable {
    package var id: String
    /// The session's title from the agent; ``ScratchStore/newSessionTitle`` until it has a transcript.
    package var title: String
    /// When it was last written; `nil` until it has a transcript.
    package var date: Date?
    /// True for the session in the window.
    package var isCurrent: Bool
    /// The machine it runs on, where it resumes; `nil` for this Mac.
    package var machine: HostID?
}

/// What the Scratch window answers about itself: the UI's controller of it, or a scenario's stand-in.
package protocol ScratchWindowDelegate: AnyObject {
    /// Whether something over the window must be dealt with before it hides.
    var holdsWindow: Bool { get }
    /// Whether the window is on the desktop on screen.
    var isOnActiveDesktop: Bool { get }
}

/// The agent of the Scratch window: one session beside every project window, which hiding the window leaves running
/// and a relaunch resumes.
///
/// Its pane belongs to no tab and no project, so project statuses, flows, workspace reports and the
/// agent's session context never see it. Each start takes a new pane: late events of the process it replaces
/// name the old one and go nowhere.
@Observable
package final class ScratchStore {
    /// The window's name.
    package static let name = "Scratch"
    /// The title of a session that has no transcript yet.
    package static let newSessionTitle = "New session"

    /// What the window asked to run; Try again asks the same.
    private enum Request {
        /// The current session when it has a transcript, else a new one.
        case continueCurrent
        case new
        case resume(ScratchSessionRecord)
    }

    /// The agent's pane; a new one with each start, `nil` before the first and while one is prepared.
    package private(set) var pane: PaneModel?
    static let newSessionAgent = AgentKind.defaultAgent
    package var agent: AgentKind { pane?.kind ?? Self.newSessionAgent }
    /// True while the Scratch window is on screen, on whichever desktop.
    package private(set) var isShown = false
    /// True while the Scratch window has the keyboard; the UI keeps it current.
    package private(set) var isKey = false
    /// True when the Scratch window is to come forward with the keyboard; the UI takes it from there.
    package private(set) var wantsKeyboard = false
    /// The Scratch window, once the UI made it.
    @ObservationIgnored package weak var windowDelegate: (any ScratchWindowDelegate)?
    /// The event the user did not see: done, needs you or error; `nil` when there is none.
    package private(set) var unseenEvent: AgentStatus?
    /// The session the window continues.
    package private(set) var currentSession: String?
    /// The machine the window's agent runs on, and new sessions start on: the one picked last, or the one of the
    /// session resumed; `nil` for this Mac.
    package private(set) var machine: HostID?
    /// When the connection to its server dropped, for an agent whose session ended with that machine, as one that
    /// restarted: the window offers Resume; `nil` for any other end.
    package private(set) var endedWithMachine: Date?
    private var startFailure: ScratchStartFailure?
    private var sessions: [ScratchSessionRecord] = []
    /// The server the agent's pane runs on, with the client of its host; `nil` for this Mac.
    @ObservationIgnored private(set) var server: (host: HostID, client: HostClient)?

    @ObservationIgnored weak var app: (any ScratchApp)?
    @ObservationIgnored private let services: StoreServices
    @ObservationIgnored private var lastRequest = Request.continueCurrent
    /// The start being prepared: a newer request makes an older one give up after its await.
    @ObservationIgnored private var preparingID: UUID?
    /// True once the saved sessions are read: they would replace a session started before that.
    @ObservationIgnored private var isRestored = false
    /// True when the window was asked for before the saved sessions were read.
    @ObservationIgnored private var showsOnceRestored = false
    /// How long a start on a server waits for it to answer, as at a launch, before it says it is not connected.
    @ObservationIgnored var serverWait = Duration.seconds(15)

    private static let log = DrakkarLog(.sessions)

    init(services: StoreServices) {
        self.services = services
    }

    // MARK: - Reading

    /// Whether the user can see the agent: the Scratch window is on the desktop on screen, with Drakkar in front.
    ///
    /// It need not have the keyboard: the window stands beside the one the user types in.
    package var isVisible: Bool {
        guard let app, app.isAppActive, isShown else { return false }
        return windowDelegate?.isOnActiveDesktop ?? true
    }

    /// What the window shows under its header.
    package var screen: ScratchScreen {
        if let startFailure { return .didNotStart(startFailure) }
        guard let pane else { return .starting }
        if let missing = pane.launch.agentMissing { return .agentMissing(missing) }
        if pane.launch.failure != nil { return .didNotStart(.terminalRefused) }
        if pane.exit != nil { return .ended }
        if pane.command != nil { return .running }
        return pane.status == .error ? .didNotStart(.hooksUnavailable) : .starting
    }

    /// The status for the window's dot and the rail's.
    package var status: AgentStatus {
        switch screen {
        case .agentMissing, .didNotStart: .error
        default: pane?.displayStatus ?? .idle
        }
    }

    /// The word next to the window's dot.
    package var statusWord: String {
        switch screen {
        case .starting: "starting"
        case .agentMissing: AgentStatus.notFound.word
        case .didNotStart: AgentStatus.error.word
        case .running, .ended: pane?.statusWord ?? AgentStatus.idle.word
        }
    }

    /// True when New or another session would stop work of the agent, so they ask first.
    package var isBusy: Bool {
        guard let pane, !pane.isStarting else { return false }
        return pane.displayStatus.isBusy
    }

    /// True when New has something to do: a session with a transcript goes to the history, or nothing runs.
    package var canStartNew: Bool {
        switch screen {
        case .didNotStart, .agentMissing, .ended: true
        case .running: pane?.hasTranscript == true
        case .starting: false
        }
    }

    /// The title of ``ScratchScreen/didNotStart(_:)``: `claude didn't start`.
    package var didNotStartTitle: String {
        "\(agent.name) didn't start"
    }

    /// The folder new sessions start in unless the settings name another.
    package var defaultFolder: URL {
        (services.supportFolder ?? FileManager.default.temporaryDirectory)
            .appending(path: ScratchSettings.defaultFolderName, directoryHint: .isDirectory)
    }

    /// The machine of each session of a server, by the session's id: this Mac's are not listed.
    package var sessionMachines: [String: HostID] {
        var machines: [String: HostID] = [:]
        for session in sessions { if let machine = session.machine { machines[session.id] = machine } }
        return machines
    }

    /// The sessions of the window on every machine: the current one first, the others newest first.
    ///
    /// Those their machine does not know any more are left out; a server that does not answer lists its sessions as it
    /// last did.
    package func history() async -> [ScratchHistoryRow] {
        var byID: [String: SessionSummary] = [:]
        var answered: Set<HostID?> = []
        for (machine, records) in Dictionary(grouping: sessions, by: \.machine) {
            guard let store = sessionStore(of: machine) else { continue }
            let folders = Array(Set(records.map(\.folder)))
            let listed = await store.sessions(in: SessionScope(directories: folders))
            // A server whose list failed answers none: its sessions show as it last told them.
            if machine == nil || !listed.isEmpty { answered.insert(machine) }
            for summary in listed where byID[summary.id] == nil { byID[summary.id] = summary }
        }
        // Read after the awaits: the sessions and the current one may have changed meanwhile.
        rememberTitles(byID)
        let current = currentSession
        let rows: [ScratchHistoryRow] = sessions.compactMap { record in
            if let summary = byID[record.id] {
                return ScratchHistoryRow(
                    id: record.id,
                    title: summary.title,
                    date: summary.updatedAt,
                    isCurrent: record.id == current,
                    machine: record.machine
                )
            }
            // A machine that answered without it no longer knows it; one that did not answer shows what it told.
            guard !answered.contains(record.machine) || record.id == current else { return nil }
            return ScratchHistoryRow(
                id: record.id,
                title: record.known?.title ?? Self.newSessionTitle,
                date: record.known?.date,
                isCurrent: record.id == current,
                machine: record.machine
            )
        }
        let earlier = rows.filter { !$0.isCurrent && $0.date != nil }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        guard let current else { return earlier }
        let row =
            rows.first(where: \.isCurrent)
            ?? ScratchHistoryRow(id: current, title: Self.newSessionTitle, date: nil, isCurrent: true, machine: machine)
        return [row] + earlier
    }

    /// The sessions of `machine`, this Mac's for `nil`; `nil` while that server does not answer.
    private func sessionStore(of machine: HostID?) -> (any SessionStore)? {
        guard let machine else { return services.sessions }
        return answering(machine)?.sessions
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

    // MARK: - Showing

    /// Brings the Scratch window forward with the keyboard, and starts the agent if it never ran; before the saved
    /// sessions are read, that happens as soon as they are.
    package func show() {
        guard isRestored else {
            showsOnceRestored = true
            return
        }
        let wasHidden = !isShown
        if wasHidden { isShown = true }
        wantsKeyboard = true
        if pane == nil, startFailure == nil, preparingID == nil {
            begin(.continueCurrent)
        } else if wasHidden, case .agentMissing = screen {
            // Whether the program was installed meanwhile is looked at again each time the window shows.
            retry()
        }
        app?.visibilityChanged()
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
        if isShown { isShown = false }
        if isKey { isKey = false }
        keyboardRequestHandled()
    }

    /// Takes the unseen event off: the user sees the window.
    func markSeen() {
        // Observers wake on every write, even one that changes nothing.
        if unseenEvent != nil { unseenEvent = nil }
    }

    // MARK: - Sessions

    /// Stops the agent and starts a new session; the old one stays in the history.
    package func new() {
        begin(.new)
    }

    /// Stops the agent and starts a new session on `host`, the machine picked in the header; `nil` for this Mac.
    ///
    /// New sessions start there from now on, also after a relaunch.
    package func start(on host: HostID?) {
        if machine != host { machine = host }
        app?.scheduleSave()
        begin(.new)
    }

    /// Stops the agent and continues session `id` of the history, in its own folder.
    package func resume(_ id: String) {
        guard id != currentSession || pane == nil || pane?.exit != nil,
            let session = sessions.first(where: { $0.id == id })
        else { return }
        begin(.resume(session))
    }

    /// Asks for the start that did not work again.
    package func retry() {
        begin(lastRequest)
    }

    /// Goes back to the conversation of the agent that exited, or starts anew when it never got one.
    package func resumeEnded() {
        begin(.continueCurrent)
    }

    private func begin(_ request: Request) {
        stopAgent()
        lastRequest = request
        startFailure = nil
        let id = UUID()
        preparingID = id
        Task { [weak self] in
            guard let self else { return }
            let target = await target(of: request)
            // Re-check after await: a newer request may have replaced this one.
            guard preparingID == id else { return }
            guard let target else {
                // The session stays: its transcript may well be there.
                preparingID = nil
                startFailure = .notConnected
                return
            }
            // A server's host makes its Scratch folder as it starts the agent there.
            let isReady = target.server == nil ? await folderIsReady(target.folder) : true
            // Re-check after await: a newer request may have replaced this one.
            guard preparingID == id else { return }
            start(target, folderIsReady: isReady)
        }
    }

    /// Reaches the agent's server through `client` from now on, the client that took the place of the one it had.
    func serverMoved(to client: HostClient) {
        server?.client = client
    }

    /// Replaces the agent of the window: the terminal of its pane stops once the pane is gone.
    private func stopAgent() {
        if endedWithMachine != nil { endedWithMachine = nil }
        guard let pane else { return }
        app?.scratchAgentRuns.agentsStopped([pane])
        if !pane.hasTranscript, let session = pane.sessionID { forget(session) }
        self.pane = nil
        if server != nil {
            server = nil
            // Its server forgets where it ran.
            app?.scratchServerAgents.placeServerAgents()
        }
    }

    /// Takes off a session whose agent never got a prompt: nothing can resume it.
    private func forget(_ session: String) {
        sessions.removeAll { $0.id == session }
        if currentSession == session { currentSession = nil }
    }

    /// What a request starts; `nil` when whether the current session can go on cannot be told, or its server does not
    /// answer.
    private func target(of request: Request) async -> ScratchTarget? {
        switch request {
        case .continueCurrent:
            guard let session = sessions.first(where: { $0.id == currentSession }) else {
                return await newTarget(on: machine)
            }
            return await continueTarget(of: session)
        case .new:
            return await newTarget(on: machine)
        case .resume(let session):
            guard let machine = session.machine else { return resumeTarget(session, server: nil) }
            guard case .answers(let server) = await reach(machine) else { return nil }
            return resumeTarget(session, server: (machine, server.client))
        }
    }

    /// The current `session` again when it has a transcript, else a new one in its place.
    private func continueTarget(of session: ScratchSessionRecord) async -> ScratchTarget? {
        guard let machine = session.machine else {
            guard let found = await services.sessions.hasTranscript(ofSession: session.id) else { return nil }
            return found ? resumeTarget(session, server: nil) : await newTarget(replacing: session, on: nil)
        }
        switch await reach(machine) {
        case .gone:
            // Its server left the list: the window goes on on this Mac.
            return await newTarget(replacing: session, on: nil)
        case .silent:
            return nil
        case .answers(let server):
            guard let found = await server.sessions.hasTranscript(ofSession: session.id) else { return nil }
            return found
                ? resumeTarget(session, server: (machine, server.client))
                : await newTarget(replacing: session, on: machine)
        }
    }

    private func resumeTarget(_ session: ScratchSessionRecord, server: (host: HostID, client: HostClient)?)
        -> ScratchTarget
    {
        ScratchTarget(start: .resume(sessionID: session.id), folder: session.folder, server: server)
    }

    /// A new session in place of `session`, which has no transcript and goes once the start goes ahead.
    private func newTarget(replacing session: ScratchSessionRecord, on host: HostID?) async -> ScratchTarget? {
        var target = await newTarget(on: host)
        target?.replacedEmptySession = session.id
        return target
    }

    /// A new session on `host`: on this Mac in the folder the settings name now, on a server in its Scratch folder.
    ///
    /// - Returns: `nil` while that server does not answer; a session on this Mac for a server gone from the list.
    private func newTarget(on host: HostID?) async -> ScratchTarget? {
        guard let host else { return newTarget }
        switch await reach(host) {
        case .gone: return newTarget
        case .silent: return nil
        case .answers(let server):
            return ScratchTarget(start: .new(sessionID: UUID()), folder: server.folder, server: (host, server.client))
        }
    }

    /// How the server `host` is reached for a start.
    private enum Reach {
        /// It is not in the machine list any more.
        case gone
        /// It did not answer within ``ScratchStore/serverWait``.
        case silent
        /// Its host answers.
        case answers(AnsweringServer)
    }

    /// The server `host` once it answers, waiting for it as at a launch, when it may not have connected yet.
    private func reach(_ host: HostID) async -> Reach {
        await app?.machines.serversLoaded()
        let clock = ContinuousClock()
        let deadline = clock.now + serverWait
        while true {
            // Re-check after await: the list and what answers change meanwhile.
            guard let machines = app?.machines, machines.serverName(of: host) != nil else { return .gone }
            if let answering = answering(host) { return .answers(answering) }
            guard clock.now < deadline else { return .silent }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The server `host` while it answers; `nil` while it does not.
    private func answering(_ host: HostID) -> AnsweringServer? {
        guard let machines = app?.machines, let name = machines.serverName(of: host),
            let reach = machines.reached[name], reach.hostId == host, let client = machines.link(of: name)?.client
        else { return nil }
        let scratch =
            reach.scratch
            ?? reach.home.appending(path: ScratchStore.serverFolder, directoryHint: .isDirectory)
        // The same sessions a place of the server reads there.
        let sessions =
            services.serverParts?(ServerPlace(client: client, home: reach.home, name: name)).sessions
            ?? HostSessionStore(client: client)
        return AnsweringServer(client: client, folder: scratch, sessions: sessions)
    }

    /// The Scratch folder of a server under its home, for a host that does not tell it.
    static let serverFolder = ".drakkar-host/scratch"

    /// The value of ``ScratchSettings/folder`` that names `folder`.
    ///
    /// - Parameter folder: The folder new sessions are to start in.
    /// - Returns: `nil` for the default folder, which the settings do not name.
    package func folderSetting(naming folder: URL) -> String? {
        guard PathKey.normalized(folder) != PathKey.normalized(defaultFolder) else { return nil }
        // swiftlint:disable:next path_key_by_hand - the saved setting keeps its trailing slash: not a key
        return folder.standardizedFileURL.path(percentEncoded: false)
    }

    /// A new session in the folder the settings name now.
    private var newTarget: ScratchTarget {
        ScratchTarget(start: .new(sessionID: UUID()), folder: folderFromSettings)
    }

    /// The folder new sessions start in as the settings name it now.
    package var folderFromSettings: URL {
        let setting = app?.settings.scratch.folder?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !setting.isEmpty else { return defaultFolder }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return WorktreeLocation.root(setting: setting, home: home)
            ?? URL(filePath: setting, directoryHint: .isDirectory)
    }

    /// Starts the agent of `target` once its folder is ready; `folderIsReady` `nil` when its machine could not tell.
    private func start(_ target: ScratchTarget, folderIsReady: Bool?) {
        preparingID = nil
        if let empty = target.replacedEmptySession { forget(empty) }
        guard folderIsReady == true else {
            startFailure =
                folderIsReady == nil
                ? .notConnected : .folderNotFound(target.folder, home: app?.machines.home(of: target.server?.host))
            // The agent it replaced may have left a session nothing can resume.
            app?.scheduleSave()
            return
        }
        let pane = PaneModel(kind: Self.newSessionAgent, directory: target.folder)
        let session: String
        switch target.start {
        case .new(let id), .request(let id, _), .fork(_, let id): session = id.uuidString.lowercased()
        case .resume(let id):
            session = id
            // What a resumed session reports before its first work is old news.
            pane.isQuietAfterRestore = true
        }
        pane.sessionID = session
        self.pane = pane
        let host = target.server?.host
        // The window's machine follows its session, as one of another machine resumed.
        if machine != host { machine = host }
        makeCurrent(ScratchSessionRecord(id: session, folder: target.folder, machine: host))
        if let server = target.server {
            self.server = server
            app?.scratchServerAgents.launchScratchServerAgent(
                in: pane,
                start: target.start,
                on: server.host,
                client: server.client
            )
        } else {
            app?.scratchAgentRuns.launchAgent(in: pane, start: target.start)
        }
        app?.scheduleSave()
    }

    /// The server refused to start the agent of `pane`, in `words`.
    func serverRefused(_ pane: PaneModel, _ words: String) {
        guard pane === self.pane else { return }
        startFailure = .refused(words)
    }

    /// True when `folder` is there, the default one made if needed; `nil` when its machine cannot tell.
    private func folderIsReady(_ folder: URL) async -> Bool? {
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

    /// Moves the window onto the session its pane is on now: `/clear` or a fork of a session that runs elsewhere
    /// started it instead of the old one, which stays in the history.
    func followSession(of pane: PaneModel) {
        guard pane === self.pane, let session = pane.sessionID else { return }
        makeCurrent(ScratchSessionRecord(id: session, folder: pane.directory, machine: server?.host))
        app?.scheduleSave()
    }

    /// Puts `session` first as the window's, with what the history knew of it.
    private func makeCurrent(_ session: ScratchSessionRecord) {
        var session = session
        if let earlier = sessions.first(where: { $0.id == session.id }), earlier.machine == session.machine {
            session.known = earlier.known
        }
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        currentSession = session.id
    }

    // MARK: - The agent's terminal

    /// The terminal of `pane` is up.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the window for nothing.
        if pane.launch.failure != nil { pane.launch.failure = nil }
    }

    /// The terminal of `pane` could not be created.
    package func paneDidNotStart(_ pane: PaneModel, at date: Date = Date()) {
        pane.launch.failure = date
    }

    /// The process of `pane` ended: before the agent reported anything it did not start, after that the
    /// session is over.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        guard pane === self.pane, pane.kind.isAgent, pane.command != nil, pane.exit == nil else { return }
        guard server != nil, let terminals = services.serverTerminals else {
            noteExit(of: pane, code: code)
            return
        }
        // A server's session may have ended with its machine: the window tells that rather than an exit.
        Task { [weak self] in
            let ended = await terminals.endedWithMachine(pane: pane.id)
            // Re-check after await: another agent may have replaced this one meanwhile.
            guard let self, pane === self.pane, pane.exit == nil else { return }
            endedWithMachine = ended
            noteExit(of: pane, code: code)
        }
    }

    private func noteExit(of pane: PaneModel, code: Int32) {
        // A session that ended with its server was attached and ran before, whatever its agent reported.
        let didNotStart = pane.isStarting && endedWithMachine == nil
        app?.scratchAgentRuns.endSubagentSessions(of: [pane])
        let before = pane.displayStatus
        if let app { app.scratchAgentRuns.agentExited(pane, code: code) } else { pane.noteExit(code: code) }
        if didNotStart { startFailure = .exited(code: code) }
        // An `/exit` after the start is the user's own doing: no notice and no dot.
        if didNotStart || code != 0 { app?.scratchAgentRuns.scratchStatusChanged(of: pane, from: before) }
    }

    /// Rings the rail's dot when the agent finished, needs the user or failed out of sight.
    func noteUnseen(of pane: PaneModel, from before: AgentStatus) {
        let after = pane.displayStatus
        if UnseenEvents.isWork(after) {
            if unseenEvent != nil { unseenEvent = nil }
            return
        }
        let questionWithdrawn = after != .needsYou && unseenEvent == .needsYou
        if questionWithdrawn { unseenEvent = nil }
        guard let event = UnseenEvents.event(for: after, from: before), !pane.isQuietAfterRestore, !isVisible
        else { return }
        unseenEvent = event
    }

    // MARK: - Saved state

    /// The sessions to save; `nil` before the first.
    var saved: ScratchState? {
        guard !sessions.isEmpty || machine != nil else { return nil }
        return ScratchState(currentSession: currentSession, sessions: sessions, lastMachine: machine)
    }

    /// Takes the saved sessions back, `nil` when there are none; the agent starts when the window first opens.
    func restore(_ state: ScratchState?) {
        if let state {
            sessions = state.sessions
            currentSession = state.currentSession
            machine = state.lastMachine
        }
        isRestored = true
        if showsOnceRestored {
            showsOnceRestored = false
            show()
        }
    }

    /// The agent's busy place for the quit confirmation; `nil` when quitting interrupts nothing of its own.
    var busyPlace: BusyPlace? {
        guard let pane, pane.kind.isAgent, pane.displayStatus.closingInterrupts else { return nil }
        return BusyPlace(
            project: Self.name,
            name: pane.names.title ?? Self.name,
            kind: .scratch,
            agent: pane.kind,
            agents: 1,
            status: pane.displayStatus
        )
    }
}

/// A server that answers, as a start of the Scratch agent reaches it.
private struct AnsweringServer {
    /// The client of its host.
    var client: HostClient
    /// Its Scratch folder.
    var folder: URL
    /// Its sessions, as a place of the server reads them there.
    var sessions: any SessionStore
}

/// What a start of the Scratch agent runs, and where.
private struct ScratchTarget {
    var start: AgentStart
    var folder: URL
    /// The server it runs on, with the client of its host; `nil` for this Mac.
    var server: (host: HostID, client: HostClient)?
    /// The session this start replaces because it has no transcript.
    ///
    /// It goes only when the start goes ahead: a newer request may be about the same session.
    var replacedEmptySession: String?
}
