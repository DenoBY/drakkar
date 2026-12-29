import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension PaneModel {
    /// Forgets what the last process of the pane left behind, as a new one starts.
    func prepareForStart() {
        exit = nil
        launch.endedWithMachine = nil
        launch.failure = nil
        launch.unready = nil
        launch.caution = nil
        launch.restartsOnceEnded = false
        usage = nil
        isInShell = false
        processID = nil
    }
}

/// An agent's pane wherever it runs.
struct RunningAgent {
    let pane: PaneModel
    /// Its project and tab; `nil` for the agents of Scratch and of the Inbox, which have neither.
    let place: AppStore.AgentPlace?
}

/// How a resume waits for a process of its session that Drakkar closed to end.
struct StoppedAgentWait {
    /// How often the registry is read again.
    var interval = Duration.milliseconds(200)
    /// When to resume all the same; past the grace a closed terminal gives its program before SIGKILL.
    var limit = Duration.seconds(8)
}

/// What an agent's start takes from what owns its pane.
private struct AgentStartPlace {
    var place: AgentLaunchPlace
    /// What the pane's environment adds to the launcher's.
    var environment: [String: String] = [:]
}

extension AgentRuns {
    /// The agent `agentID`, in a project, in Scratch or in the Inbox.
    func runningAgent(_ agentID: String) -> RunningAgent? {
        if let place = delegate?.place(ofAgent: agentID) { return RunningAgent(pane: place.pane, place: place) }
        guard let pane = panesOutsideTabs.first(where: { $0.agentID == agentID }) else { return nil }
        return RunningAgent(pane: pane, place: nil)
    }

    /// The home folder of the machine the agent runs on; `nil` when not known.
    func home(of agent: RunningAgent) -> URL? {
        if let project = agent.place?.project { return project.machineHome }
        if let tab = scratch.tab(of: agent.pane) { return machines.home(of: tab.machine) }
        return inboxPanes.machineHome(of: agent.pane)
    }

    /// Starts the agent of `pane`: a new session when `start` is `nil`, a fork of a session that runs
    /// elsewhere.
    func launchAgent(in pane: PaneModel, start: AgentStart?) {
        let start = (start ?? .new()).givingID(pane.kind.newSessionID())
        // Its session is known before the await below, so a second resume of it started meanwhile sees this one.
        pane.begin(start)
        agentStarts(in: pane)
        Task { [weak self] in
            guard let self else { return }
            let start = await forkingRunningSession(start, of: pane)
            await startAgent(in: pane, start: start)
        }
    }

    /// `start`, or a fork of its session when that session already runs in another pane or another
    /// process of the agent: two processes resuming one session would both write its transcript.
    private func forkingRunningSession(_ start: AgentStart, of pane: PaneModel) async -> AgentStart {
        guard case .resume(let session) = start else { return start }
        let live = await liveOnceStoppedAgentsLeft(session)
        // Read the panes after the await: one may have started or exited meanwhile.
        let panes = appWindows.projects.flatMap(\.tabs).flatMap(\.orderedPanes) + panesOutsideTabs
        let inPane = panes.contains { other in
            other !== pane && other.kind.isAgent && other.sessionID == session && other.exit == nil
                && (other.command != nil || other.isStarting)
        }
        // The agent of a pane Drakkar just closed may still be on its way out.
        let elsewhere = live.contains { $0.sessionID == session && stoppedAgents[$0.pid] != session }
        guard inPane || elsewhere else { return start }
        let fork = AgentStart.fork(sessionID: session).givingID(pane.kind.newSessionID())
        // As for any fork: the new session has a transcript once the agent reports it. The pane leaves the old one at
        // once, so a resume of it started meanwhile does not fork too.
        pane.hasTranscript = false
        pane.sessionID = fork.runningSession
        if fork.runningSession == nil {
            pane.launch.awaitedSession = .goingOn(from: session)
        } else {
            // The agent starts on the new session, so no event tells of the change.
            followSession(of: pane, from: session)
        }
        return fork
    }

    /// The registry once the processes of `session` whose panes Drakkar closed are gone from it, or once
    /// ``stoppedAgentWait`` is over: one still on its way out would write the transcript beside the resumed one.
    private func liveOnceStoppedAgentsLeft(_ session: String) async -> [AgentPresence] {
        let deadline = ContinuousClock.now + stoppedAgentWait.limit
        while true {
            let live = await services.sessions.liveSessions()
            // A pid gone from the registry can come back as another process.
            let listed = Set(live.map(\.pid))
            stoppedAgents = stoppedAgents.filter { listed.contains($0.key) }
            let leaving = live.contains { $0.sessionID == session && stoppedAgents[$0.pid] == session }
            guard leaving, ContinuousClock.now < deadline,
                (try? await Task.sleep(for: stoppedAgentWait.interval)) != nil
            else { return live }
        }
    }

    /// Starts the pane's agent, or marks the pane when the agent's program cannot be found.
    func startAgent(in pane: PaneModel, start: AgentStart) async {
        if scratch.tab(of: pane) != nil {
            var secrets: [String: String] = [:]
            await startAgent(in: pane, start: start) {
                secrets = await self.connections.agentEnvironment(for: .scratch)
                return true
            } place: {
                guard self.scratch.tab(of: pane) != nil else { return nil }
                return AgentStartPlace(
                    place: AgentLaunchPlace(
                        directory: pane.directory,
                        profile: .clean(permissionMode: self.settings.scratch[permissionModeOf: pane.kind]),
                        asksTrust: true,
                        secrets: secrets,
                        model: pane.launch.model
                    )
                )
            }
            return
        }
        if inboxPanes.launchPlace(of: pane) != nil {
            await startAgent(in: pane, start: start) {
                true
            } place: {
                self.inboxPanes.launchPlace(of: pane).map { AgentStartPlace(place: $0) }
            }
            return
        }
        var flowFolders: [URL] = []
        var secrets: [String: String] = [:]
        await startAgent(in: pane, start: start) {
            guard let owner = self.delegate?.owner(of: pane)?.0 else { return false }
            let root = owner.project.root
            flowFolders = await self.flows.preparePluginFolders(forProject: root, of: pane.kind)
            // A workspace's agent is its project's: bindings name the project it belongs to.
            let project = (owner.owner ?? owner).project.root.path(percentEncoded: false)
            secrets = await self.connections.agentEnvironment(for: .project(project))
            return true
        } place: {
            guard let (project, tab) = self.delegate?.owner(of: pane) else { return nil }
            return AgentStartPlace(
                place: AgentLaunchPlace(
                    directory: pane.directory,
                    additionalDirectories: project.worktrees.additionalDirectories(of: tab),
                    flowFolders: flowFolders,
                    asksTrust: project.workspace(of: tab).record.createdBy == .user,
                    secrets: secrets,
                    model: pane.launch.model
                ),
                environment: project.worktrees.workspaceEnvironment(of: tab)
            )
        }
    }

    /// The process session of the terminal of this Mac's pane `agentID`, which a process asking for its secrets
    /// must run in; `nil` for a pane of no project on this Mac or without a running terminal.
    func shellPaneSession(ofPane agentID: String) -> Int32? {
        guard let place = delegate?.place(ofAgent: agentID), place.project.services.server == nil else { return nil }
        return paneTerminals?.processSession(ofPane: place.pane.id)
    }

    /// The plain secrets of the agent a shell's `claude` starts in the pane `agentID`, by variable: as for an agent
    /// pane of its project; none for a pane of no project on this Mac.
    func shellAgentEnvironment(ofPane agentID: String) async -> [String: String] {
        guard let place = delegate?.place(ofAgent: agentID), place.project.services.server == nil else { return [:] }
        // A workspace's agent is its project's: bindings name the project it belongs to.
        let project = (place.project.owner ?? place.project).project.root.path(percentEncoded: false)
        return await connections.agentEnvironment(for: .project(project))
    }

    /// Finds the agent's program and the launcher, and runs the start in the pane.
    ///
    /// - Parameters:
    ///   - pane: The pane.
    ///   - start: What it runs.
    ///   - prepare: Work the start waits for; false when the pane is gone.
    ///   - place: Where it runs, read after the waits; `nil` when the pane is gone by then.
    private func startAgent(
        in pane: PaneModel,
        start: AgentStart,
        prepare: () async -> Bool,
        place: () -> AgentStartPlace?
    ) async {
        hookListening.remindOfLostHookServer(agent: pane.kind)
        var source = hookListening.launcher
        guard let adapter = services.adapters[pane.kind], var launchers = await source?.value else {
            cannotLaunchAgent(in: pane, start: start)
            return
        }
        let check = await adapter.check(configuredPath: settings.agentPaths[pane.kind], depth: .start)
        guard await prepare() else { return }
        // Re-check after await: Restart listening may have replaced the launchers meanwhile, and the
        // ones taken above would start the agent with the old port.
        while let current = hookListening.launcher, current != source {
            source = current
            guard let fresh = await current.value else { break }
            launchers = fresh
        }
        // Re-check after await: the pane may have been closed meanwhile.
        guard let startPlace = place(), let agent = runningAgent(pane.agentID) else { return }
        switch check {
        case .unready(let unready):
            let before = pane.displayStatus
            pane.launch.unlaunched = start
            pane.launch.unready = unready
            tellTurn(.programMissing, of: pane)
            pane.command = nil
            statusChanged(of: agent, from: before)
        case .ready(let found):
            guard let launcher = launchers.byAgent[pane.kind],
                let launch = try? await launcher.launch(
                    start,
                    program: found.program,
                    agentID: pane.agentID,
                    in: startPlace.place
                )
            else {
                // Restart must not fail on a model the agent refuses.
                pane.launch.model = nil
                cannotLaunchAgent(in: pane, start: start)
                return
            }
            // Re-check after await: the pane may have been closed meanwhile, or the launchers replaced.
            guard runningAgent(pane.agentID) != nil else { return }
            if let current = hookListening.launcher, current != source {
                await startAgent(in: pane, start: start, prepare: prepare, place: place)
                return
            }
            pane.launch.unlaunched = nil
            pane.launch.unready = nil
            await openTerminal(of: launch, in: pane, start: start, at: startPlace)
        }
        scheduleSave()
    }

    /// Has the pane's host start the agent in a terminal, and gives the pane the command its surface runs.
    ///
    /// - Parameters:
    ///   - launch: The agent's program as its launcher made it.
    ///   - pane: The pane.
    ///   - start: What it runs, for a Restart when the host cannot start it.
    ///   - place: Where it runs, which adds to the launcher's variables.
    private func openTerminal(
        of launch: AgentLaunch,
        in pane: PaneModel,
        start: AgentStart,
        at place: AgentStartPlace
    ) async {
        // A start begun meanwhile, such as a Restart, takes the pane: this one's answer is dropped then.
        let attempt = UUID()
        pane.launch.attempt = attempt
        let placement = agentPlacement(of: pane)
        agentPlacements.started(placement)
        let opened: TerminalLaunch
        do {
            // In order with the facts told of the pane's last run, such as its exit.
            opened = try await agentPlacements.start(
                AgentStartParams(
                    agent: pane.kind,
                    sessionID: launch.sessionID,
                    cwd: launch.workingDirectory.path(percentEncoded: false),
                    command: [launch.executable.path(percentEncoded: false)] + launch.arguments,
                    commandLine: launch.commandLine,
                    environment: launch.environment.merging(place.environment) { _, own in own },
                    size: TerminalSize(grid: pane.terminalGrid),
                    placement: placement,
                    withPrompt: pane.startsWithPrompt,
                    liveSourceAddress: launch.liveSourceAddress,
                    endsWhenIdle: place.place.profile.endsWhenIdle
                )
            )
        } catch {
            Self.agentStartLog.error("The host did not start the agent", error: error)
            if runningAgent(pane.agentID) != nil, pane.launch.attempt == attempt {
                cannotLaunchAgent(in: pane, start: start)
            }
            return
        }
        // Re-check after await: the pane may have been closed, or its agent started again, meanwhile.
        guard runningAgent(pane.agentID) != nil else {
            agentPlacements.forgetAgain(pane.agentID)
            closeDiscarded(opened)
            return
        }
        guard pane.launch.attempt == attempt else {
            closeDiscarded(opened)
            return
        }
        // A server's session needs an attaching surface, which a pane of this Mac does not make yet.
        guard case .direct(let direct) = opened, let commandLine = direct.commandLine else {
            closeDiscarded(opened)
            cannotLaunchAgent(in: pane, start: start)
            return
        }
        pane.command = PaneCommand(
            command: commandLine,
            directory: direct.cwd.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? launch.workingDirectory,
            environment: direct.environment
        )
        pane.launch.model = nil
        pane.generation += 1
    }

    private static let agentStartLog = DrakkarLog(.agents)

    /// Ends the session a start no pane takes made: nothing would ever attach to it, and its agent would run on.
    private func closeDiscarded(_ opened: TerminalLaunch) {
        guard case .session(let session) = opened else { return }
        let client = machines.thisMac.client
        Task {
            do {
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: session))
            } catch {
                Self.agentStartLog.error("The host did not end a session no pane took", error: error)
            }
        }
    }

    /// Marks the pane whose agent has no way to start: Restart runs `start` once there is one.
    func cannotLaunchAgent(in pane: PaneModel, start: AgentStart) {
        pane.launch.unlaunched = start
        pane.launch.unready = nil
        pane.isStarting = false
        pane.status = .error
        tellTurn(.launchFailed, of: pane)
        inbox.noteAgentStatusChanged()
    }

    /// Notifies a status that needs it, wherever the agent runs.
    func statusChanged(of agent: RunningAgent, from before: AgentStatus) {
        if let place = agent.place {
            statusChanged(of: place.pane, in: place.tab, of: place.project, from: before)
        } else if inboxPanes.item(of: agent.pane) != nil {
            inboxSessionStatusChanged(of: agent.pane, from: before)
        } else {
            scratchStatusChanged(of: agent.pane, from: before)
        }
    }
}

extension TerminalSize {
    /// The size of a pane's surface, 80×24 before it has one.
    init(grid: TerminalGrid?) {
        let clamp = { (cells: Int) in UInt16(clamping: max(cells, 1)) }
        self.init(cols: grid.map { clamp($0.columns) } ?? 80, rows: grid.map { clamp($0.rows) } ?? 24)
    }
}
