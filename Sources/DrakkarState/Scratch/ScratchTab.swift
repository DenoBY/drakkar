import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

package enum ScratchStartFailure: Sendable, Hashable {
    /// The folder it runs in is gone, or the default one could not be made; `home` is the home folder of its machine,
    /// `nil` when not known.
    case folderNotFound(URL, home: URL?)
    case exited(code: Int32)
    /// The terminal refused to start.
    case terminalRefused
    case hooksUnavailable
    /// Whether its conversation can go on could not be told: the machine is not connected.
    case notConnected
    case shellNotConnected
    /// The server refused to start it, as its host told why.
    case refused(String)
    /// The agent's sign-in on its server expired: it starts once that is signed in again.
    case signInExpired

    /// True when the settings of Scratch can be behind it: the folder they name, or a mode the agent refuses.
    package var isAboutSettings: Bool {
        switch self {
        case .folderNotFound, .exited: true
        case .terminalRefused, .hooksUnavailable, .notConnected, .shellNotConnected, .refused, .signInExpired:
            false
        }
    }

    /// True when its server is what refused: another machine, or the sign-in there, may do.
    package var isServersRefusal: Bool {
        switch self {
        case .refused, .signInExpired: true
        case .folderNotFound, .exited, .terminalRefused, .hooksUnavailable, .notConnected, .shellNotConnected: false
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
        case .shellNotConnected: "Not connected — couldn't open a shell."
        case .refused(let words): words
        case .signInExpired: "sign-in expired"
        }
    }
}

package enum ScratchScreen: Sendable, Hashable {
    /// Nothing to run yet.
    case starting
    case running
    /// The agent's program was not found.
    case agentUnready(AgentUnready)
    case didNotStart(ScratchStartFailure)
    /// The agent ended after it started, such as with `/exit`.
    case ended
}

/// A tab of the Scratch window: one agent's session or one shell, on this Mac or a server.
///
/// Its pane belongs to no project, so project statuses, flows, workspace reports and the agent's session context never
/// see it. Each start takes a new pane: late events of the process it replaces name the old one and go nowhere.
@Observable
package final class ScratchTab: Identifiable {
    package let id: UUID
    package let kind: ScratchTabKind
    /// The program's pane; a new one with each start, `nil` before the first and while one is prepared.
    package internal(set) var pane: PaneModel?
    package internal(set) var customName: String?
    /// The session the agent's tab continues; `nil` before its first and for a shell.
    package internal(set) var session: String?
    /// What ``session`` was called before its agent told it itself.
    var sessionTitle: String?
    /// The agent the tab started last; `nil` before its first and for a shell.
    @ObservationIgnored var startedAgent: AgentKind?
    /// The machine the program runs on, or is to; `nil` for this Mac.
    package internal(set) var machine: HostID?
    /// The folder the program started in; `nil` before it did.
    package internal(set) var folder: URL?
    /// When the connection to its server dropped, for an agent whose session ended with that machine, as one that
    /// restarted: the window offers Resume; `nil` for any other end.
    package internal(set) var endedWithMachine: Date?
    /// The event the user did not see: done, needs you or error; `nil` when there is none.
    package internal(set) var unseenEvent: AgentStatus?
    var startFailure: ScratchStartFailure?
    /// Text to type in the agent's prompt once it is up, for the user to finish and send; `nil` when there is none.
    @ObservationIgnored var unsentText: String?
    /// The server the pane runs on, with the client of its host; `nil` for this Mac.
    @ObservationIgnored var server: (host: HostID, client: HostClient)?
    /// True for a tab of the last launch until it first comes in front: nothing starts before.
    @ObservationIgnored var startsOnceShown = false
    @ObservationIgnored var lastRequest: Request
    /// The start being prepared: a newer request makes an older one give up after its await.
    @ObservationIgnored var preparingID: UUID?
    /// The window the tab is in; `nil` once it closed.
    @ObservationIgnored weak var store: ScratchStore?

    enum Request {
        /// ``ScratchTab/session`` when it has a transcript, else a new one.
        case continueSession
        case newSession
        /// A session picked in the history, which has a transcript.
        case resume(ScratchSessionRecord)
        case shell
    }

    init(id: UUID = UUID(), kind: ScratchTabKind, machine: HostID?, store: ScratchStore) {
        self.id = id
        self.kind = kind
        self.machine = machine
        self.store = store
        lastRequest = kind == .shell ? .shell : .continueSession
    }

    convenience init(restoring saved: ScratchTabRecord, id: UUID? = nil, store: ScratchStore) {
        self.init(id: id ?? saved.id, kind: saved.kind, machine: saved.machine, store: store)
        session = saved.session
        sessionTitle = saved.sessionTitle
        folder = saved.folder
        customName = saved.name
    }

    // MARK: - Reading

    /// The agent the tab goes on with: its session's, else the one it started; `nil` for a new tab.
    var ownAgent: AgentKind? {
        session.flatMap { store?.record(ofSession: $0)?.agent } ?? startedAgent
    }

    /// What the tab's mark stands for: the shell, or an agent, one typed in the shell too.
    package var agent: AgentKind {
        if let pane { return pane.kind }
        return kind == .shell ? .shell : ownAgent ?? store?.mainAgent ?? Settings().mainAgent(for: .scratch)
    }

    package var screen: ScratchScreen {
        if let startFailure { return .didNotStart(startFailure) }
        guard let pane else { return .starting }
        if let missing = pane.launch.unready { return .agentUnready(missing) }
        if pane.launch.failure != nil { return .didNotStart(.terminalRefused) }
        if pane.exit != nil { return .ended }
        if pane.command != nil { return .running }
        return pane.status == .error ? .didNotStart(.hooksUnavailable) : .starting
    }

    package var status: AgentStatus {
        switch screen {
        case .agentUnready, .didNotStart: .error
        default: pane?.displayStatus ?? .idle
        }
    }

    package var statusWord: String {
        switch screen {
        case .starting: kind == .shell || startsOnceShown ? AgentStatus.idle.word : "starting"
        case .agentUnready: AgentStatus.notFound.word
        case .didNotStart: AgentStatus.error.word
        case .running, .ended: pane?.statusWord ?? AgentStatus.idle.word
        }
    }

    /// True until the agent reports in, unless its start already failed: a pane that found no program stays marked as
    /// starting.
    package var isStarting: Bool {
        switch screen {
        case .starting: kind == .agent
        case .running: pane?.isStarting == true
        case .agentUnready, .didNotStart, .ended: false
        }
    }

    package var waitsForSignIn: Bool { startFailure == .signInExpired }

    package var isBusy: Bool {
        guard let pane, !pane.isStarting else { return false }
        return pane.displayStatus.isBusy
    }

    /// The title of ``ScratchScreen/didNotStart(_:)``: `Claude didn't start`.
    package var didNotStartTitle: String {
        "\(agent.displayName) didn't start"
    }

    /// What the tab is called before the user names it and a number tells two apart.
    var automaticName: String {
        if let pane, kind == .shell || pane.names.shown != nil { return pane.title }
        if kind == .shell { return AgentKind.shell.name }
        return sessionTitle ?? ScratchStore.newSessionTitle
    }

    var saved: ScratchTabRecord {
        ScratchTabRecord(
            id: id,
            kind: kind,
            session: session,
            folder: folder,
            machine: machine,
            name: customName,
            sessionTitle: kind == .agent ? pane?.names.shown ?? sessionTitle : nil
        )
    }

    /// The agent's busy place for the quit confirmation; `nil` when quitting interrupts nothing of its own.
    var busyPlace: BusyPlace? {
        guard let store, let pane, pane.kind.isAgent, pane.displayStatus.closingInterrupts else { return nil }
        return BusyPlace(
            project: ScratchStore.name,
            name: store.title(of: self),
            kind: .scratch,
            agent: pane.kind,
            agents: 1,
            status: pane.displayStatus
        )
    }

    // MARK: - What the user did not see

    func markSeen() {
        // Observers wake on every write, even one that changes nothing.
        if unseenEvent != nil { unseenEvent = nil }
    }

    func noteUnseen(from before: AgentStatus) {
        guard let store, let pane else { return }
        let after = pane.displayStatus
        if UnseenEvents.isWork(after) {
            markSeen()
            return
        }
        let questionWithdrawn = after != .needsYou && unseenEvent == .needsYou
        if questionWithdrawn { unseenEvent = nil }
        guard let event = UnseenEvents.event(for: after, from: before), !pane.isQuietAfterRestore,
            !store.isVisible(self)
        else { return }
        unseenEvent = event
    }
}
