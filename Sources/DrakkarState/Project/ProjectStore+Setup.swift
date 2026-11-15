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
    /// The projects of a workspace of several repositories whose setup failed or was stopped, in the folder's
    /// order; empty in a workspace of one.
    package var projects: [String] = []
}

extension ProjectStore {
    /// Lines of setup output kept for Show output.
    static let setupOutputLines = 200

    /// The setup status of the workspace at `path`, `nil` when its strip is not shown.
    package func setupStatus(at path: URL) -> WorkspaceSetupStatus? {
        guard !setupStatuses.isEmpty else { return nil }
        return setupStatuses[PathKey.normalized(path)]
    }

    /// The pane of `tab` that carries the setup strip, with the status it shows.
    ///
    /// Only the workspace's first tab has the strip: under the agent after a skip or a full setup,
    /// under the shell that waits in its place after a failed setup.
    package func setupStrip(in tab: TabModel) -> (pane: PaneModel, status: WorkspaceSetupStatus)? {
        guard let status = setupStatus(at: tab.workspacePath),
            let workspace = workspace(at: tab.workspacePath), tabs(for: workspace).first === tab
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

    func setSetupStatus(_ status: WorkspaceSetupStatus?, at path: URL) {
        setupStatuses[PathKey.normalized(path)] = status
    }

    /// Drops what is kept by path for a workspace that left the list, or before a new one takes its
    /// path: its rename field, its agent's task, its setup strip and running setup or full setup, its
    /// last runs, its place in "Run this setup?".
    ///
    /// A `ws-N` path is used again once its folder is gone, so none of this may outlive the workspace.
    func forgetWorkspaceState(at path: URL) {
        let key = PathKey.normalized(path)
        if case .workspace(let renamed) = renaming, PathKey.normalized(renamed) == key { renaming = nil }
        agentTasks[key] = nil
        if setupStatuses[key] != nil { setupStatuses[key] = nil }
        if runningSetups[key] != nil { runningSetups[key] = nil }
        if runningFullSetups[key] != nil { runningFullSetups[key] = nil }
        setupTasks[key] = nil
        groupSetupTasks[key] = nil
        if groupSetups[key] != nil { groupSetups[key] = nil }
        if groupSetupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) {
            groupSetupApprovals.removeAll { PathKey.normalized($0.workspace) == key }
        }
        services.workspaceRuns.forget(key)
        portsAsked.remove(key)
        let approvals = setupApprovals.compactMap { $0.without(key) }
        if approvals != setupApprovals { setupApprovals = approvals }
    }

    /// Drops everything kept for an earlier workspace at `path` before a new one takes it, the notes and
    /// choices Review kept for it too.
    ///
    /// Review forgets a copy only here and when the user deletes it: one that merely left git's list (a
    /// folder git sees as prunable, a volume not mounted) keeps its unsent notes.
    func forgetEarlierWorkspace(at path: URL) {
        forgetWorkspaceState(at: path)
        // Review may not be open yet: its notes kept from the last launch still name the path.
        (review ?? app?.reviews?.store(for: self))?.forget(copyAt: path)
    }

    /// Starts the agent of a workspace whose setup ended, or keeps it waiting.
    ///
    /// A failed setup opens a shell tab in place of the agent with the Setup failed strip, a stopped one
    /// with the Setup stopped strip; a setup the user did not type that needs approval waits in
    /// ``setupApprovals``, unless the user skipped exactly these commands before: then the agent starts
    /// with the Setup skipped strip.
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
        if let run { services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(path)) }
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
        let shellPaneID = currentFailure(at: path)?.shellPaneID
        switch outcome {
        case .needsApproval(let command, let commands, _) where skipsWithoutAsking(commands):
            setSetupStatus(.skipped(SkippedSetup(command: command)), at: path)
            guard !agentRuns else { return }
            startAgent(at: path, agent: agent, replacing: shellPaneID)
        case .needsApproval(let command, let commands, let origin):
            let waiter = SetupWaiter(workspace: path, agent: agent, startsAgent: !agentRuns)
            askApproval(command, commands: commands, origin: origin, for: waiter)
            if agentRuns { setSetupStatus(.skipped(SkippedSetup(command: command)), at: path) }
        // A setup has no time limit, so it never times out.
        case .finished, .cancelled, .couldNotStart, .keptChanges, .timedOut, nil:
            setSetupStatus(nil, at: path)
            guard !agentRuns else { return }
            startAgent(at: path, agent: agent, replacing: shellPaneID)
        }
    }

    /// What the Setup failed or Setup stopped strip shows for `outcome`, `nil` when the setup passed or
    /// did not run.
    static func failure(of outcome: SetupOutcome?) -> (code: Int32?, output: String)? {
        switch outcome {
        case .finished(let result) where !result.succeeded:
            (result.status, tail(result.stdoutText + result.stderrText))
        case .couldNotStart(let reason):
            (nil, reason)
        case .keptChanges(let file):
            (nil, "\(file) was changed in this workspace and is not committed; setup does not run over it.")
        // Only Stop setup and Delete cancel a setup.
        case .cancelled(let output):
            (nil, tail(output))
        case .finished, .needsApproval, .timedOut, nil:
            nil
        }
    }

    /// True when a new workspace goes on without `commands` and without asking.
    ///
    /// So it is once the user answered "Run this setup?" with Skip for exactly `commands`, the scripts
    /// of `.drakkar/workspace/` included, until they change; while a question about them is open again (Run
    /// setup now), a new workspace joins it instead.
    func skipsWithoutAsking(_ commands: WorkspaceCommands) -> Bool {
        guard app?.preferences(for: project.root).skippedCommands.contains(commands) == true else { return false }
        return !setupApprovals.contains(where: { $0.commands == commands })
    }

    /// Puts a workspace in line for "Run this setup?": it joins the question already open for the same
    /// commands, else a new question waits behind the others.
    func askApproval(_ command: String, commands: WorkspaceCommands, origin: SetupOrigin, for waiter: SetupWaiter) {
        let key = PathKey.normalized(waiter.workspace)
        guard let index = setupApprovals.firstIndex(where: { $0.commands == commands }) else {
            setupApprovals.append(
                SetupApproval(
                    workspace: waiter.workspace,
                    command: command,
                    commands: commands,
                    agent: waiter.agent,
                    startsAgent: waiter.startsAgent,
                    runs: waiter.runs,
                    startsOnHost: waiter.startsOnHost,
                    origin: origin,
                    changedFiles: changedFiles(of: commands)
                )
            )
            return
        }
        let waiting = setupApprovals[index].waiting
        guard !waiting.contains(where: { PathKey.normalized($0.workspace) == key }) else { return }
        setupApprovals[index].alsoWaiting.append(waiter)
    }

    /// Forgets the start of the agent a new workspace waits for, as when the task it was made for is deleted.
    ///
    /// Its first prompt goes, and its place in "Run this setup?": no answer to the question starts its agent, and the
    /// agent Run again on a Setup failed strip starts gets no task.
    ///
    /// A question goes on for the other workspaces in it. An agent on its way, after a setup that runs or passed, is
    /// left alone: it is ended as it comes.
    func forgetAgentStart(at path: URL) {
        guard let workspace = workspace(at: path), agentStage(of: workspace) != .agentStarted else { return }
        let key = PathKey.normalized(path)
        agentTasks[key] = nil
        guard waitsForApproval(path) else { return }
        let approvals = setupApprovals.compactMap { $0.without(key) }
        if approvals != setupApprovals { setupApprovals = approvals }
        if groupSetupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) {
            groupSetupApprovals.removeAll { PathKey.normalized($0.workspace) == key }
        }
        if groupSetups[key]?.phase == .waitingForApproval { groupSetups[key] = nil }
    }

    /// True when the setup of the workspace at `path` waits for an answer to "Run this setup?", of a
    /// workspace of several repositories for one of its projects; a full setup waiting for one does not count.
    func waitsForApproval(_ path: URL) -> Bool {
        let key = PathKey.normalized(path)
        if groupSetups[key]?.phase == .waitingForApproval { return true }
        if groupSetupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) { return true }
        return setupApprovals.contains {
            $0.waiting.contains { $0.runs == .setup && PathKey.normalized($0.workspace) == key }
        }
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
            guard let workspace = workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
            // A child workspace's tabs open in the background, this one too.
            let tab = addTab(in: workspace.path, kind: .shell, start: nil, activating: agentTasks[key] == nil)
            shellPaneID = tab.orderedPanes.first?.id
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
        setSetupStatus(stopped ? .stopped(failure) : .failed(failure), at: path)
        if !stopped { app?.tellSetupFailed(failure, at: path, in: self) }
    }

    /// The setup a Setup failed or Setup stopped strip shows.
    func currentFailure(at path: URL) -> SetupFailure? {
        switch setupStatus(at: path) {
        case .failed(let failure), .stopped(let failure): failure
        default: nil
        }
    }

    /// Shows `failure` running again on the strip the workspace has, Setup failed or Setup stopped.
    func markRunningAgain(_ failure: SetupFailure, at path: URL) {
        var failure = failure
        failure.isRunning = true
        if case .stopped = setupStatus(at: path) {
            setSetupStatus(.stopped(failure), at: path)
        } else {
            setSetupStatus(.failed(failure), at: path)
        }
    }

    /// The shell pane a failed setup opened, while it is still a shell.
    private func shellPane(_ id: UUID?) -> PaneModel? {
        guard let id else { return nil }
        return tabs.lazy.compactMap { $0.panes[id] }.first { $0.kind == .shell }
    }

    /// Starts the agent in the shell pane that waited for it, or in a new tab.
    func startAgent(at path: URL, agent: AgentKind, replacing shellPaneID: UUID?) {
        if agent.isAgent, let pane = shellPane(shellPaneID), let tab = tab(of: pane) {
            let task = agentTasks.removeValue(forKey: PathKey.normalized(path))
            // A task kept for an earlier workspace at this path is not this one's.
            if let task, task.workspace === workspace(of: tab) {
                pane.kind = agent
                launch(pane, start: task.start)
            } else {
                restart(pane)
            }
            activate(tab)
            workspace(of: tab).lastAgent = agent
        } else {
            startAgent(in: path, agent: agent)
        }
    }

    /// Runs the project's setup in a workspace and finishes as a new workspace would.
    ///
    /// The run is kept in ``setupTasks`` until it ends, for ``stopSetup(at:)``; cancelling the caller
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

    /// Runs `body` as the workspace's command that Stop setup and Delete cancel (``setupTasks``) until it
    /// ends; cancelling the caller cancels it too.
    func stoppable(
        at path: URL,
        _ body: @escaping @MainActor () async -> WorkspaceCommandRun?
    ) async -> WorkspaceCommandRun? {
        let key = PathKey.normalized(path)
        let task = Task { await body() }
        setupTasks[key] = task
        let run = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if setupTasks[key] == task { setupTasks[key] = nil }
        return run
    }

    private func performSetup(in path: URL, agent: AgentKind, agentRuns: Bool, asksApproval: Bool) async
        -> WorkspaceCommandRun?
    {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let key = PathKey.normalized(path)
        guard let workspace = workspaces.first(where: { PathKey.normalized($0.path) == key }) else {
            // Not a listed workspace: nothing runs, so nothing may show as running there.
            runningSetups[key] = nil
            return nil
        }
        let setup = workspaceSettings().setup
        runningSetups[key] = Self.firstCommand(of: setup)
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = await services.worktrees.setup(
            path,
            in: project.root,
            preferences: preferences,
            projects: groupProjectNames(at: path)
        )
        let duration = clock.now - start
        // Re-check after await: the workspace may have been deleted meanwhile, its state with it
        // (``forgetWorkspaceState(at:)``), and another made at its path.
        guard workspaces.contains(where: { $0 === workspace }) else { return nil }
        runningSetups[key] = nil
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
        if let command = runningSetups[key] { return command }
        if let server = serverSetup(at: path), !server.isFull { return server.command }
        guard groupSetups[key]?.phase == .running else { return nil }
        return runningGroupProject(at: path)?.command ?? ""
    }

    /// Shows the setup running in the workspace at `path` when it may start there now.
    ///
    /// Every start of a setup in a listed workspace goes through here before it awaits anything: from
    /// then on a second start and a Delete of the workspace are refused, and one refused here runs
    /// nothing. A strip still showing a run that ended asking "Run this setup?" does not refuse the answer.
    ///
    /// - Returns: False, with nothing shown, when the workspace is not listed, is being created or
    ///   removed, or a setup or full setup runs there.
    func markSetupRunning(at path: URL) -> Bool {
        let key = PathKey.normalized(path)
        guard let workspace = workspaces.first(where: { PathKey.normalized($0.path) == key }),
            !isBeingCreated(workspace), !removingWorktrees.contains(key),
            runningSetups[key] == nil, runningFullSetups[key] == nil
        else { return false }
        runningSetups[key] = Self.firstCommand(of: workspaceSettings().setup)
        return true
    }

    /// True while a setup, full setup or teardown runs in the workspace at `path`, one of its strips
    /// runs one, a removal of it is under way or it is still being created.
    func runsCommand(at path: URL) -> Bool {
        let key = PathKey.normalized(path)
        if runningSetups[key] != nil || runningFullSetups[key] != nil || removingWorktrees.contains(key) {
            return true
        }
        if groupSetups[key]?.phase == .running { return true }
        if let workspace = workspace(at: path), isBeingCreated(workspace) { return true }
        switch setupStatus(at: path) {
        case .failed(let failure), .stopped(let failure), .fullSetupFailed(let failure), .fullSetupStopped(let failure):
            return failure.isRunning
        case .skipped(let setup), .setupReady(let setup): return setup.isRunning
        case .sharedDatabase, nil: return false
        }
    }

    /// True while `workspace`, listed already, still copies files or runs its first setup: a refresh lists
    /// a new worktree before its creation ends.
    func isBeingCreated(_ workspace: WorkspaceModel) -> Bool {
        creatingWorkspaces.contains { $0.name == workspace.folderName }
    }

    /// Runs a removal plan of this project's worktrees and keeps the run of each teardown that ran or was
    /// refused now.
    ///
    /// The run is the workspace's last when the workspace stays, the project's last teardown of a deleted
    /// workspace when it went. A teardown readied for the trash runs at the purge, which keeps its run
    /// (``TrashKeeper``). Every worktree the plan tears down, removes or drops counts as busy
    /// (``runsCommand(at:)``) until the plan ends.
    ///
    /// - Parameters:
    ///   - steps: The plan's steps.
    ///   - preferences: The project's teardown command and approvals.
    ///   - trash: Where the folders go instead of being erased.
    /// - Returns: What the removal did.
    func removeWorktrees(
        plan steps: [RemovalStep],
        preferences: ProjectPreferences,
        trash: TrashRequest?
    ) async -> RemovalResult {
        let busy = Set(
            steps.compactMap { step -> String? in
                switch step {
                case .teardown(let worktree), .remove(let worktree, _, _), .dropStaleEntry(let worktree):
                    PathKey.normalized(worktree)
                case .unlock, .deleteBranch, .keepBranch:
                    nil
                }
            }
        )
        // Only the paths this plan added: another removal may hold some of them too.
        let added = busy.subtracting(removingWorktrees)
        removingWorktrees.formUnion(added)
        var trash = trash
        var projects: [String]?
        for case .teardown(let worktree) in steps {
            trash?.workspaceName = workspace(at: worktree).map(toolName(of:))
            projects = groupProjectNames(at: worktree)
        }
        let result = await services.worktrees.remove(
            plan: steps,
            in: project.root,
            preferences: preferences,
            trash: trash,
            projects: projects
        )
        removingWorktrees.subtract(added)
        noteRemoval(result)
        return result
    }

    /// Keeps what the teardowns of a removal ran in the run log, and notes that worktrees went.
    func noteRemoval(_ result: RemovalResult) {
        let removed = Set(
            result.steps.compactMap { done -> String? in
                if case .remove(let worktree, _, _) = done.step, !done.failed { return PathKey.normalized(worktree) }
                return nil
            }
        )
        for done in result.steps {
            guard case .teardown(let worktree) = done.step, let run = done.run else { continue }
            let key = PathKey.normalized(worktree)
            // A workspace's runs go with it; the teardown of one deleted stays with the project.
            if removed.contains(key) {
                let name = workspace(at: worktree).map(toolName(of:))
                services.workspaceRuns.recordRemoved(
                    RemovedWorkspaceRun(workspace: name ?? worktree.lastPathComponent, run: run),
                    in: PathKey.normalized(project.root)
                )
            } else {
                services.workspaceRuns.record(run, as: .teardown, in: key)
            }
        }
        noteWorkspaceRemoved()
    }

    /// The first line of a setup, for `setting up · uv sync`; empty without one.
    static func firstCommand(of setup: String?) -> String {
        setup?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    // MARK: - Strip actions

    /// Run setup now on the Setup skipped and Setup ready strips: runs the setup in the background under the running
    /// agent, asking "Run this setup?" again first.
    package func runSkippedSetup(in path: URL) async {
        // Whether the commands may run is told by the files as they are now.
        await reloadWorkspaceSettings()
        var skipped: SkippedSetup
        let isReady: Bool
        switch setupStatus(at: path) {
        case .skipped(let current): (skipped, isReady) = (current, false)
        case .setupReady(let current): (skipped, isReady) = (current, true)
        default: return
        }
        guard !runsCommand(at: path) else { return }
        // A skip happens only when the agent starts, and it starts only the default agent.
        let agent = AgentKind.defaultAgent
        let settings = workspaceSettings()
        // Run setup now is not "Run this setup?": commands the user did not type are asked about again.
        if let commands = settings.approvable, !settings.isApproved {
            askApproval(
                settings.setup ?? skipped.command,
                commands: commands,
                origin: settings.origin,
                for: SetupWaiter(workspace: path, agent: agent, startsAgent: false)
            )
            return
        }
        guard markSetupRunning(at: path) else { return }
        skipped.isRunning = true
        setSetupStatus(isReady ? .setupReady(skipped) : .skipped(skipped), at: path)
        await runSetup(in: path, agent: agent, agentRuns: true)
    }

    /// Run again on the Setup failed and Setup stopped strips.
    ///
    /// The same commands, then the agent when they pass; on the Full setup failed and Full setup stopped strips, the
    /// full setup (``runFullSetup(in:)``). In a workspace of several repositories, the setups of the projects the strip
    /// names, through ``runGroupSetup(at:projects:waiter:)``; when the commands of one of them wait for the user's
    /// approval, the folder's "Run this setup?" asks first and its answer runs them.
    package func runFailedSetupAgain(in path: URL) async {
        await reloadWorkspaceSettings()
        switch setupStatus(at: path) {
        case .fullSetupFailed, .fullSetupStopped:
            await runFullSetup(in: path)
            return
        default:
            break
        }
        if let model = workspace(at: path), let group = workspaceGroup(of: model) {
            await runFailedGroupSetupAgain(in: model, group: group)
            return
        }
        guard let failure = currentFailure(at: path), !runsCommand(at: path), markSetupRunning(at: path) else {
            return
        }
        markRunningAgain(failure, at: path)
        await runSetup(in: path, agent: failure.agent, agentRuns: failure.agentRuns)
    }

    /// Run again on the Setup failed and Setup stopped strips of the workspace of several repositories `model`.
    private func runFailedGroupSetupAgain(in model: WorkspaceModel, group: WorkspaceGroup) async {
        let path = model.path
        guard let failure = currentFailure(at: path), !failure.isRunning, !waitsForApproval(path) else { return }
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
            groupSetups[PathKey.normalized(path)] = GroupSetupState(
                phase: .waitingForApproval,
                projects: failure.projects,
                failures: []
            )
            return
        }
        let targets = await groupSetupTargets(of: group, only: Set(failure.projects))
        // Re-check after await: a second press, or the agent, may have started them meanwhile.
        guard currentFailure(at: path)?.isRunning == false, !targets.isEmpty, workspace(at: path) === model else {
            return
        }
        guard let started = runGroupSetup(at: path, projects: targets, waiter: waiter) else {
            if groupSetup(at: path)?.phase != .running { failGroupSetupStart(of: targets, at: path, waiter: waiter) }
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
    ///   workspace went meanwhile or it may not start there now (``markSetupRunning(at:)``).
    func startSetupAgain(in path: URL) -> Task<WorkspaceCommandRun?, Never> {
        guard markSetupRunning(at: path) else { return Task { nil } }
        return setupAgain(in: path)
    }

    /// Runs the setup again in a workspace already marked as running it (``markSetupRunning(at:)``), as
    /// ``startSetupAgain(in:)`` does once it marked it; with `asksApproval` false, as a project of a workspace
    /// of several repositories, a setup that needs approval is not asked about here: the folder asks.
    func setupAgain(in path: URL, asksApproval: Bool = true) -> Task<WorkspaceCommandRun?, Never> {
        var agent = workspace(at: path)?.lastAgent ?? .defaultAgent
        var agentRuns = true
        switch setupStatus(at: path) {
        case .failed(let failure), .stopped(let failure):
            (agent, agentRuns) = (failure.agent, failure.agentRuns)
            markRunningAgain(failure, at: path)
        case .skipped(var skipped):
            skipped.isRunning = true
            setSetupStatus(.skipped(skipped), at: path)
        case .setupReady(var skipped):
            skipped.isRunning = true
            setSetupStatus(.setupReady(skipped), at: path)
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
    package func startAgentDespiteSetup(in path: URL) {
        guard let failure = currentFailure(at: path), !failure.isRunning else { return }
        setSetupStatus(nil, at: path)
        let key = PathKey.normalized(path)
        if groupSetups[key]?.phase == .failed { groupSetups[key] = nil }
        guard !failure.agentRuns else { return }
        startAgent(at: path, agent: failure.agent, replacing: failure.shellPaneID)
    }

    /// Stop setup in a workspace row's menu: stops the running setup with its process group and returns
    /// once its run ended; the processes got SIGTERM by then and may take a moment to exit.
    ///
    /// The workspace keeps what the setup did so far and shows the Setup stopped strip; an agent that
    /// waited for the setup does not start. In a workspace of several repositories it stops the setups of
    /// its projects, the running one and those still to run (``runGroupSetup(at:projects:waiter:)``).
    package func stopSetup(at path: URL) async {
        let key = PathKey.normalized(path)
        if let group = groupSetupTasks[key] {
            group.cancel()
            _ = await group.value
            return
        }
        guard let task = setupTasks[key] else {
            // A setup its server runs itself: the server stops it.
            if serverSetup(at: path) != nil, let host = services.server?.id {
                await app?.stopServerSetup(at: path, on: host)
            }
            return
        }
        task.cancel()
        _ = await task.value
    }

    /// The setup the server of this place runs itself in the workspace at `path`, for its agent; `nil` for none, and
    /// for this Mac's places.
    func serverSetup(at path: URL) -> HostRunningSetup? {
        guard let host = services.server?.id else { return nil }
        return app?.serverSetup(at: path, on: host)
    }

    /// Stop setup in the menu of a "creating…" row: stops the setup of the workspace being created as
    /// `id`, once its files are copied; it is then made with the Setup stopped strip.
    package func stopSetup(ofCreating id: PendingWorkspace.ID) {
        guard creatingWorkspaces.first(where: { $0.id == id })?.setupCommand != nil else { return }
        creationTasks[id]?.cancel()
    }

    /// Closes the setup strip of a workspace.
    package func dismissSetupStatus(at path: URL) {
        setSetupStatus(nil, at: path)
    }

    /// The last ``setupOutputLines`` lines of `text`, without the trailing newline.
    static func tail(_ text: String) -> String {
        let lines = text.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(setupOutputLines).joined(separator: "\n")
    }
}
