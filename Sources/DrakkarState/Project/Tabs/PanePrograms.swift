import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the programs of a project's panes take from the app: its shell and flows, the launchers of its agents and what
/// follows them.
@MainActor
protocol PaneProgramsApp: AnyObject {
    var settings: Settings { get }
    var inbox: InboxStore { get }
    func scheduleSave()
    /// The plugin folder of the flows the agents of the project at `root` start with.
    func flowPluginFolders(forProject root: URL) -> [AgentKind: URL]
    /// The agents of this Mac's panes.
    var agentRunsApp: any ProjectAgentRunsApp { get }
    /// Ends the sessions of panes on servers.
    var serverAgentsApp: any ProjectServerAgentsApp { get }
    func retryUnready(_ kind: AgentKind) async
}

extension AppStore: PaneProgramsApp {
    func flowPluginFolders(forProject root: URL) -> [AgentKind: URL] {
        flows.pluginFolders(forProject: root)
    }
}

/// What the programs of a project's panes need from the project: what a pane's copy adds to its start, the sessions
/// its conversations run, and the app's calls that name the project.
@MainActor
protocol PaneProgramsDelegate: AnyObject {
    /// The sessions the conversations about the place's code run, which no tab resumes.
    var askedSessionIDs: Set<String> { get }
    func workspaceEnvironment(of tab: TabModel) -> [String: String]
    func additionalDirectories(of tab: TabModel) -> [URL]
    /// Has the server's host launch the agent of `pane` with its own program and files.
    func launchServerAgent(in pane: PaneModel, start: AgentStart?)
    /// Attaches `pane` again to its agent's session on the server, or starts it on `start` when that session is gone.
    func reattachServerAgent(in pane: PaneModel, to session: TerminalSessionID, or start: AgentStart?)
    func tellStatusChanged(of pane: PaneModel, in tab: TabModel, from before: AgentStatus)
    func tellCommandFinished(in pane: PaneModel, exitCode: Int?, duration: Duration)
    func tellSessionEndedWithMachine(_ pane: PaneModel, at date: Date)
}

extension ProjectStore: PaneProgramsDelegate {
    func workspaceEnvironment(of tab: TabModel) -> [String: String] {
        worktrees.workspaceEnvironment(of: tab)
    }

    func additionalDirectories(of tab: TabModel) -> [URL] {
        worktrees.additionalDirectories(of: tab)
    }

    var askedSessionIDs: Set<String> {
        askStore?.sessionIDs ?? []
    }

    func launchServerAgent(in pane: PaneModel, start: AgentStart?) {
        app?.serverAgentsApp.launchServerAgent(in: pane, start: start, of: self)
    }

    func reattachServerAgent(in pane: PaneModel, to session: TerminalSessionID, or start: AgentStart?) {
        app?.serverAgentsApp.reattachServerAgent(in: pane, to: session, or: start, of: self)
    }

    func tellStatusChanged(of pane: PaneModel, in tab: TabModel, from before: AgentStatus) {
        app?.agentRunsApp.statusChanged(of: pane, in: tab, of: self, from: before)
    }

    func tellCommandFinished(in pane: PaneModel, exitCode: Int?, duration: Duration) {
        app?.noticesApp.commandFinished(in: pane, of: self, exitCode: exitCode, duration: duration)
    }

    func tellSessionEndedWithMachine(_ pane: PaneModel, at date: Date) {
        app?.noticesApp.sessionEndedWithMachine(pane, of: self, at: date)
    }
}

extension PaneModel {
    /// Forgets the last process of the pane as a shell starts in it, which has no status of its own.
    func prepareForShell() {
        prepareForStart()
        isStarting = false
        status = .idle
        launch.model = nil
    }

    func runShell(_ shell: String?, environment: [String: String]) {
        command = PaneCommand(command: shell, directory: directory, environment: environment)
        generation += 1
    }
}

extension StoreServices {
    /// What the shell of `pane` gets so an agent typed in it reports to the pane; nothing without the integration.
    func shellEnvironment(
        of pane: PaneModel,
        shell: String?,
        additionalDirectories: [URL] = [],
        flowPlugins: [AgentKind: URL] = [:]
    ) -> [String: String] {
        shellIntegration?.environment(
            paneID: pane.agentID,
            shell: shell,
            inherited: environment,
            additionalDirectories: additionalDirectories,
            flowPlugins: flowPlugins
        ) ?? [:]
    }
}

/// The programs of a project's panes: a shell starts at once, an agent through the app's launchers, on this Mac or on
/// the place's server; what they tell when they end, and their starts again.
@MainActor
@Observable
package final class PanePrograms {
    /// The project whose panes these are.
    @ObservationIgnored weak var delegate: (any PaneProgramsDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    @ObservationIgnored weak let app: (any PaneProgramsApp)?

    init(model: ProjectModel, app: (any PaneProgramsApp)?) {
        self.model = model
        self.app = app
    }

    /// The services the panes start through, over the client the project's machine is reached through now.
    var services: StoreServices { model.services }

    // MARK: - Starting

    /// Starts the program of a pane: a shell at once, an agent through the app's launchers.
    func launch(_ pane: PaneModel, start: AgentStart?) {
        if !pane.kind.isAgent {
            pane.prepareForShell()
            let shell = app?.settings.shell
            let tab = model.tab(of: pane)
            let integration = services.shellEnvironment(
                of: pane,
                shell: shell,
                additionalDirectories: tab.flatMap { delegate?.additionalDirectories(of: $0) } ?? [],
                flowPlugins: app?.flowPluginFolders(forProject: model.project.root) ?? [:]
            )
            let workspace = tab.flatMap { delegate?.workspaceEnvironment(of: $0) } ?? [:]
            let environment = integration.merging(workspace) { _, own in own }
            if model.isServerPlace {
                openServerShell(in: pane, environment: environment)
            } else {
                pane.runShell(shell, environment: environment)
            }
        } else if model.isServerPlace {
            pane.prepareForStart()
            // The server's host launches it with its own program and files.
            delegate?.launchServerAgent(in: pane, start: start)
        } else {
            pane.prepareForStart()
            app?.agentRunsApp.launchAgent(in: pane, start: start)
        }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    /// The newest session in `directory` that runs nowhere, to continue it.
    func latestSession(in directory: URL, of agent: AgentKind? = nil) async -> AgentSession? {
        let sessions = await services.sessions.sessions(in: [directory])
        let live = await services.sessions.liveSessions()
        let open = Set(model.tabs.flatMap(\.orderedPanes).compactMap(\.sessionID))
        return AgentSession.latestResumable(
            in: directory,
            sessions: sessions,
            live: live,
            open: open,
            asked: delegate?.askedSessionIDs ?? [],
            of: agent
        )
    }

    /// Starts `pane` as it was saved: an agent of a server's session attaches to it again, any other resumes its
    /// session or starts anew.
    func startRestored(_ pane: PaneModel, as state: PaneState) {
        let resume = pane.kind.isAgent ? state.sessionID.map { AgentStart.resume(sessionID: $0) } : nil
        if model.isServerPlace, pane.kind.isAgent, let session = state.serverSession, app != nil, let delegate {
            delegate.reattachServerAgent(in: pane, to: TerminalSessionID(rawValue: session), or: resume)
        } else {
            launch(pane, start: resume)
        }
    }

    // MARK: - Agents in panes

    /// The agent ended; its last screen stays with Restart and Open shell here under it.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        if pane.isInShell {
            commandFinished(in: pane)
            return
        }
        // The meter of an agent that is gone would only mislead.
        pane.usage = nil
        guard pane.kind.isAgent, pane.command != nil, pane.exit == nil else { return }
        if pane.launch.restartsOnceEnded {
            app?.agentRunsApp.endSubagentSessions(of: [pane])
            restart(pane)
            return
        }
        guard model.isServerPlace, let terminals = services.serverTerminals else {
            noteExit(of: pane, code: code)
            return
        }
        // A server's session may have ended with its machine: the pane tells Lost rather than an exit, and one
        // notice tells the restart for all its panes.
        let (generation, id) = (pane.generation, pane.id)
        Task { [weak self, weak pane] in
            let ended = await terminals.endedWithMachine(pane: id)
            // Re-check after await: the pane may have closed or started again meanwhile.
            guard let self, let pane, pane.generation == generation, pane.exit == nil else { return }
            pane.launch.endedWithMachine = ended
            if let ended { self.delegate?.tellSessionEndedWithMachine(pane, at: ended) }
            self.noteExit(of: pane, code: code)
        }
    }

    private func noteExit(of pane: PaneModel, code: Int32) {
        app?.agentRunsApp.endSubagentSessions(of: [pane])
        let before = pane.displayStatus
        // A session that ended with its machine is no exit of its agent: the host that started anew knows nothing of
        // it, and the restart's one notice tells it, not a notice of each agent.
        if let app, pane.launch.endedWithMachine == nil {
            app.agentRunsApp.agentExited(pane, code: code)
        } else {
            pane.noteExit(code: code)
        }
        if let tab = model.tab(of: pane) { delegate?.tellStatusChanged(of: pane, in: tab, from: before) }
        app?.scheduleSave()
    }

    /// The pane's terminal could not be created: the strip under it offers Retry, with the time of
    /// this attempt.
    package func paneDidNotStart(_ pane: PaneModel, at date: Date = Date(), onServer failure: ServerStartFailure? = nil)
    {
        pane.launch.failure = date
        pane.launch.serverFailure = failure
        app?.inbox.noteAgentStatusChanged()
    }

    /// The pane's terminal is up, at once or after Retry.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the pane's view for nothing.
        if pane.launch.failure != nil { pane.launch.failure = nil }
    }

    /// A command in the pane's shell finished: an agent typed there is gone even if it never said
    /// goodbye (killed, crashed), so the pane is a shell again; any other command that ran long is told
    /// (``AppNotices/commandFinished(in:of:exitCode:duration:)``).
    ///
    /// - Parameters:
    ///   - pane: The pane whose shell told the end.
    ///   - exitCode: The command's exit status; `nil` when the shell did not tell it.
    ///   - duration: How long the command ran; `nil` when it is not known, as for an agent that exited.
    package func commandFinished(in pane: PaneModel, exitCode: Int? = nil, duration: Duration? = nil) {
        pane.shell.commandEnded()
        if let agent = pane.shell.remediedAgent { Task { await app?.retryUnready(agent) } }
        guard pane.isInShell else {
            if let duration { delegate?.tellCommandFinished(in: pane, exitCode: exitCode, duration: duration) }
            return
        }
        app?.agentRunsApp.agentLeftShell(of: pane)
    }

    /// Starts the agent again in the pane, the main one in a shell: the start that could not run, the same session when it has
    /// one, a new one otherwise.
    package func restart(_ pane: PaneModel) {
        if !pane.kind.isAgent { pane.kind = (app?.settings ?? Settings()).mainAgent }
        let start: AgentStart =
            if let unlaunched = pane.launch.unlaunched {
                unlaunched
            } else if pane.hasTranscript, let session = pane.sessionID {
                .resume(sessionID: session)
            } else {
                .new()
            }
        launch(pane, start: start)
    }

    /// Restarts the agent that still runs in the pane: `end` ends it first, as two of one pane would share its session
    /// and its server's socket.
    package func restartRunning(_ pane: PaneModel, end: () -> Void) {
        pane.launch.restartsOnceEnded = true
        end()
    }

    /// Starts `agent` in a pane whose own agent can't start; a task that one was to do goes with it.
    package func open(_ agent: AgentKind, inPlaceOfUnready pane: PaneModel) {
        let prompt = pane.launch.unlaunched?.prompt
        pane.launch.unlaunched = nil
        pane.launch.model = nil
        pane.kind = agent
        launch(pane, start: prompt.map { .request(prompt: $0) } ?? .new())
    }

    /// Replaces the exited agent with a shell in the same folder.
    package func openShell(in pane: PaneModel) {
        pane.kind = .shell
        launch(pane, start: nil)
    }
}
