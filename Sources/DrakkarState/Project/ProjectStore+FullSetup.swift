import DrakkarModel
import DrakkarServices
import Foundation

/// Why Run full setup cannot run in a workspace now.
///
/// The full setup only brings a ready light workspace to the full one: not while its setup runs, nor
/// after it failed, was stopped or skipped.
package enum FullSetupBlock: Sendable, Hashable {
    /// The workspace is still being created.
    case creating
    /// The workspace is being deleted.
    case deleting
    /// Its full setup runs already.
    case running
    /// Its setup runs, or waits for "Run this setup?".
    case setupRunning
    case setupFailed
    case setupStopped
    /// Its setup was skipped, or appeared after the workspace was made without one.
    case setupSkipped

    /// The reason in a few words, as a disabled menu item shows it: `setup failed`.
    package var reason: String {
        switch self {
        case .creating: "creating"
        case .deleting: "deleting"
        case .running: "running"
        case .setupRunning: "setup running"
        case .setupFailed: "setup failed"
        case .setupStopped: "setup stopped"
        case .setupSkipped: "setup skipped"
        }
    }
}

extension WorkspaceSettingsSnapshot {
    /// True when the commands may run without asking.
    ///
    /// They are the user's own, or allowed exactly as they are now, with no new text waiting for Allow and
    /// not skipped. A command waiting to go still runs.
    package var runsWithoutAsking: Bool {
        !waitsForNewText && !isSkipped && (approvable == nil || isApproved)
    }

    /// True when a new text waits for Allow, which holds the commands back; what waits to go does not.
    package var waitsForNewText: Bool { pending?.hasNewText == true }
}

extension ProjectStore {
    /// Why Run full setup cannot run in the workspace at `path` now; `nil` when it can.
    ///
    /// Commands not allowed yet do not block it: Run full setup asks "Run this setup?" first. After a
    /// restart the setup's last run in the workspace run log stands in for its strip.
    package func fullSetupBlock(at path: URL) -> FullSetupBlock? {
        let key = PathKey.normalized(path)
        if let workspace = workspace(at: path), isBeingCreated(workspace) { return .creating }
        if removingWorktrees.contains(key) { return .deleting }
        if runningFullSetups[key] != nil { return .running }
        if runningSetups[key] != nil || waitsForApproval(path) { return .setupRunning }
        if let block = Self.fullSetupBlock(by: setupStatus(at: path)) { return block }
        return Self.fullSetupBlock(byLogged: services.workspaceRuns.lastRuns(in: key)?.setup?.result)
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

    /// The project's full setup when it may run without asking, `nil` without one or while it waits for
    /// Allow or "Run this setup?".
    var allowedFullSetup: String? {
        let settings = workspaceSettings()
        return settings.runsWithoutAsking ? settings.fullSetup : nil
    }

    /// True while the full setup runs in the workspace at `path`: its menu offers Stop full setup.
    package func runsFullSetup(at path: URL) -> Bool {
        runningFullSetups[PathKey.normalized(path)] != nil
    }

    /// What a workspace row reads during and after its full setup: `full setup…`, `full setup failed`,
    /// `full setup stopped`; `nil` otherwise.
    func fullSetupNote(at path: URL) -> String? {
        if runsFullSetup(at: path) { return "full setup…" }
        switch setupStatus(at: path) {
        case .fullSetupFailed(let failure): return failure.isRunning ? "full setup…" : "full setup failed"
        case .fullSetupStopped(let failure): return failure.isRunning ? "full setup…" : "full setup stopped"
        default: return nil
        }
    }

    /// Run full setup in a workspace row's menu, and Run again on the Full setup failed and Full setup
    /// stopped strips: runs the project's full setup in the workspace while its agent runs on.
    ///
    /// Nothing runs while ``fullSetupBlock(at:)`` gives a reason. Commands the user did not allow as they
    /// are now are asked about first ("Run this setup?"): Run runs the full setup, Skip nothing.
    package func runFullSetup(in path: URL) async {
        await reloadWorkspaceSettings()
        let key = PathKey.normalized(path)
        guard workspaces.contains(where: { PathKey.normalized($0.path) == key }), fullSetupBlock(at: path) == nil
        else { return }
        let settings = workspaceSettings()
        guard let command = settings.fullSetup else { return }
        if let commands = settings.approvable, !settings.runsWithoutAsking {
            let agent = workspace(at: path)?.lastAgent ?? .defaultAgent
            askApproval(
                command,
                commands: commands,
                origin: settings.origin,
                for: SetupWaiter(workspace: path, agent: agent, startsAgent: false, runs: .fullSetup)
            )
            return
        }
        guard markFullSetupRunning(at: path) else { return }
        await runFullSetup(in: path, asksApproval: true)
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
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let key = PathKey.normalized(path)
        guard let workspace = workspaces.first(where: { PathKey.normalized($0.path) == key }),
            let command = workspaceSettings().fullSetup
        else {
            // Nothing runs, so nothing may show as running there.
            stopShowingFullSetupRunning(at: path)
            return nil
        }
        runningFullSetups[key] = Self.firstCommand(of: command)
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = await services.worktrees.fullSetup(
            path,
            in: project.root,
            preferences: preferences,
            projects: groupProjectNames(at: path)
        )
        let duration = clock.now - start
        // Re-check after await: the workspace may have been deleted meanwhile, its state with it
        // (``forgetWorkspaceState(at:)``), and another made at its path.
        guard workspaces.contains(where: { $0 === workspace }) else { return nil }
        runningFullSetups[key] = nil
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
        if let run { services.workspaceRuns.record(run, as: .fullSetup, in: PathKey.normalized(path)) }
        if let failure = Self.failure(of: outcome) {
            let shown = SetupFailure(
                code: failure.code,
                date: Date(),
                output: failure.output,
                agent: workspace.lastAgent ?? .defaultAgent,
                agentRuns: true
            )
            let stopped = if case .cancelled = outcome { true } else { false }
            setSetupStatus(stopped ? .fullSetupStopped(shown) : .fullSetupFailed(shown), at: path)
            return
        }
        if case .needsApproval(let command, let commands, let origin) = outcome, asksApproval {
            let waiter = SetupWaiter(
                workspace: path,
                agent: workspace.lastAgent ?? .defaultAgent,
                startsAgent: false,
                runs: .fullSetup
            )
            askApproval(command, commands: commands, origin: origin, for: waiter)
        }
        // Passed, or did not run: an earlier failure's strip goes, one that ran again shows it no longer runs.
        switch setupStatus(at: path) {
        case .fullSetupFailed(var failure), .fullSetupStopped(var failure):
            if outcome?.succeeded == true {
                setSetupStatus(nil, at: path)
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
        let key = PathKey.normalized(path)
        guard workspaces.contains(where: { PathKey.normalized($0.path) == key }), fullSetupBlock(at: path) == nil,
            let command = workspaceSettings().fullSetup
        else { return false }
        runningFullSetups[key] = Self.firstCommand(of: command)
        switch setupStatus(at: path) {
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
        if runningFullSetups[key] != nil { runningFullSetups[key] = nil }
        switch setupStatus(at: path) {
        case .fullSetupFailed(var failure), .fullSetupStopped(var failure):
            failure.isRunning = false
            showFullSetupFailure(failure, at: path)
        default:
            break
        }
    }

    /// Puts `failure` back on the strip the workspace has, Full setup failed or Full setup stopped.
    private func showFullSetupFailure(_ failure: SetupFailure, at path: URL) {
        if case .fullSetupStopped = setupStatus(at: path) {
            setSetupStatus(.fullSetupStopped(failure), at: path)
        } else {
            setSetupStatus(.fullSetupFailed(failure), at: path)
        }
    }
}
