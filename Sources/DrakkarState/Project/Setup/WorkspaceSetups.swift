import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the setups of a project's workspaces take from the app: the user's answers to "Run this setup?" and the
/// setups a server runs itself.
@MainActor
protocol WorkspaceSetupsApp: ProjectMachineAgents {
    var settings: Settings { get }
    /// What is kept about each project.
    var preferencesApp: any SavedPreferencesApp { get }
    /// The setups a server runs itself.
    var serverAgentsApp: any ProjectServerAgentsApp { get }
    /// The paired devices, one of which may have begun a workspace and be removed since.
    var devices: DevicesStore { get }
}

extension AppStore: WorkspaceSetupsApp {}

/// What the setups of a project's workspaces need from the project.
@MainActor
protocol WorkspaceSetupsDelegate: AnyObject {
    func workspace(at path: URL) -> WorkspaceModel?
    func isBeingCreated(_ workspace: WorkspaceModel) -> Bool
    /// True while a removal plan takes down the worktree at the normalized path `key`.
    func isRemovingWorktree(_ key: String) -> Bool
    func toolName(of workspace: WorkspaceModel) -> String
    /// The setups of the project at `root`: this one, a member of its folder or another open project.
    func setups(at root: URL) -> WorkspaceSetups?
    func refreshGit() async
    func tellSetupFailed(_ failure: SetupFailure, at path: URL)
}

/// What the setups of a project's workspaces need from its tabs: the shell that waits in an agent's place, and the
/// agent once its setup let it start.
@MainActor
protocol WorkspaceSetupsTabs: AnyObject {
    /// Opens a shell tab in the workspace at `path` to wait in its agent's place.
    ///
    /// - Returns: The shell's pane.
    func openShell(inPlaceOfAgentIn path: URL) -> UUID?
    /// Starts the agent in the shell pane that waited for it, or in a new tab.
    func startAgent(at path: URL, agent: AgentKind, replacing shellPaneID: UUID?, inFront: Bool)
    /// The paired device that last set the agent waiting at `path` going.
    func device(behindAgentAt path: URL) -> String?
    func setDevice(_ device: String?, behindAgentAt path: URL)
}

extension ProjectStore: WorkspaceSetupsDelegate {
    func isRemovingWorktree(_ key: String) -> Bool {
        removals.removingWorktrees.contains(key)
    }

    /// True while `workspace`, listed already, still copies files or runs its first setup: a refresh lists
    /// a new worktree before its creation ends.
    func isBeingCreated(_ workspace: WorkspaceModel) -> Bool {
        creations.isBeingCreated(workspace)
    }

    func setups(at root: URL) -> WorkspaceSetups? {
        projectStore(at: root)?.setups
    }

    func tellSetupFailed(_ failure: SetupFailure, at path: URL) {
        app?.noticesApp.tellSetupFailed(failure, at: path, in: self)
    }
}

/// The setups and full setups of a project's workspaces: what runs, what waits for "Run this setup?" and the strips
/// that show how they ended, by the workspace's normalized path.
@MainActor
@Observable
package final class WorkspaceSetups {
    /// Lines of setup output kept for Show output.
    static let outputLines = 200

    /// "Run this setup?" questions in the order they came, one per distinct set of commands; each
    /// answer covers every workspace waiting on it.
    package internal(set) var approvals: [SetupApproval] = []
    /// What happened to the setup of each workspace whose strip is showing, by normalized path.
    package internal(set) var statuses: [String: WorkspaceSetupStatus] = [:]
    /// The first command of each setup running after "Run this setup?", by normalized path.
    package internal(set) var running: [String: String] = [:]
    /// The first command of each full setup running, by normalized path; apart from ``running``,
    /// as a full setup neither keeps the workspace preparing nor holds the agent that made it.
    package internal(set) var runningFull: [String: String] = [:]
    /// How the setup of the projects of each workspace of several repositories of this folder goes, by the
    /// normalized path of the workspace's folder: running, waiting for "Run this setup?" or failed.
    package internal(set) var groups: [String: GroupSetupState] = [:]
    /// "Run this setup?" of new workspaces of several repositories of this folder, one per workspace, in the
    /// order they came.
    package internal(set) var groupApprovals: [GroupSetupApproval] = []
    /// Each running setup or full setup of a listed workspace, by normalized path; Stop setup and
    /// Delete cancel it.
    @ObservationIgnored var tasks: [String: Task<WorkspaceCommandRun?, Never>] = [:]
    @ObservationIgnored var agentsToStart: Set<String> = []
    /// The run of the setups of the projects of each workspace of several repositories, by the normalized
    /// path of the workspace's folder; Stop setup cancels it.
    @ObservationIgnored var groupTasks: [String: Task<[GroupSetupRun], Never>] = [:]
    /// The project whose workspaces these are.
    @ObservationIgnored weak var delegate: (any WorkspaceSetupsDelegate)?
    /// The project's tabs, which the agents of new workspaces start in.
    @ObservationIgnored weak var agentTabs: (any WorkspaceSetupsTabs)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The project's workspace settings, which the setups run.
    let settings: WorkspaceSettingsState
    /// The workspaces of the folder of several repositories, whose projects' setups run together.
    let multiRepo: WorkspaceGroups
    @ObservationIgnored weak let app: (any WorkspaceSetupsApp)?

    init(
        model: ProjectModel,
        settings: WorkspaceSettingsState,
        multiRepo: WorkspaceGroups,
        app: (any WorkspaceSetupsApp)?
    ) {
        self.model = model
        self.settings = settings
        self.multiRepo = multiRepo
        self.app = app
    }

    /// The project's saved preferences: the user's answers to "Run this setup?"; the defaults without an app.
    var preferences: ProjectPreferences {
        app?.preferencesApp.preferences(for: model.project.root) ?? ProjectPreferences(root: model.project.root)
    }

    /// Changes what is kept about the project, starting from the saved entry.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferencesApp.preferences(for: model.project.root)
        change(&entry)
        app.preferencesApp.remember(entry)
    }

    /// The question the dialog shows: the first in line.
    package var approval: SetupApproval? { approvals.first }

    /// The "Run this setup?" of a new workspace of several repositories the window shows: the first in line.
    package var groupApproval: GroupSetupApproval? { groupApprovals.first }

    // MARK: - Strips

    /// The setup status of the workspace at `path`, `nil` when its strip is not shown.
    package func status(at path: URL) -> WorkspaceSetupStatus? {
        guard !statuses.isEmpty else { return nil }
        return statuses[PathKey.normalized(path)]
    }

    func setStatus(_ status: WorkspaceSetupStatus?, at path: URL) {
        statuses[PathKey.normalized(path)] = status
    }

    /// The setup a Setup failed or Setup stopped strip shows.
    func currentFailure(at path: URL) -> SetupFailure? {
        switch status(at: path) {
        case .failed(let failure), .stopped(let failure): failure
        default: nil
        }
    }

    /// Shows `failure` running again on the strip the workspace has, Setup failed or Setup stopped.
    func markRunningAgain(_ failure: SetupFailure, at path: URL) {
        var failure = failure
        failure.isRunning = true
        if case .stopped = status(at: path) {
            setStatus(.stopped(failure), at: path)
        } else {
            setStatus(.failed(failure), at: path)
        }
    }

    /// How the setup of the projects of the workspace of several repositories at `folder` goes; `nil` when
    /// none runs, waits or failed.
    package func group(at folder: URL) -> GroupSetupState? {
        groups[PathKey.normalized(folder)]
    }

    // MARK: - Forgetting

    /// Drops what is kept for the workspace whose normalized path is `key`: its strip, its running setup or
    /// full setup and its place in "Run this setup?".
    func forget(_ key: String) {
        if statuses[key] != nil { statuses[key] = nil }
        if running[key] != nil { running[key] = nil }
        if runningFull[key] != nil { runningFull[key] = nil }
        tasks[key] = nil
        groupTasks[key] = nil
        agentsToStart.remove(key)
        if groups[key] != nil { groups[key] = nil }
        leaveQuestions(key)
    }

    /// Takes the workspace whose normalized path is `key` out of "Run this setup?", with the group setup that waits
    /// for the answer.
    func forgetQuestions(of key: String) {
        leaveQuestions(key)
        if groups[key]?.phase == .waitingForApproval { groups[key] = nil }
    }

    private func leaveQuestions(_ key: String) {
        let next = approvals.compactMap { $0.without(key) }
        if next != approvals { approvals = next }
        if groupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) {
            groupApprovals.removeAll { PathKey.normalized($0.workspace) == key }
        }
    }

    // MARK: - Run this setup?

    /// Puts a workspace in line for "Run this setup?": it joins the question already open for the same
    /// commands, else a new question waits behind the others.
    func askApproval(_ command: String, commands: WorkspaceCommands, origin: SetupOrigin, for waiter: SetupWaiter) {
        let key = PathKey.normalized(waiter.workspace)
        guard let index = approvals.firstIndex(where: { $0.commands == commands }) else {
            approvals.append(
                SetupApproval(
                    workspace: waiter.workspace,
                    command: command,
                    commands: commands,
                    agent: waiter.agent,
                    startsAgent: waiter.startsAgent,
                    runs: waiter.runs,
                    startsOnHost: waiter.startsOnHost,
                    origin: origin,
                    changedFiles: settings.changedFiles(of: commands)
                )
            )
            return
        }
        let waiting = approvals[index].waiting
        guard !waiting.contains(where: { PathKey.normalized($0.workspace) == key }) else { return }
        approvals[index].alsoWaiting.append(waiter)
    }

    /// True when the setup of the workspace at `path` waits for an answer to "Run this setup?", of a
    /// workspace of several repositories for one of its projects; a full setup waiting for one does not count.
    func waitsForApproval(_ path: URL) -> Bool {
        let key = PathKey.normalized(path)
        if groups[key]?.phase == .waitingForApproval { return true }
        if groupApprovals.contains(where: { PathKey.normalized($0.workspace) == key }) { return true }
        return approvals.contains {
            $0.waiting.contains { $0.runs == .setup && PathKey.normalized($0.workspace) == key }
        }
    }

    func startsAgent(at path: URL) -> Bool {
        let key = PathKey.normalized(path)
        if agentsToStart.contains(key) { return true }
        if groupApprovals.contains(where: { !$0.agentRuns && PathKey.normalized($0.workspace) == key }) { return true }
        return approvals.contains { question in
            question.waiting.contains { $0.startsAgent && PathKey.normalized($0.workspace) == key }
        }
    }

    func runsSetup(at path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return running[key] != nil || groups[key]?.phase == .running
    }

    /// Takes the question of the workspace of several repositories at `folder` out of line, `nil` when none waits.
    func takeGroupQuestion(at folder: URL) -> GroupSetupApproval? {
        let key = PathKey.normalized(folder)
        guard let index = groupApprovals.firstIndex(where: { PathKey.normalized($0.workspace) == key }) else {
            return nil
        }
        return groupApprovals.remove(at: index)
    }

    /// Takes the project at `root` out of the "Run this setup?" of the workspace at `folder` its machine asked.
    ///
    /// Its setup no longer waits there; a question with no project left goes.
    func settleHostGroupSetup(at folder: URL, project root: URL) {
        let key = PathKey.normalized(folder)
        let rootKey = PathKey.normalized(root)
        let next = groupApprovals.compactMap { question -> GroupSetupApproval? in
            guard question.startsOnHost, PathKey.normalized(question.workspace) == key else { return question }
            var question = question
            question.projects.removeAll { PathKey.normalized($0.root) == rootKey }
            return question.projects.isEmpty ? nil : question
        }
        if next != groupApprovals { groupApprovals = next }
    }

    // MARK: - Running

    /// Runs `body` as the workspace's command that Stop setup and Delete cancel (``tasks``) until it
    /// ends; cancelling the caller cancels it too.
    func stoppable(
        at path: URL,
        _ body: @escaping @MainActor () async -> WorkspaceCommandRun?
    ) async -> WorkspaceCommandRun? {
        let key = PathKey.normalized(path)
        let task = Task { await body() }
        tasks[key] = task
        let run = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if tasks[key] == task { tasks[key] = nil }
        return run
    }

    /// Stops the setup or full setup running here in the workspace at `path`, or the setups of the projects of a
    /// workspace of several repositories, and returns once its run ended.
    ///
    /// - Returns: False when none runs here.
    func stop(at path: URL) async -> Bool {
        let key = PathKey.normalized(path)
        if let group = groupTasks[key] {
            group.cancel()
            _ = await group.value
            return true
        }
        guard let task = tasks[key] else { return false }
        task.cancel()
        _ = await task.value
        return true
    }

    /// Shows the setup running in the workspace at `path` when it may start there now.
    ///
    /// Every start of a setup in a listed workspace goes through here before it awaits anything: from
    /// then on a second start and a Delete of the workspace are refused, and one refused here runs
    /// nothing. A strip still showing a run that ended asking "Run this setup?" does not refuse the answer.
    ///
    /// - Returns: False, with nothing shown, when the workspace is not listed, is being created or
    ///   removed, or a setup or full setup runs there.
    func markRunning(at path: URL) -> Bool {
        guard let delegate else { return false }
        let key = PathKey.normalized(path)
        guard let workspace = model.workspaces.first(where: { PathKey.normalized($0.path) == key }),
            !delegate.isBeingCreated(workspace), !delegate.isRemovingWorktree(key),
            running[key] == nil, runningFull[key] == nil
        else { return false }
        running[key] = Self.firstCommand(of: settings.snapshot().setup)
        return true
    }

    /// True while a setup, full setup or teardown runs in the workspace at `path`, one of its strips
    /// runs one, a removal of it is under way or it is still being created.
    func runsCommand(at path: URL) -> Bool {
        let key = PathKey.normalized(path)
        if running[key] != nil || runningFull[key] != nil || delegate?.isRemovingWorktree(key) == true {
            return true
        }
        if groups[key]?.phase == .running { return true }
        if let delegate, let workspace = delegate.workspace(at: path), delegate.isBeingCreated(workspace) {
            return true
        }
        switch status(at: path) {
        case .failed(let failure), .stopped(let failure), .fullSetupFailed(let failure), .fullSetupStopped(let failure):
            return failure.isRunning
        case .skipped(let setup), .setupReady(let setup): return setup.isRunning
        case .sharedDatabase, nil: return false
        }
    }

    /// Ends the setup of a project of a workspace of several repositories that a Stop setup reached before it
    /// ran: the workspace no longer counts as running it, and its last setup run is a stopped one, so the
    /// strip's Run again and the agent's instructions name the project.
    func stopBeforeSetup(at worktree: URL) -> WorkspaceCommandRun {
        let key = PathKey.normalized(worktree)
        running[key] = nil
        let run = WorkspaceCommandRun(
            command: settings.snapshot().setup ?? "",
            started: Date(),
            duration: nil,
            result: .cancelled,
            output: ""
        )
        model.services.workspaceRuns.record(run, as: .setup, in: key)
        return run
    }

    // MARK: - Full setup

    /// Why Run full setup cannot run in the workspace at `path` now; `nil` when it can.
    ///
    /// Commands not allowed yet do not block it: Run full setup asks "Run this setup?" first. After a
    /// restart the setup's last run in the workspace run log stands in for its strip.
    package func fullSetupBlock(at path: URL) -> FullSetupBlock? {
        guard let delegate else { return nil }
        let key = PathKey.normalized(path)
        if let workspace = delegate.workspace(at: path), delegate.isBeingCreated(workspace) { return .creating }
        if delegate.isRemovingWorktree(key) { return .deleting }
        if runningFull[key] != nil { return .running }
        if running[key] != nil || waitsForApproval(path) { return .setupRunning }
        if let block = Self.fullSetupBlock(by: status(at: path)) { return block }
        return Self.fullSetupBlock(byLogged: model.services.workspaceRuns.lastRuns(in: key)?.setup?.result)
    }

    /// What the workspace's strip says against a full setup, `nil` when it says nothing against one.
    private static func fullSetupBlock(by status: WorkspaceSetupStatus?) -> FullSetupBlock? {
        switch status {
        case .failed(let failure): failure.isRunning ? .setupRunning : .setupFailed
        case .stopped(let failure): failure.isRunning ? .setupRunning : .setupStopped
        case .skipped(let setup), .setupReady(let setup): setup.isRunning ? .setupRunning : .setupSkipped
        case .fullSetupFailed(let failure), .fullSetupStopped(let failure): failure.isRunning ? .running : nil
        case .sharedDatabase, nil: nil
        }
    }

    /// What the workspace's last setup in the run log says against a full setup, as its strip would have.
    private static func fullSetupBlock(byLogged result: WorkspaceCommandRun.Result?) -> FullSetupBlock? {
        switch result {
        case .failed, .couldNotStart, .keptChanges: .setupFailed
        case .cancelled: .setupStopped
        case .notApproved: .setupSkipped
        case .succeeded, nil: nil
        }
    }

    /// True while the full setup runs in the workspace at `path`: its menu offers Stop full setup.
    package func runsFullSetup(at path: URL) -> Bool {
        runningFull[PathKey.normalized(path)] != nil
    }

    /// What a workspace row reads during and after its full setup: `full setup…`, `full setup failed`,
    /// `full setup stopped`; `nil` otherwise.
    func fullSetupNote(at path: URL) -> String? {
        if runsFullSetup(at: path) { return "full setup…" }
        switch status(at: path) {
        case .fullSetupFailed(let failure): return failure.isRunning ? "full setup…" : "full setup failed"
        case .fullSetupStopped(let failure): return failure.isRunning ? "full setup…" : "full setup stopped"
        default: return nil
        }
    }

    /// Starts the full setup for `run_workspace_setup`; the caller checked that the user allowed it.
    ///
    /// The workspace counts as running it (``runsCommand(at:)``) as soon as this returns. Should the
    /// scripts of `.drakkar/workspace/` change between the check and the run, nothing runs and nothing is asked.
    ///
    /// - Returns: The full setup's task, whose value is the run, `nil` when the project has none or it may
    ///   not run there now (``fullSetupBlock(at:)``).
    func startFullSetup(in path: URL) -> Task<WorkspaceCommandRun?, Never> {
        guard markFullSetupRunning(at: path) else { return Task { nil } }
        // Unstructured: the full setup must outlive the MCP request when it takes longer than the answer may wait.
        return Task { await runFullSetup(in: path, asksApproval: false) }
    }

    /// Runs the full setup in a workspace as Stop setup and Delete can stop it, and shows its outcome.
    ///
    /// - Parameters:
    ///   - path: The workspace's folder.
    ///   - asksApproval: True to ask "Run this setup?" when the commands turn out to need the
    ///     user's approval, as the user's own run does; an agent's run is only refused.
    /// - Returns: The run, `nil` when the project has no full setup or the workspace went meanwhile.
    @discardableResult
    func runFullSetup(in path: URL, asksApproval: Bool) async -> WorkspaceCommandRun? {
        await stoppable(at: path) { [self] in await performFullSetup(in: path, asksApproval: asksApproval) }
    }

    private func performFullSetup(in path: URL, asksApproval: Bool) async -> WorkspaceCommandRun? {
        let key = PathKey.normalized(path)
        guard delegate != nil, let workspace = model.workspaces.first(where: { PathKey.normalized($0.path) == key }),
            let command = settings.snapshot().fullSetup
        else {
            // Nothing runs, so nothing may show as running there.
            stopShowingFullSetupRunning(at: path)
            return nil
        }
        let services = model.services
        runningFull[key] = Self.firstCommand(of: command)
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = await services.worktrees.fullSetup(
            path,
            in: model.project.root,
            preferences: preferences,
            projects: multiRepo.groupProjectNames(at: path)
        )
        let duration = clock.now - start
        // Re-check after await: the workspace may have been deleted meanwhile, its state with it
        // (``forget(_:)``), and another made at its path.
        guard model.workspaces.contains(where: { $0 === workspace }) else {
            return nil
        }
        runningFull[key] = nil
        let run = outcome.map { WorkspaceCommandRun($0, command: command, started: started, duration: duration) }
        finishFullSetup(outcome, run: run, in: workspace, asksApproval: asksApproval)
        return run
    }

    /// Keeps the full setup's run and shows how it ended: a failure or a stop on its strip under the
    /// running agent, a pass clears the strip of an earlier one.
    private func finishFullSetup(
        _ outcome: SetupOutcome?,
        run: WorkspaceCommandRun?,
        in workspace: WorkspaceModel,
        asksApproval: Bool
    ) {
        let path = workspace.path
        if let run { model.services.workspaceRuns.record(run, as: .fullSetup, in: PathKey.normalized(path)) }
        if let failure = Self.failure(of: outcome) {
            let shown = SetupFailure(
                code: failure.code,
                date: Date(),
                output: failure.output,
                agent: nextAgent(of: workspace),
                agentRuns: true
            )
            let stopped = if case .cancelled = outcome { true } else { false }
            setStatus(stopped ? .fullSetupStopped(shown) : .fullSetupFailed(shown), at: path)
            return
        }
        if case .needsApproval(let command, let commands, let origin) = outcome, asksApproval {
            let waiter = SetupWaiter(
                workspace: path,
                agent: nextAgent(of: workspace),
                startsAgent: false,
                runs: .fullSetup
            )
            askApproval(command, commands: commands, origin: origin, for: waiter)
        }
        // Passed, or did not run: an earlier failure's strip goes, one that ran again shows it no longer runs.
        switch status(at: path) {
        case .fullSetupFailed(var failure), .fullSetupStopped(var failure):
            if outcome?.succeeded == true {
                setStatus(nil, at: path)
            } else {
                failure.isRunning = false
                showFullSetupFailure(failure, at: path)
            }
        default:
            break
        }
    }

    /// Shows the full setup running in the workspace at `path` when it may run there now, on the row and on
    /// the Full setup failed or stopped strip if one is shown.
    ///
    /// Every start goes through here before it awaits anything: from then on a second start and a Delete
    /// of the workspace are refused, and one refused here runs nothing.
    ///
    /// - Returns: False, with nothing shown, when the workspace is not listed, the project has no full
    ///   setup or ``fullSetupBlock(at:)`` gives a reason.
    func markFullSetupRunning(at path: URL) -> Bool {
        guard delegate != nil else { return false }
        let key = PathKey.normalized(path)
        guard model.workspaces.contains(where: { PathKey.normalized($0.path) == key }),
            fullSetupBlock(at: path) == nil,
            let command = settings.snapshot().fullSetup
        else { return false }
        runningFull[key] = Self.firstCommand(of: command)
        switch status(at: path) {
        case .fullSetupFailed(var failure), .fullSetupStopped(var failure):
            failure.isRunning = true
            showFullSetupFailure(failure, at: path)
        default:
            break
        }
        return true
    }

    func stopShowingFullSetupRunning(at path: URL) {
        let key = PathKey.normalized(path)
        if runningFull[key] != nil { runningFull[key] = nil }
        switch status(at: path) {
        case .fullSetupFailed(var failure), .fullSetupStopped(var failure):
            failure.isRunning = false
            showFullSetupFailure(failure, at: path)
        default:
            break
        }
    }

    /// Puts `failure` back on the strip the workspace has, Full setup failed or Full setup stopped.
    private func showFullSetupFailure(_ failure: SetupFailure, at path: URL) {
        if case .fullSetupStopped = status(at: path) {
            setStatus(.fullSetupStopped(failure), at: path)
        } else {
            setStatus(.fullSetupFailed(failure), at: path)
        }
    }

    /// Ends the full setup of a project of a workspace of several repositories that a Stop full setup reached
    /// before it ran: the workspace no longer counts as running it, and its last full setup run is a stopped one.
    func stopBeforeFullSetup(at worktree: URL) -> WorkspaceCommandRun {
        stopShowingFullSetupRunning(at: worktree)
        let run = WorkspaceCommandRun(
            command: settings.snapshot().fullSetup ?? "",
            started: Date(),
            duration: nil,
            result: .cancelled,
            output: ""
        )
        model.services.workspaceRuns.record(run, as: .fullSetup, in: PathKey.normalized(worktree))
        return run
    }

    // MARK: - Words

    /// What the Setup failed or Setup stopped strip shows for `outcome`, `nil` when the setup passed or
    /// did not run.
    static func failure(of outcome: SetupOutcome?) -> (code: Int32?, output: String)? {
        switch outcome {
        case .finished(let result) where !result.succeeded:
            (result.status, tail(result.stdoutText + result.stderrText))
        case .couldNotStart(let reason):
            (nil, reason)
        case .keptChanges(let file):
            (nil, WorkspaceCommandRun.keptChanges(file))
        // Only Stop setup and Delete cancel a setup.
        case .cancelled(let output):
            (nil, tail(output))
        case .finished, .needsApproval, .timedOut, nil:
            nil
        }
    }

    /// The first line of a setup, for `setting up · uv sync`; empty without one.
    static func firstCommand(of setup: String?) -> String {
        setup?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    /// The last ``outputLines`` lines of `text`, without the trailing newline.
    static func tail(_ text: String) -> String {
        let lines = text.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(outputLines).joined(separator: "\n")
    }

    /// What Show output of the Setup failed strip of a workspace of several repositories shows: the end of
    /// each failed project's output, under its name when there are several.
    static func output(of failures: [GroupSetupRun]) -> String {
        WorkspaceToolFacts.setupFailures(failures.map { ($0.project, $0.run) }, each: \.failureText)
    }
}
