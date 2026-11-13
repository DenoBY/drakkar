import DrakkarModel
import DrakkarServices
import Foundation

/// How the setup of the projects of a workspace of several repositories goes, as the folder's store keeps it
/// by the workspace's folder (``ProjectStore/groupSetup(at:)``).
package struct GroupSetupState: Sendable, Hashable {
    package enum Phase: Sendable, Hashable {
        /// A project's setup runs, or waits for its turn.
        case running
        /// A project's setup waits for the user's answer to "Run this setup?".
        case waitingForApproval
        /// Every setup ended, and at least one of them failed or was stopped.
        case failed
    }

    package var phase: Phase
    /// The projects whose setup runs, waits or ran, in the folder's order.
    package var projects: [String]
    /// The projects whose setup failed or was stopped, in the folder's order.
    package var failures: [GroupSetupRun]
}

/// One project's setup in a workspace of several repositories.
package struct GroupSetupRun: Sendable, Hashable {
    /// The project's name, its folder's name.
    package var project: String
    /// Its run as the workspace run log keeps it; `nil` when it did not run, as when its worktree went.
    package var run: WorkspaceCommandRun?
}

/// A project of a workspace of several repositories whose setup the folder runs: its store and its worktree.
struct GroupSetupTarget {
    /// The project's name, its folder's name.
    let name: String
    /// The store that reads the project's git and keeps its settings.
    let store: ProjectStore
    let worktree: URL
}

/// Who waits for the setups of the projects of a workspace of several repositories.
enum GroupSetupWaiter {
    /// The workspace's agent: once every setup passed it starts, unless it `runs` already; a failed one shows
    /// the Setup failed strip, which holds the agent that does not run yet.
    case agent(AgentKind, runs: Bool)
    /// Nobody: a trial's runs only answer `try_workspace_setup`.
    case nobody
}

extension ProjectStore {
    /// How the setup of the projects of the workspace of several repositories at `folder` goes; `nil` when
    /// none runs, waits or failed.
    package func groupSetup(at folder: URL) -> GroupSetupState? {
        groupSetups[PathKey.normalized(folder)]
    }

    /// Runs the setup of `projects` of the workspace of several repositories at `folder`, one after another
    /// in the order given, each in its own folder by its own store, as Run again does there.
    ///
    /// Each project and the workspace count as running their setup (``runsCommand(at:)``) as soon as this
    /// returns, so a second run, a strip's button or a Delete checked after it refuses. A setup that fails
    /// does not stop the next one: a project may not need the one before. Once all ended, the workspace's
    /// ``groupSetup(at:)`` names those that failed, the ones that failed before and did not run now
    /// included, or is gone when none did; the workspace's Setup failed strip names them too, or goes and
    /// starts the agent it held. Stop setup (``stopSetup(at:)``) stops the running project's setup and
    /// ends those still to run as stopped too, without running them: the strip shows Setup stopped.
    ///
    /// - Parameters:
    ///   - folder: The workspace's folder.
    ///   - projects: The projects to run, in the folder's order.
    ///   - waiter: The agent that waits for the setups; `nil` for the one the workspace's strip holds, else
    ///     its agent, running already.
    /// - Returns: The task whose value is each project's run, in the order given; `nil` when one of them or
    ///   the workspace may not start a setup now, and then nothing runs.
    func runGroupSetup(
        at folder: URL,
        projects: [GroupSetupTarget],
        waiter: GroupSetupWaiter? = nil
    ) -> Task<[GroupSetupRun], Never>? {
        let key = PathKey.normalized(folder)
        guard groupSetups[key]?.phase != .running, !removingWorktrees.contains(key) else { return nil }
        var marked: [GroupSetupTarget] = []
        for target in projects {
            guard target.store.markSetupRunning(at: target.worktree) else {
                for done in marked { done.store.runningSetups[PathKey.normalized(done.worktree)] = nil }
                return nil
            }
            marked.append(target)
        }
        let names = Set(projects.map(\.name))
        // The projects that failed before and do not run now still fail.
        let carried = groupSetups[key].map { $0.phase == .failed ? $0.failures : [] } ?? []
        groupSetups[key] = GroupSetupState(
            phase: .running,
            projects: projects.map(\.name),
            failures: carried.filter { !names.contains($0.project) }
        )
        let failure = currentFailure(at: folder)
        if let failure { markRunningAgain(failure, at: folder) }
        let waiter =
            waiter ?? failure.map { .agent($0.agent, runs: $0.agentRuns) }
            ?? .agent(workspace(at: folder)?.lastAgent ?? .defaultAgent, runs: true)
        // Unstructured: the setups must outlive the MCP request when they take longer than the answer may wait.
        let task = Task {
            var runs: [GroupSetupRun] = []
            for target in projects {
                guard !Task.isCancelled else {
                    let stopped = target.store.stopBeforeSetup(at: target.worktree)
                    runs.append(GroupSetupRun(project: target.name, run: stopped))
                    continue
                }
                // The folder asks "Run this setup?" for its projects (``finishGroupSetup(at:runs:waiter:)``).
                let setup = target.store.setupAgain(in: target.worktree, asksApproval: false)
                let run = await withTaskCancellationHandler {
                    await setup.value
                } onCancel: {
                    setup.cancel()
                }
                // Refused for files changed since they were read: the question shows them as they are now.
                if run?.result == .notApproved { await target.store.reloadWorkspaceSettings() }
                runs.append(GroupSetupRun(project: target.name, run: run))
            }
            groupSetupTasks[key] = nil
            finishGroupSetup(at: folder, runs: runs, waiter: waiter)
            return runs
        }
        groupSetupTasks[key] = task
        return task
    }

    /// Runs the full setup of `projects` of the workspace of several repositories at `folder`, one after
    /// another in the order given, each by its own store as Run full setup does there, while the agent runs on.
    ///
    /// Each project and the workspace count as running it as soon as this returns: the folder's row reads
    /// `full setup…` and offers Stop full setup (``stopSetup(at:)``), which stops the running project's and
    /// runs none after it; a Delete refuses meanwhile. Should the scripts of `.drakkar/workspace/` of a project change
    /// before its turn, its full setup does not run and nothing is asked.
    ///
    /// - Returns: The task whose value is each project's run, in the order given; `nil` when one of them or
    ///   the workspace may not start a full setup now, and then nothing runs.
    func runGroupFullSetup(at folder: URL, projects: [GroupSetupTarget]) -> Task<[GroupSetupRun], Never>? {
        let key = PathKey.normalized(folder)
        guard groupSetups[key]?.phase != .running, groupSetupTasks[key] == nil, runningFullSetups[key] == nil,
            runningSetups[key] == nil, !removingWorktrees.contains(key)
        else { return nil }
        var marked: [GroupSetupTarget] = []
        for target in projects {
            guard target.store.markFullSetupRunning(at: target.worktree) else {
                for done in marked { done.store.stopShowingFullSetupRunning(at: done.worktree) }
                return nil
            }
            marked.append(target)
        }
        runningFullSetups[key] = Self.firstCommand(of: projects.first?.store.workspaceSettings().fullSetup)
        // Unstructured: the full setups must outlive the MCP request when they take longer than the answer may wait.
        let task = Task {
            var runs: [GroupSetupRun] = []
            for target in projects {
                guard !Task.isCancelled else {
                    let stopped = target.store.stopBeforeFullSetup(at: target.worktree)
                    runs.append(GroupSetupRun(project: target.name, run: stopped))
                    continue
                }
                if runningFullSetups[key] != nil {
                    runningFullSetups[key] = Self.firstCommand(of: target.store.workspaceSettings().fullSetup)
                }
                let run = await target.store.runFullSetup(in: target.worktree, asksApproval: false)
                runs.append(GroupSetupRun(project: target.name, run: run))
            }
            groupSetupTasks[key] = nil
            if runningFullSetups[key] != nil { runningFullSetups[key] = nil }
            return runs
        }
        groupSetupTasks[key] = task
        return task
    }

    /// Ends the full setup of a project of a workspace of several repositories that a Stop full setup reached
    /// before it ran: the workspace no longer counts as running it, and its last full setup run is a stopped one.
    private func stopBeforeFullSetup(at worktree: URL) -> WorkspaceCommandRun {
        stopShowingFullSetupRunning(at: worktree)
        let run = WorkspaceCommandRun(
            command: workspaceSettings().fullSetup ?? "",
            started: Date(),
            duration: nil,
            result: .cancelled,
            output: ""
        )
        services.workspaceRuns.record(run, as: .fullSetup, in: PathKey.normalized(worktree))
        return run
    }

    /// Ends the setup of a project of a workspace of several repositories that a Stop setup reached before it
    /// ran: the workspace no longer counts as running it, and its last setup run is a stopped one, so the
    /// strip's Run again and the agent's instructions name the project.
    private func stopBeforeSetup(at worktree: URL) -> WorkspaceCommandRun {
        let key = PathKey.normalized(worktree)
        runningSetups[key] = nil
        let run = WorkspaceCommandRun(
            command: workspaceSettings().setup ?? "",
            started: Date(),
            duration: nil,
            result: .cancelled,
            output: ""
        )
        services.workspaceRuns.record(run, as: .setup, in: key)
        return run
    }

    /// Ends the setups of `targets`, none of which ran, as setups that could not start.
    ///
    /// A project's store refuses a worktree it does not list (``markSetupRunning(at:)``). They fail as any setup does,
    /// on the strip and in each project's run log, which a trial answers from.
    func failGroupSetupStart(of targets: [GroupSetupTarget], at folder: URL, waiter: GroupSetupWaiter) {
        let key = PathKey.normalized(folder)
        let runs = targets.map { target in
            let reason =
                target.store.workspace(at: target.worktree) == nil
                ? "Drakkar did not find this worktree among \(target.name)'s workspaces, so its setup did not start."
                : "Its setup did not start: one of this workspace's projects was not ready for it in Drakkar."
            let run = WorkspaceCommandRun(
                command: target.store.workspaceSettings().setup ?? "",
                started: Date(),
                duration: nil,
                result: .couldNotStart(reason: reason + " Run again tries again."),
                output: ""
            )
            target.store.services.workspaceRuns.record(run, as: .setup, in: PathKey.normalized(target.worktree))
            return GroupSetupRun(project: target.name, run: run)
        }
        let names = Set(targets.map(\.name))
        let carried = groupSetups[key].map { $0.phase == .failed ? $0.failures : [] } ?? []
        groupSetups[key] = GroupSetupState(
            phase: .running,
            projects: targets.map(\.name),
            failures: carried.filter { !names.contains($0.project) }
        )
        finishGroupSetup(at: folder, runs: runs, waiter: waiter)
    }

    /// Keeps how the setups of a workspace of several repositories ended, the failed ones or nothing, and
    /// shows it to `waiter`.
    ///
    /// Projects whose commands turned out to need approval are asked about in one "Run this setup?" of the
    /// folder (``askGroupSetup(at:about:runs:agent:agentRuns:)``), and the agent waits for the answer as for
    /// a new workspace's.
    private func finishGroupSetup(at folder: URL, runs: [GroupSetupRun], waiter: GroupSetupWaiter) {
        let key = PathKey.normalized(folder)
        // A workspace deleted meanwhile keeps nothing.
        guard let state = groupSetups[key] else { return }
        let failed = runs.filter { entry in
            guard let run = entry.run else { return false }
            return !run.succeeded && run.result != .notApproved
        }
        let order = repository.projects.map(\.name)
        let failures = (state.failures + failed).sorted {
            (order.firstIndex(of: $0.project) ?? order.count) < (order.firstIndex(of: $1.project) ?? order.count)
        }
        let asked = askForNotApproved(in: runs, at: folder, waiter: waiter)
        let projects = state.failures.map(\.project) + runs.map(\.project)
        if !failures.isEmpty {
            groupSetups[key] = GroupSetupState(phase: .failed, projects: projects, failures: failures)
        } else if asked {
            groupSetups[key] = GroupSetupState(phase: .waitingForApproval, projects: projects, failures: [])
        } else {
            groupSetups[key] = nil
        }
        guard case .agent(let agent, let runs) = waiter, workspace(at: folder) != nil else { return }
        guard !failures.isEmpty else {
            // The agent waits for the answer; a strip that held it stays until the setups the answer runs end.
            guard !asked else { return }
            let held = currentFailure(at: folder)
            if held != nil { setSetupStatus(nil, at: folder) }
            if !runs { startAgent(at: folder, agent: agent, replacing: held?.shellPaneID) }
            return
        }
        let codes = failures.map { entry -> Int32? in
            if case .failed(let status) = entry.run?.result { status } else { nil }
        }
        failSetup(
            code: Set(codes).count == 1 ? codes[0] : nil,
            output: Self.output(of: failures),
            in: folder,
            agent: agent,
            agentRuns: runs,
            stopped: failures.allSatisfy { $0.run?.result == .cancelled },
            projects: failures.map(\.project)
        )
    }

    /// Asks the folder's "Run this setup?" for the projects of `runs` whose commands turned out to need approval.
    ///
    /// The answer runs them. A trial asks nothing: it runs only what the user allowed.
    ///
    /// - Returns: True when a question waits for the answer.
    private func askForNotApproved(in runs: [GroupSetupRun], at folder: URL, waiter: GroupSetupWaiter) -> Bool {
        let notApproved = runs.filter { $0.run?.result == .notApproved }.map(\.project)
        guard case .agent(let agent, let agentRuns) = waiter, !notApproved.isEmpty else { return false }
        return askGroupSetup(at: folder, about: notApproved, runs: notApproved, agent: agent, agentRuns: agentRuns)
    }

    /// What Show output of the Setup failed strip of a workspace of several repositories shows: the end of
    /// each failed project's output, under its name when there are several.
    static func output(of failures: [GroupSetupRun]) -> String {
        let outputs = failures.map { entry in (entry.project, entry.run.map(failureText(of:)) ?? "") }
        guard outputs.count > 1 else { return outputs.first?.1 ?? "" }
        return outputs.map { "\($0.0):\n\($0.1)" }.joined(separator: "\n\n")
    }

    /// The end of what a failed setup printed, or why it did not run when it printed nothing.
    static func failureText(of run: WorkspaceCommandRun) -> String {
        guard run.output.isEmpty else { return run.output }
        switch run.result {
        case .couldNotStart(let reason): return reason
        case .keptChanges(let file):
            return "\(file) was changed in this workspace and is not committed; setup does not run over it."
        case .succeeded, .failed, .cancelled, .notApproved: return ""
        }
    }

    /// The projects of `group` whose setup may run now, with their stores and worktrees, in the folder's
    /// order: those with a setup the user allowed, only those named in `names` when given; the root's own
    /// left out, its setup is its window's.
    func groupSetupTargets(of group: WorkspaceGroup, only names: Set<String>? = nil) async -> [GroupSetupTarget] {
        var targets: [GroupSetupTarget] = []
        for project in repository.projects where !project.isRoot && names?.contains(project.name) != false {
            guard let member = group.member(of: project.path), let store = projectStore(at: project.path) else {
                continue
            }
            await store.reloadWorkspaceSettings()
            let settings = store.workspaceSettings()
            // Allowed as they are now, an agent's still waiting for Allow on the sheet too once "Run this setup?"
            // ran them: the run approves exactly these, as a workspace of one runs them after its question.
            guard settings.setup != nil, settings.isApproved, !settings.isSkipped else { continue }
            // Its store learns of the new worktree from git: a setup runs only in a listed workspace. A refresh
            // that met a newer change of its list leaves the list as it was, so a second one reads it again;
            // one still not listed is refused by ``runGroupSetup(at:projects:waiter:)``, which the caller fails.
            for _ in 0..<2 where store.workspace(at: member.worktree) == nil { await store.refreshGit() }
            targets.append(GroupSetupTarget(name: project.name, store: store, worktree: member.worktree))
        }
        return targets
    }
}
