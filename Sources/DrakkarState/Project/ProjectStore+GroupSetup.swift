import DrakkarCore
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
            ?? .agent(workspace(at: folder)?.lastAgent ?? .claude, runs: true)
        // Unstructured: the setups must outlive the MCP request when they take longer than the answer may wait.
        let task = Task {
            var runs: [GroupSetupRun] = []
            for target in projects {
                guard !Task.isCancelled else {
                    let stopped = target.store.stopBeforeSetup(at: target.worktree)
                    runs.append(GroupSetupRun(project: target.name, run: stopped))
                    continue
                }
                let setup = target.store.setupAgain(in: target.worktree)
                let run = await withTaskCancellationHandler {
                    await setup.value
                } onCancel: {
                    setup.cancel()
                }
                runs.append(GroupSetupRun(project: target.name, run: run))
            }
            groupSetupTasks[key] = nil
            finishGroupSetup(at: folder, runs: runs, waiter: waiter)
            return runs
        }
        groupSetupTasks[key] = task
        return task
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

    /// Keeps how the setups of a workspace of several repositories ended, the failed ones or nothing, and
    /// shows it to `waiter`.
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
        let waits = runs.contains { $0.run?.result == .notApproved }
        let projects = state.failures.map(\.project) + runs.map(\.project)
        if !failures.isEmpty {
            groupSetups[key] = GroupSetupState(phase: .failed, projects: projects, failures: failures)
        } else if waits {
            groupSetups[key] = GroupSetupState(phase: .waitingForApproval, projects: projects, failures: [])
        } else {
            groupSetups[key] = nil
        }
        guard case .agent(let agent, let runs) = waiter, workspace(at: folder) != nil else { return }
        guard !failures.isEmpty else {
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
            let settings = store.workspaceSettings()
            guard settings.setup != nil, settings.runsWithoutAsking else { continue }
            // Its store learns of the new worktree from git: a setup runs only in a listed workspace.
            if store.workspace(at: member.worktree) == nil { await store.refreshGit() }
            targets.append(GroupSetupTarget(name: project.name, store: store, worktree: member.worktree))
        }
        return targets
    }
}
