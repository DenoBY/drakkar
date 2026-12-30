import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What happened to a workspace's setup, for the strip under its tab.
package enum WorkspaceSetupStatus: Sendable, Hashable {
    /// "Run this setup?" was answered with Skip: the agent runs, the commands did not.
    case skipped(SkippedSetup)
    /// The setup failed; the agent waits unless it already ran.
    case failed(SetupFailure)
    /// The user stopped the setup; the agent waits unless it already ran.
    case stopped(SetupFailure)
    /// No setup yet and `.env` is copied as is: the workspace uses main's database.
    case sharedDatabase
    /// A setup appeared in the repository after the workspace was made without one.
    case setupReady(SkippedSetup)
    /// The full setup failed or did not start; the agent runs on, the workspace stays light.
    case fullSetupFailed(SetupFailure)
    /// The user stopped the full setup; the agent runs on.
    case fullSetupStopped(SetupFailure)

    package var rowNote: String? {
        switch self {
        case .failed(let failure) where !failure.isRunning:
            Self.failedNote(projects: failure.projects)
        case .stopped(let stop) where !stop.isRunning: Self.stoppedNote
        default: nil
        }
    }

    static let stoppedNote = "setup stopped"

    static func failedNote(projects: [String]) -> String {
        (["setup failed"] + (projects.isEmpty ? [] : [projects.joined(separator: ", ")])).joined(separator: " · ")
    }
}

/// A repository setup the user skipped.
package struct SkippedSetup: Sendable, Hashable {
    /// The setup command as the file has it.
    package var command: String
    /// True while Run setup now runs it.
    package var isRunning = false

    /// The commands on one line, as the strip lists them: `uv sync, cp .env.example .env`.
    package var summary: String { WorkspaceSettingsWords.summary(of: command) }
}

/// A setup or full setup that exited with an error, did not start or was stopped.
package struct SetupFailure: Sendable, Hashable {
    /// The exit status; `nil` when the shell did not start or the setup was stopped.
    package var code: Int32?
    package var date: Date
    /// The end of what the setup printed, stdout then stderr, or why it did not start.
    package var output: String
    /// The agent the workspace was made for.
    package var agent: AgentKind
    /// True when the agent was already running, as after Run setup now.
    package var agentRuns: Bool
    /// The shell pane that stands in for the agent until the setup passes or the user starts it anyway.
    package var shellPaneID: UUID?
    /// True while Run again runs the setup, or the full setup.
    package var isRunning = false
    var startsInFront = true
    /// The projects of a workspace of several repositories whose setup failed or was stopped, in the folder's
    /// order; empty in a workspace of one.
    package var projects: [String] = []
}

extension WorkspaceSetups {
    /// The pane of `tab` that carries the setup strip, with the status it shows.
    ///
    /// Only the workspace's first tab has the strip: under the agent after a skip or a full setup,
    /// under the shell that waits in its place after a failed setup.
    package func setupStrip(in tab: TabModel) -> (pane: PaneModel, status: WorkspaceSetupStatus)? {
        guard let status = status(at: tab.workspacePath),
            let workspace = delegate?.workspace(at: tab.workspacePath), model.tabs(for: workspace).first === tab
        else { return nil }
        let panes = tab.orderedPanes
        let pane: PaneModel? =
            switch status {
            case .skipped, .sharedDatabase, .setupReady, .fullSetupFailed, .fullSetupStopped:
                tab.agentPane ?? panes.first
            case .failed(let failure), .stopped(let failure):
                panes.first { $0.id == failure.shellPaneID } ?? panes.first
            }
        return pane.map { ($0, status) }
    }

    /// Starts the agent of a workspace whose setup ended, or keeps it waiting.
    ///
    /// A failed setup opens a shell tab in place of the agent with the Setup failed strip, a stopped one
    /// with the Setup stopped strip; a setup the user did not type that needs approval waits in
    /// ``approvals``, unless the user skipped exactly these commands before: then the agent starts
    /// with the Setup skipped strip. One the user approved while it was prepared runs now, as on Run.
    ///
    /// The run is kept as the workspace's last setup run, for `workspace_settings`.
    ///
    /// - Parameters:
    ///   - outcome: How the setup ended; `nil` when the project has none.
    ///   - run: The setup's run as the workspace run log keeps it; `nil` when the project has none.
    ///   - path: The workspace.
    ///   - agent: The agent the workspace was made for.
    ///   - agentRuns: True when the agent already runs, as after Run setup now.
    ///   - asksApproval: False for a project of a workspace of several repositories: a setup that needs
    ///     approval only keeps its run, and the folder's store asks (``runGroupSetup(at:projects:waiter:)``).
    func finishSetup(
        _ outcome: SetupOutcome?,
        run: WorkspaceCommandRun?,
        in path: URL,
        agent: AgentKind,
        agentRuns: Bool,
        asksApproval: Bool = true
    ) {
        if let run { model.services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(path)) }
        if !asksApproval, case .needsApproval = outcome { return }
        if let failure = Self.failure(of: outcome) {
            let stopped = if case .cancelled = outcome { true } else { false }
            failSetup(
                code: failure.code,
                output: failure.output,
                in: path,
                agent: agent,
                agentRuns: agentRuns,
                stopped: stopped
            )
            return
        }
        let held = currentFailure(at: path)
        switch outcome {
        case .needsApproval(let command, let commands, let origin):
            let waiter = SetupWaiter(workspace: path, agent: agent, startsAgent: !agentRuns)
            settleApproval(command, commands: commands, origin: origin, for: waiter, held: held)
        // A setup has no time limit, so it never times out.
        case .finished, .cancelled, .couldNotStart, .keptChanges, .timedOut, nil:
            setStatus(nil, at: path)
            guard !agentRuns else { return }
            startAgent(agent, at: path, held: held)
        }
    }

    /// Runs, skips or asks about a setup that came back asking approval of `commands`, as the user's answers are now.
    private func settleApproval(
        _ command: String,
        commands: WorkspaceCommands,
        origin: SetupOrigin,
        for waiter: SetupWaiter,
        held: SetupFailure?
    ) {
        let path = waiter.workspace
        let agentRuns = !waiter.startsAgent
        let setup = settings.snapshot().start(.setup)
        // A set approved before is still not allowed while the agent's request that brings it back waits.
        let request = setup?.approvable == commands ? setup?.request : nil
        let start = WorkspaceCommandStart(text: command, approvable: commands, origin: origin, request: request)
        switch setupGate(for: start) {
        // The setup began with the preferences of its start: the user approved these commands since.
        case .runs:
            guard markRunning(at: path) else { return }
            Task { await runSetup(in: path, agent: waiter.agent, agentRuns: agentRuns) }
        case .skips:
            setStatus(.skipped(SkippedSetup(command: command)), at: path)
            guard !agentRuns else { return }
            startAgent(waiter.agent, at: path, held: held)
        case .waits:
            askApproval(command, commands: commands, origin: origin, for: waiter)
            if agentRuns { setStatus(.skipped(SkippedSetup(command: command)), at: path) }
        }
    }

    /// Starts the agent, or keeps it waiting with its task when a device since removed set it going.
    func startAgent(_ agent: AgentKind, at path: URL, held: SetupFailure?) {
        if app?.devices.isRemoved(agentTabs?.device(behindAgentAt: path)) == true {
            // The shell that waits in the agent's place goes on waiting.
            if let held { setStatus(.stopped(held), at: path) }
            failSetup(
                code: nil,
                output: WorkspaceCommandRun.deviceRemoved,
                in: path,
                agent: agent,
                agentRuns: false,
                stopped: true
            )
            return
        }
        agentTabs?.startAgent(
            at: path,
            agent: agent,
            replacing: held?.shellPaneID,
            inFront: held?.startsInFront ?? true
        )
    }

    /// What a new workspace's setup does under the user's answers, with the questions open here.
    func setupGate(for setup: WorkspaceCommandStart) -> SetupGate {
        preferences.setupGate(for: setup, asked: approvals.map(\.commands))
    }

    /// True when a new workspace's setup is one the user did not type and neither approved as it is now
    /// nor skipped without a question about it open, so it waits for "Run this setup?".
    func setupNeedsApproval() -> Bool {
        settings.snapshot().start(.setup).map { setupGate(for: $0) == .waits } ?? false
    }

    /// Shows the Setup failed strip, or Setup stopped with `stopped`, at `path`: under the running agent with
    /// `agentRuns`, else under a shell that waits in the agent's place.
    func failSetup(
        code: Int32?,
        output: String,
        in path: URL,
        agent: AgentKind,
        agentRuns: Bool,
        stopped: Bool = false,
        projects: [String] = []
    ) {
        var shellPaneID = currentFailure(at: path)?.shellPaneID
        if !agentRuns, shellPane(shellPaneID) == nil {
            let key = PathKey.normalized(path)
            guard let workspace = model.workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
            shellPaneID = agentTabs?.openShell(inPlaceOfAgentIn: workspace.path)
        }
        let failure = SetupFailure(
            code: code,
            date: Date(),
            output: output,
            agent: agent,
            agentRuns: agentRuns,
            shellPaneID: shellPaneID,
            projects: projects
        )
        setStatus(stopped ? .stopped(failure) : .failed(failure), at: path)
        if !stopped { delegate?.tellSetupFailed(failure, at: path) }
    }

    /// The shell pane a failed setup opened, while it is still a shell.
    func shellPane(_ id: UUID?) -> PaneModel? {
        guard let id else { return nil }
        return model.tabs.lazy.compactMap { $0.panes[id] }.first { $0.kind == .shell }
    }

    /// Runs the project's setup in a workspace and finishes as a new workspace would.
    ///
    /// The run is kept in ``tasks`` until it ends, for ``stopSetup(at:)``; cancelling the caller
    /// stops it too. `asksApproval` is false for a project of a workspace of several repositories, whose
    /// folder asks "Run this setup?" (``finishSetup(_:run:in:agent:agentRuns:asksApproval:)``).
    ///
    /// - Returns: The run, `nil` when the project has no setup or the workspace went meanwhile.
    @discardableResult
    func runSetup(in path: URL, agent: AgentKind, agentRuns: Bool, asksApproval: Bool = true) async
        -> WorkspaceCommandRun?
    {
        await stoppable(at: path) { [self] in
            await performSetup(in: path, agent: agent, agentRuns: agentRuns, asksApproval: asksApproval)
        }
    }

    private func performSetup(in path: URL, agent: AgentKind, agentRuns: Bool, asksApproval: Bool) async
        -> WorkspaceCommandRun?
    {
        let key = PathKey.normalized(path)
        guard let workspace = model.workspaces.first(where: { PathKey.normalized($0.path) == key }) else {
            // Not a listed workspace: nothing runs, so nothing may show as running there.
            running[key] = nil
            return nil
        }
        let setup = settings.snapshot().setup
        if !agentRuns, agent.isAgent { agentsToStart.insert(key) }
        defer { agentsToStart.remove(key) }
        running[key] = Self.firstCommand(of: setup)
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = await model.services.worktrees.setup(
            path,
            in: model.project.root,
            preferences: preferences,
            projects: multiRepo.groupProjectNames(at: path)
        )
        let duration = clock.now - start
        // Re-check after await: the workspace may have been deleted meanwhile, its state with it
        // (``ProjectWorktrees/forgetWorkspaceState(at:stoppingServers:)``), and another made at its path.
        guard model.workspaces.contains(where: { $0 === workspace }) else { return nil }
        running[key] = nil
        let run = outcome.map { WorkspaceCommandRun($0, command: setup ?? "", started: started, duration: duration) }
        finishSetup(outcome, run: run, in: path, agent: agent, agentRuns: agentRuns, asksApproval: asksApproval)
        return run
    }

    /// The first line of the setup running in the workspace at `path`, empty for a setup without one;
    /// `nil` when none runs.
    ///
    /// In a workspace of several repositories, the first line of its project's setup that runs or comes next.
    package func runningSetup(at path: URL) -> String? {
        let key = PathKey.normalized(path)
        if let command = running[key] { return command }
        if let server = serverSetup(at: path), !server.isFull { return server.command }
        guard groups[key]?.phase == .running else { return nil }
        return runningGroupProject(at: path)?.command ?? ""
    }

    // MARK: - Strip actions

    /// Run setup now on the Setup skipped and Setup ready strips: runs the setup in the background under the running
    /// agent, asking "Run this setup?" again first.
    package func runSkippedSetup(in path: URL) async {
        // Whether the commands may run is told by the files as they are now.
        await settings.reload()
        var skipped: SkippedSetup
        let isReady: Bool
        switch status(at: path) {
        case .skipped(let current): (skipped, isReady) = (current, false)
        case .setupReady(let current): (skipped, isReady) = (current, true)
        default: return
        }
        guard !runsCommand(at: path) else { return }
        let agent = delegate?.workspace(at: path)?.ownAgent ?? mainAgent
        let settings = settings.snapshot()
        let setup = settings.start(.setup)
        // Run setup now is not "Run this setup?": commands the user did not type are asked about again.
        if let setup, let commands = setup.approvable, setup.request != nil || !settings.isApproved {
            askApproval(
                setup.text,
                commands: commands,
                origin: setup.origin,
                for: SetupWaiter(workspace: path, agent: agent, startsAgent: false)
            )
            return
        }
        guard markRunning(at: path) else { return }
        skipped.isRunning = true
        setStatus(isReady ? .setupReady(skipped) : .skipped(skipped), at: path)
        await runSetup(in: path, agent: agent, agentRuns: true)
    }

    /// Run again on the Setup failed and Setup stopped strips.
    ///
    /// The same commands, then the agent when they pass; on the Full setup failed and Full setup stopped strips, the
    /// full setup (``runFullSetup(in:)``). In a workspace of several repositories, the setups of the projects the strip
    /// names, through ``runGroupSetup(at:projects:waiter:)``; when the commands of one of them wait for the user's
    /// approval, the folder's "Run this setup?" asks first and its answer runs them.
    package func runFailedSetupAgain(in path: URL, by device: String? = nil, inFront: Bool = true) async {
        await settings.reload()
        noteStart(by: device, inFront: inFront, at: path)
        switch status(at: path) {
        case .fullSetupFailed, .fullSetupStopped:
            await runFullSetup(in: path)
            return
        default:
            break
        }
        if let model = delegate?.workspace(at: path), let group = multiRepo.workspaceGroup(of: model) {
            await runFailedGroupSetupAgain(in: model, group: group)
            return
        }
        guard let failure = currentFailure(at: path), !runsCommand(at: path),
            markRunning(at: path)
        else { return }
        markRunningAgain(failure, at: path)
        await runSetup(in: path, agent: failure.agent, agentRuns: failure.agentRuns)
    }

    /// Run again on the Setup failed and Setup stopped strips of the workspace of several repositories `model`.
    private func runFailedGroupSetupAgain(in model: WorkspaceModel, group: WorkspaceGroup) async {
        let path = model.path
        guard let failure = currentFailure(at: path), !failure.isRunning, !waitsForApproval(path) else {
            return
        }
        let waiter = GroupSetupWaiter.agent(failure.agent, runs: failure.agentRuns)
        // As Run again asks in a workspace of one, before anything runs.
        if askGroupSetup(
            at: path,
            about: failure.projects,
            runs: failure.projects,
            agent: failure.agent,
            agentRuns: failure.agentRuns
        ) {
            markRunningAgain(failure, at: path)
            groups[PathKey.normalized(path)] = GroupSetupState(
                phase: .waitingForApproval,
                projects: failure.projects,
                failures: []
            )
            return
        }
        // Drakkar was closed before the projects' setups began.
        guard !failure.projects.isEmpty else {
            markRunningAgain(failure, at: path)
            await runNewGroupSetup(at: path, waiter: waiter)
            return
        }
        let targets = await groupSetupTargets(of: group, only: Set(failure.projects))
        // Re-check after await: a second press, or the agent, may have started them meanwhile.
        guard currentFailure(at: path)?.isRunning == false, !targets.isEmpty, delegate?.workspace(at: path) === model
        else {
            return
        }
        guard let started = runGroupSetup(at: path, projects: targets, waiter: waiter) else {
            if self.group(at: path)?.phase != .running { failGroupSetupStart(of: targets, at: path, waiter: waiter) }
            return
        }
        _ = await started.value
    }

    /// Starts the setup again for `run_workspace_setup`, as the strip's Run again or Run setup now would;
    /// the caller checked that the user allowed it.
    ///
    /// The workspace counts as running its setup (``runsCommand(at:)``) as soon as this returns, so a
    /// second call or a strip's button checked after it refuses. The strip shown, if any, shows it
    /// running; a workspace whose agent waits for a failed setup starts its agent once the setup passes.
    /// Only if the scripts of `.drakkar/workspace/` change between the check and the run does "Run this setup?"
    /// ask the user, as on any run.
    ///
    /// - Returns: The setup's task, whose value is the run, `nil` when the project has no setup, the
    ///   workspace went meanwhile or it may not start there now (``markRunning(at:)``).
    func startSetupAgain(in path: URL) -> Task<WorkspaceCommandRun?, Never> {
        guard markRunning(at: path) else { return Task { nil } }
        return setupAgain(in: path)
    }

    /// The agent a setup of `workspace` waits for: its last one.
    func nextAgent(of workspace: WorkspaceModel?) -> AgentKind {
        workspace?.ownProgram ?? mainAgent
    }

    var mainAgent: AgentKind { (app?.settings ?? Settings()).mainAgent(among: app?.agents(onServerOf: model)) }

    /// Runs the setup again in a workspace already marked as running it (``markRunning(at:)``), as
    /// ``startSetupAgain(in:)`` does once it marked it; with `asksApproval` false, as a project of a workspace
    /// of several repositories, a setup that needs approval is not asked about here: the folder asks.
    func setupAgain(in path: URL, asksApproval: Bool = true) -> Task<WorkspaceCommandRun?, Never> {
        var agent = nextAgent(of: delegate?.workspace(at: path))
        var agentRuns = true
        switch status(at: path) {
        case .failed(let failure), .stopped(let failure):
            (agent, agentRuns) = (failure.agent, failure.agentRuns)
            markRunningAgain(failure, at: path)
        case .skipped(var skipped):
            skipped.isRunning = true
            setStatus(.skipped(skipped), at: path)
        case .setupReady(var skipped):
            skipped.isRunning = true
            setStatus(.setupReady(skipped), at: path)
        // A full setup's strip stays until the setup's outcome replaces it.
        case .fullSetupFailed, .fullSetupStopped, .sharedDatabase, nil:
            break
        }
        // Unstructured: the setup must outlive the MCP request when it takes longer than the answer may wait.
        return Task { await runSetup(in: path, agent: agent, agentRuns: agentRuns, asksApproval: asksApproval) }
    }

    /// Start … anyway on the Setup failed and Setup stopped strips: the agent starts in the folder
    /// as it is.
    ///
    /// In a workspace of several repositories its failed projects are dropped too; the agent's instructions
    /// name them from the run log.
    package func startAgentDespiteSetup(in path: URL, by device: String? = nil, inFront: Bool = true) {
        noteStart(by: device, inFront: inFront, at: path)
        guard let failure = currentFailure(at: path), !failure.isRunning else { return }
        setStatus(nil, at: path)
        let key = PathKey.normalized(path)
        if groups[key]?.phase == .failed { groups[key] = nil }
        guard !failure.agentRuns else { return }
        startAgent(failure.agent, at: path, held: failure)
    }

    private func noteStart(by device: String?, inFront: Bool, at path: URL) {
        guard var failure = currentFailure(at: path), !failure.isRunning else { return }
        agentTabs?.setDevice(device, behindAgentAt: path)
        guard failure.startsInFront != inFront else { return }
        failure.startsInFront = inFront
        if case .stopped = status(at: path) {
            setStatus(.stopped(failure), at: path)
        } else {
            setStatus(.failed(failure), at: path)
        }
    }

    /// Stop setup in a workspace row's menu: stops the running setup with its process group and returns
    /// once its run ended; the processes got SIGTERM by then and may take a moment to exit.
    ///
    /// The workspace keeps what the setup did so far and shows the Setup stopped strip; an agent that
    /// waited for the setup does not start. In a workspace of several repositories it stops the setups of
    /// its projects, the running one and those still to run (``runGroupSetup(at:projects:waiter:)``).
    package func stopSetup(at path: URL) async {
        guard await !stop(at: path) else { return }
        // A setup its server runs itself: the server stops it.
        if serverSetup(at: path) != nil, let host = model.services.server?.id {
            await app?.serverAgentsApp.stopServerSetup(at: path, on: host)
        }
    }

    /// The setup the server of this place runs itself in the workspace at `path`, for its agent; `nil` for none, and
    /// for this Mac's places.
    func serverSetup(at path: URL) -> HostRunningSetup? {
        guard let host = model.services.server?.id else { return nil }
        return app?.serverAgentsApp.serverSetup(at: path, on: host)
    }

    /// Closes the setup strip of a workspace.
    package func dismissSetupStatus(at path: URL) {
        setStatus(nil, at: path)
    }
}
