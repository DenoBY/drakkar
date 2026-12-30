import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

private nonisolated let scratchTabLog = DrakkarLog(.sessions)

extension ScratchTab {
    // MARK: - Requests

    package func startNewSession() {
        begin(.newSession)
    }

    package func startOnThisMac() {
        machine = nil
        store?.agentTabOpened(on: nil)
        begin(.newSession)
    }

    /// Asks for the start that did not work again.
    package func retry() {
        begin(lastRequest)
    }

    /// Goes back to the conversation of the agent that exited, or starts anew when it never got one.
    package func resumeEnded() {
        begin(.continueSession)
    }

    /// The tab came in front of the window on screen: a tab of the last launch starts now, and a program that was not
    /// found is looked for again, as it may be installed meanwhile.
    func cameForward() {
        if startsOnceShown { retry() } else if case .agentUnready = screen { retry() }
    }

    @discardableResult
    func begin(_ request: Request) -> Task<Void, Never>? {
        startsOnceShown = false
        stopProgram()
        lastRequest = request
        startFailure = nil
        if kind == .agent, let machine, store?.signIns?.isSignInExpired(of: agent, on: machine) == true {
            preparingID = nil
            startFailure = .signInExpired
            return nil
        }
        let id = UUID()
        preparingID = id
        return Task { [weak self] in
            guard let self else { return }
            let target = await target(of: request)
            // Re-check after await: a newer request may have replaced this one, or the tab closed.
            guard preparingID == id else { return }
            guard let target else {
                // The session stays: its transcript may well be there.
                preparingID = nil
                startFailure = notConnected
                return
            }
            // A server's host makes its Scratch folder as something starts there.
            let isReady = target.server == nil ? await store?.folderIsReady(target.folder) : true
            // Re-check after await: a newer request may have replaced this one, or the tab closed.
            guard preparingID == id else { return }
            start(target, folderIsReady: isReady)
        }
    }

    private var notConnected: ScratchStartFailure { kind == .shell ? .shellNotConnected : .notConnected }

    func close() {
        preparingID = nil
        stopProgram()
        store = nil
    }

    private func stopProgram() {
        if endedWithMachine != nil { endedWithMachine = nil }
        guard let pane else { return }
        store?.app?.scratchAgentRuns.agentsStopped([pane])
        if let unused = pane.launch.model { model = unused }
        if kind == .agent {
            sessionTitle = pane.names.shown ?? sessionTitle
            if !pane.hasTranscript, let session = pane.sessionID { forget(session) }
        }
        self.pane = nil
        if server != nil {
            server = nil
            // Its server forgets where it ran.
            store?.app?.scratchServerAgents.placeServerAgents()
        }
    }

    /// Takes off a session whose agent never got a prompt: nothing can resume it.
    private func forget(_ session: String) {
        store?.forget(session: session)
        if self.session == session {
            self.session = nil
            sessionTitle = nil
        }
    }

    // MARK: - What to start, and where

    private struct Target {
        enum Program {
            case agent(AgentKind, AgentStart)
            case shell
        }

        var program: Program
        var folder: URL
        var server: AnsweringServer?
        /// The session this start replaces because it has no transcript.
        ///
        /// It goes only when the start goes ahead: a newer request may be about the same session.
        var replacedEmptySession: String?
    }

    private func target(of request: Request) async -> Target? {
        guard let store else { return nil }
        switch request {
        case .continueSession:
            guard let session = session.flatMap(store.record(ofSession:)) else { return await newTarget(on: machine) }
            return await continueTarget(of: session)
        case .newSession:
            return await newTarget(on: machine)
        case .task(let prompt):
            return await newTarget(on: machine, start: .request(prompt: prompt))
        case .resume(let session):
            guard let machine = session.machine else { return resumeTarget(session, server: nil) }
            guard case .answers(let server) = await store.servers.reach(machine) else { return nil }
            return resumeTarget(session, server: server)
        case .shell:
            return await newTarget(on: machine)
        }
    }

    /// `session` again when it has a transcript, else a new one in its place.
    private func continueTarget(of session: ScratchSessionRecord) async -> Target? {
        guard let store else { return nil }
        guard let machine = session.machine else {
            guard let found = await store.hasTranscriptHere(session.id) else { return nil }
            return found ? resumeTarget(session, server: nil) : await newTarget(replacing: session, on: nil)
        }
        switch await store.servers.reach(machine) {
        case .gone:
            // Its server left the list: the tab goes on on this Mac.
            return await newTarget(replacing: session, on: nil)
        case .silent:
            return nil
        case .answers(let server):
            guard let found = await server.sessions.hasTranscript(ofSession: session.id) else { return nil }
            return found
                ? resumeTarget(session, server: server) : await newTarget(replacing: session, on: machine)
        }
    }

    private func resumeTarget(_ session: ScratchSessionRecord, server: AnsweringServer?) -> Target {
        Target(program: .agent(session.agent, .resume(sessionID: session.id)), folder: session.folder, server: server)
    }

    /// A new session in place of `session`, which has no transcript and goes once the start goes ahead.
    private func newTarget(replacing session: ScratchSessionRecord, on host: HostID?) async -> Target? {
        var target = await newTarget(on: host)
        target?.replacedEmptySession = session.id
        return target
    }

    /// A new session, or the shell, on `host`: on this Mac in the folder the settings name now, on a server in its
    /// Scratch folder; a shell opened before goes back to its folder.
    ///
    /// - Returns: `nil` while that server does not answer; a start on this Mac for a server gone from the list.
    private func newTarget(on host: HostID?, start: AgentStart = .new()) async -> Target? {
        guard let store else { return nil }
        let program: Target.Program = kind == .shell ? .shell : .agent(ownAgent ?? store.mainAgent(on: host), start)
        let ownFolder = kind == .shell ? folder : nil
        guard let host else {
            if let ownFolder, await store.folderIsReady(ownFolder) != false {
                return Target(program: program, folder: ownFolder)
            }
            return Target(program: program, folder: store.folderFromSettings)
        }
        switch await store.servers.reach(host) {
        case .gone: return Target(program: program, folder: store.folderFromSettings)
        case .silent: return nil
        case .answers(let server): return Target(program: program, folder: ownFolder ?? server.folder, server: server)
        }
    }

    // MARK: - Starting

    private func start(_ target: Target, folderIsReady: Bool?) {
        preparingID = nil
        if let empty = target.replacedEmptySession { forget(empty) }
        guard folderIsReady == true else {
            let home = store?.app?.machines.home(of: target.server?.host)
            startFailure = folderIsReady == nil ? notConnected : .folderNotFound(target.folder, home: home)
            // The agent it replaced may have left a session nothing can resume.
            store?.app?.scheduleSave()
            return
        }
        // The tab's machine follows its session, as one of a server gone from the list.
        if machine != target.server?.host { machine = target.server?.host }
        server = target.server.map { ($0.host, $0.client) }
        folder = target.folder
        switch target.program {
        case .agent(let agent, let start): startAgent(agent, start, in: target.folder)
        case .shell: startShell(in: target.folder)
        }
        store?.app?.scheduleSave()
    }

    private func startAgent(_ agent: AgentKind, _ start: AgentStart, in folder: URL) {
        pickedAgent = agent
        let pane = PaneModel(kind: agent, directory: folder)
        (pane.launch.model, model) = (model, nil)
        let start = start.givingID(pane.kind.newSessionID())
        if case .resume = start {
            pane.names.saved = sessionTitle
            // What a resumed session reports before its first work is old news.
            pane.isQuietAfterRestore = true
        } else {
            sessionTitle = nil
        }
        self.pane = pane
        session = start.runningSession
        if let session {
            store?.keep(ScratchSessionRecord(id: session, agent: agent, folder: folder, machine: machine))
        }
        if let server {
            store?.app?.scratchServerAgents.launchScratchServerAgent(
                in: pane,
                start: start,
                on: server.host,
                client: server.client
            )
        } else {
            store?.app?.scratchAgentRuns.launchAgent(in: pane, start: start)
        }
    }

    func goOn(in pane: PaneModel, session: String?, on server: (host: HostID, client: HostClient)) {
        startsOnceShown = false
        preparingID = nil
        startFailure = nil
        lastRequest = .continueSession
        pickedAgent = pane.kind
        machine = server.host
        self.server = server
        folder = pane.directory
        sessionTitle = self.pane?.names.shown ?? sessionTitle
        pane.names.saved = sessionTitle
        self.pane = pane
        guard let session else { return }
        self.session = session
        store?.keep(ScratchSessionRecord(id: session, agent: pane.kind, folder: pane.directory, machine: server.host))
    }

    func startOnceShown() {
        pane = nil
        server = nil
        startsOnceShown = true
        lastRequest = .continueSession
    }

    /// Starts the login shell, without the secrets of the connections: only the agents' tabs get them.
    private func startShell(in folder: URL) {
        guard let store else { return }
        let pane = PaneModel(kind: .shell, directory: folder)
        pane.prepareForShell()
        self.pane = pane
        guard let client = server?.client else {
            let shell = store.app?.settings.shell
            pane.runShell(shell, environment: store.services.shellEnvironment(of: pane, shell: shell))
            return
        }
        guard let terminals = store.services.serverTerminals else {
            startFailure = .terminalRefused
            return
        }
        Task { [weak self] in
            do {
                try await pane.openServerSession(on: client, through: terminals) { self?.pane === pane }
            } catch {
                scratchTabLog.error("The server did not open a Scratch shell", error: error)
                self?.serverRefused(pane, ErrorText.of(error))
            }
        }
    }

    func serverRefused(_ pane: PaneModel, _ words: String) {
        guard pane === self.pane else { return }
        startFailure = .refused(words)
    }

    // MARK: - The terminal

    func exited(_ pane: PaneModel, code: Int32) {
        guard pane === self.pane else { return }
        guard kind == .agent else {
            shellExited(pane)
            return
        }
        guard pane.command != nil, pane.exit == nil else { return }
        guard server != nil, let terminals = store?.services.serverTerminals else {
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

    /// Closes the tab once the shell of a server ended, as after `exit`.
    ///
    /// One that ended with its server keeps its last screen. A shell of this Mac asks for the close itself (``ScratchStore/paneRequestedClose(_:)``).
    private func shellExited(_ pane: PaneModel) {
        if pane.isInShell { store?.app?.scratchAgentRuns.agentLeftShell(of: pane) }
        guard server != nil, let terminals = store?.services.serverTerminals else { return }
        Task { [weak self] in
            guard await terminals.endedWithMachine(pane: pane.id) == nil else { return }
            // Re-check after await: the tab may have closed, or its shell started again, meanwhile.
            guard let self, pane === self.pane else { return }
            store?.close(self)
        }
    }

    private func noteExit(of pane: PaneModel, code: Int32) {
        // A session that ended with its server was attached and ran before, whatever its agent reported.
        let didNotStart = pane.isStarting && endedWithMachine == nil
        let runs = store?.app?.scratchAgentRuns
        runs?.endSubagentSessions(of: [pane])
        let before = pane.displayStatus
        // The host that started anew with its machine knows nothing of the agent.
        if let runs, endedWithMachine == nil { runs.agentExited(pane, code: code) } else { pane.noteExit(code: code) }
        if didNotStart { startFailure = .exited(code: code) }
        // An `/exit` after the start is the user's own doing: no notice and no dot.
        if didNotStart || code != 0 { runs?.scratchStatusChanged(of: pane, from: before) }
    }
}
