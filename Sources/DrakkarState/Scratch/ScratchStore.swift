import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation
import os

/// Why the Scratch agent did not start.
package enum ScratchStartFailure: Sendable, Hashable {
    /// The folder its session runs in is gone, or the default one could not be made.
    case folderNotFound(URL)
    /// Its process ended before the agent reported anything.
    case exited(code: Int32)
    /// The terminal refused to start.
    case terminalRefused
    /// Its settings could not be written, or the hook server does not listen.
    case hooksUnavailable
    /// Whether its conversation can go on could not be told: the machine is not connected.
    case notConnected

    /// True when the settings of Scratch can be behind it: the folder they name, or a mode the agent refuses.
    package var isAboutSettings: Bool {
        switch self {
        case .folderNotFound, .exited: true
        case .terminalRefused, .hooksUnavailable, .notConnected: false
        }
    }

    /// The line under the title.
    package var reason: String {
        switch self {
        case .folderNotFound(let folder):
            "folder not found: \((folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)"
        // 0 is often the code of the `login` wrapper around the program: it says nothing about how that ended.
        case .exited(let code): code == 0 ? "exited" : "exited with code \(code)"
        case .terminalRefused: "the terminal could not start"
        case .hooksUnavailable: "hook settings not available"
        case .notConnected: "Not connected — couldn't check this conversation."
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
    /// True while the Scratch window is on screen, on whichever desktop.
    package private(set) var isShown = false
    /// True while the Scratch window has the keyboard; the UI keeps it current.
    package private(set) var isKey = false
    /// True when the Scratch window is to come forward with the keyboard; the UI takes it from there.
    package private(set) var wantsKeyboard = false
    /// Answers whether something over the Scratch window must be dealt with before it hides; the UI sets it.
    @ObservationIgnored package var holdsWindow: (() -> Bool)?
    /// Answers whether the Scratch window is on the desktop on screen; the UI sets it.
    @ObservationIgnored package var isOnActiveDesktop: (() -> Bool)?
    /// The event the user did not see: done, needs you or error; `nil` when there is none.
    package private(set) var unseenEvent: AgentStatus?
    /// The session the window continues.
    package private(set) var currentSession: String?
    private var startFailure: ScratchStartFailure?
    private var sessions: [ScratchSessionRecord] = []

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let services: StoreServices
    @ObservationIgnored private var lastRequest = Request.continueCurrent
    /// The start being prepared: a newer request makes an older one give up after its await.
    @ObservationIgnored private var preparingID: UUID?
    /// True once the saved sessions are read: they would replace a session started before that.
    @ObservationIgnored private var isRestored = false
    /// True when the window was asked for before the saved sessions were read.
    @ObservationIgnored private var showsOnceRestored = false

    private static let log = Logger(subsystem: "dev.drakkar", category: "session")

    init(services: StoreServices) {
        self.services = services
    }

    // MARK: - Reading

    /// Whether the user can see the agent: the Scratch window is on the desktop on screen, with Drakkar in front.
    ///
    /// It need not have the keyboard: the window stands beside the one the user types in.
    package var isVisible: Bool {
        guard let app, app.isActive, isShown else { return false }
        return isOnActiveDesktop?() ?? true
    }

    /// What the window shows under its header.
    package var screen: ScratchScreen {
        if let startFailure { return .didNotStart(startFailure) }
        guard let pane else { return .starting }
        if let missing = pane.agentMissing { return .agentMissing(missing) }
        if pane.startFailure != nil { return .didNotStart(.terminalRefused) }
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
        "\((pane?.kind ?? .defaultAgent).name) didn't start"
    }

    /// The folder new sessions start in unless the settings name another.
    package var defaultFolder: URL {
        (services.supportFolder ?? FileManager.default.temporaryDirectory)
            .appending(path: ScratchSettings.defaultFolderName, directoryHint: .isDirectory)
    }

    /// The sessions of the window: the current one first, the others newest first, without those the agent
    /// does not know any more.
    package func history() async -> [ScratchHistoryRow] {
        let folders = Set(sessions.map(\.folder))
        let summaries = await services.sessions.sessions(in: SessionScope(directories: Array(folders)))
        let byID = Dictionary(summaries.map { ($0.id, $0) }) { first, _ in first }
        // Read after the await: the current session may have changed meanwhile.
        let current = currentSession
        let earlier = sessions.filter { $0.id != current }.compactMap { byID[$0.id] }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { ScratchHistoryRow(id: $0.id, title: $0.title, date: $0.updatedAt, isCurrent: false) }
        guard let current else { return earlier }
        let summary = byID[current]
        let row = ScratchHistoryRow(
            id: current,
            title: summary?.title ?? Self.newSessionTitle,
            date: summary?.updatedAt,
            isCurrent: true
        )
        return [row] + earlier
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

    /// Answers the rail's icon, a plain switch: hides the window whenever it is shown, else shows it.
    package func switchShown() {
        if isShown { hide() } else { show() }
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
        guard holdsWindow?() != true else { return }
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
            let isReady = await folderIsReady(target.folder)
            // Re-check after await: a newer request may have replaced this one.
            guard preparingID == id else { return }
            start(target, folderIsReady: isReady)
        }
    }

    /// Replaces the agent of the window: the terminal of its pane stops once the pane is gone.
    private func stopAgent() {
        guard let pane else { return }
        app?.agentsStopped([pane])
        if !pane.hasTranscript, let session = pane.sessionID { forget(session) }
        self.pane = nil
    }

    /// Takes off a session whose agent never got a prompt: nothing can resume it.
    private func forget(_ session: String) {
        sessions.removeAll { $0.id == session }
        if currentSession == session { currentSession = nil }
    }

    /// What a request starts; `nil` when whether the current session can go on cannot be told.
    private func target(of request: Request) async -> ScratchTarget? {
        switch request {
        case .continueCurrent:
            guard let session = sessions.first(where: { $0.id == currentSession }) else { return newTarget }
            guard let found = await services.sessions.hasTranscript(ofSession: session.id) else { return nil }
            if found {
                return ScratchTarget(start: .resume(sessionID: session.id), folder: session.folder)
            }
            var target = newTarget
            target.replacedEmptySession = session.id
            return target
        case .new:
            return newTarget
        case .resume(let session):
            return ScratchTarget(start: .resume(sessionID: session.id), folder: session.folder)
        }
    }

    /// The value of ``ScratchSettings/folder`` that names `folder`.
    ///
    /// - Parameter folder: The folder new sessions are to start in.
    /// - Returns: `nil` for the default folder, which the settings do not name.
    package func folderSetting(naming folder: URL) -> String? {
        guard PathKey.normalized(folder) != PathKey.normalized(defaultFolder) else { return nil }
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
            startFailure = folderIsReady == nil ? .notConnected : .folderNotFound(target.folder)
            // The agent it replaced may have left a session nothing can resume.
            app?.scheduleSave()
            return
        }
        let pane = PaneModel(kind: .defaultAgent, directory: target.folder)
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
        makeCurrent(ScratchSessionRecord(id: session, folder: target.folder))
        app?.launchAgent(in: pane, start: target.start)
        app?.scheduleSave()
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
            Self.log.error("Scratch folder not made: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    /// Moves the window onto the session its pane is on now: `/clear` or a fork of a session that runs elsewhere
    /// started it instead of the old one, which stays in the history.
    func followSession(of pane: PaneModel) {
        guard pane === self.pane, let session = pane.sessionID else { return }
        makeCurrent(ScratchSessionRecord(id: session, folder: pane.directory))
        app?.scheduleSave()
    }

    private func makeCurrent(_ session: ScratchSessionRecord) {
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        currentSession = session.id
    }

    // MARK: - The agent's terminal

    /// The terminal of `pane` is up.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the window for nothing.
        if pane.startFailure != nil { pane.startFailure = nil }
    }

    /// The terminal of `pane` could not be created.
    package func paneDidNotStart(_ pane: PaneModel, at date: Date = Date()) {
        pane.startFailure = date
    }

    /// The process of `pane` ended: before the agent reported anything it did not start, after that the
    /// session is over.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        guard pane === self.pane, pane.kind.isAgent, pane.command != nil, pane.exit == nil else { return }
        let didNotStart = pane.isStarting
        app?.endSubagentSessions(of: [pane])
        let before = pane.displayStatus
        if let app { app.agentExited(pane, code: code) } else { pane.noteExit(code: code) }
        if didNotStart { startFailure = .exited(code: code) }
        // An `/exit` after the start is the user's own doing: no notice and no dot.
        if didNotStart || code != 0 { app?.scratchStatusChanged(of: pane, from: before) }
    }

    /// Rings the rail's dot when the agent finished, needs the user or failed out of sight.
    func noteUnseen(of pane: PaneModel, from before: AgentStatus) {
        let after = pane.displayStatus
        if UnseenEvents.isWork(after) {
            if unseenEvent != nil { unseenEvent = nil }
            return
        }
        guard let event = UnseenEvents.event(for: after, from: before), !pane.isQuietAfterRestore, !isVisible
        else { return }
        unseenEvent = event
    }

    // MARK: - Saved state

    /// The sessions to save; `nil` before the first.
    var saved: ScratchState? {
        sessions.isEmpty ? nil : ScratchState(currentSession: currentSession, sessions: sessions)
    }

    /// Takes the saved sessions back, `nil` when there are none; the agent starts when the window first opens.
    func restore(_ state: ScratchState?) {
        if let state {
            sessions = state.sessions
            currentSession = state.currentSession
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
            name: pane.sessionTitle ?? Self.name,
            kind: .scratch,
            agent: pane.kind,
            agents: 1,
            status: pane.displayStatus
        )
    }
}

/// What a start of the Scratch agent runs, and where.
private struct ScratchTarget {
    var start: AgentStart
    var folder: URL
    /// The session this start replaces because it has no transcript.
    ///
    /// It goes only when the start goes ahead: a newer request may be about the same session.
    var replacedEmptySession: String?
}
