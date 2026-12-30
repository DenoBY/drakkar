import DrakkarModel
import Foundation

extension WorkspaceSetups {
    func holdAgent(_ agent: AgentKind, of workspace: WorkspaceModel) async {
        if multiRepo.workspaceGroup(of: workspace) != nil {
            await holdAgentOfSeveral(agent, of: workspace)
            return
        }
        await settings.reload()
        // Re-check after await: the workspace may have gone, or its agent been started, meanwhile.
        guard stillHolds(workspace) else { return }
        let run = lastSetup(at: workspace.path)
        if let run, run.result.holdsAgent {
            showHeld(agent, of: workspace, by: run)
            return
        }
        let isUnanswered = run == nil || run?.result == .notApproved
        if isUnanswered, let setup = settings.snapshot().start(.setup), let commands = setup.approvable,
            setupGate(for: setup) == .waits
        {
            let waiter = SetupWaiter(workspace: workspace.path, agent: agent)
            askApproval(setup.text, commands: commands, origin: setup.origin, for: waiter)
            return
        }
        showHeld(agent, of: workspace, by: Self.cutShort)
    }

    private func holdAgentOfSeveral(_ agent: AgentKind, of workspace: WorkspaceModel) async {
        guard let group = multiRepo.workspaceGroup(of: workspace) else { return }
        let projects = groupSetupProjects(of: group)
        for project in projects { await project.setups.settings.reload() }
        // Re-check after await: the workspace may have gone, or its agent been started, meanwhile.
        guard stillHolds(workspace) else { return }
        let withSetup = projects.filter { $0.setups.settings.snapshot().start(.setup) != nil }
        let runs = withSetup.map { project in
            let worktree = group.member(of: project.project.path)?.worktree
            return GroupSetupRun(project: project.project.name, run: worktree.flatMap(lastSetup(at:)))
        }
        let names = runs.map(\.project)
        let key = PathKey.normalized(workspace.path)
        let unanswered = runs.filter { $0.run == nil || $0.run?.result == .notApproved }.map(\.project)
        if !runs.contains(where: { $0.run?.result.holdsAgent == true }),
            askGroupSetup(at: workspace.path, about: unanswered, runs: unanswered, agent: agent, agentRuns: false)
        {
            groups[key] = GroupSetupState(phase: .waitingForApproval, projects: names, failures: [])
            return
        }
        let failures = runs.map { GroupSetupRun(project: $0.project, run: $0.run ?? Self.cutShort) }
            .filter { $0.run?.result.holdsAgent == true }
        if !failures.isEmpty { groups[key] = GroupSetupState(phase: .failed, projects: names, failures: failures) }
        let stopped = failures.allSatisfy { $0.run?.result == .cancelled }
        let shown = failures.first { $0.run?.result != .cancelled }?.run ?? Self.cutShort
        showHeld(agent, of: workspace, by: shown, projects: failures.map(\.project), stopped: stopped)
    }

    private func stillHolds(_ workspace: WorkspaceModel) -> Bool {
        model.workspaces.contains { $0 === workspace } && status(at: workspace.path) == nil
            && !waitsForApproval(workspace.path) && !runsCommand(at: workspace.path)
            && !model.tabs(for: workspace).flatMap(\.orderedPanes).contains(where: \.kind.isAgent)
    }

    private func lastSetup(at worktree: URL) -> WorkspaceCommandRun? {
        model.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.setup
    }

    private func showHeld(
        _ agent: AgentKind,
        of workspace: WorkspaceModel,
        by run: WorkspaceCommandRun,
        projects: [String] = [],
        stopped: Bool? = nil
    ) {
        let shell = model.tabs(for: workspace).flatMap(\.orderedPanes).first { $0.kind == .shell }
        let code: Int32? = if case .failed(let status) = run.result { status } else { nil }
        let failure = SetupFailure(
            code: code,
            date: run.started.addingTimeInterval(run.duration ?? 0),
            output: run.failureText,
            agent: agent,
            agentRuns: false,
            shellPaneID: shell?.id ?? agentTabs?.openShell(inPlaceOfAgentIn: workspace.path),
            projects: projects
        )
        setStatus(stopped ?? (run.result == .cancelled) ? .stopped(failure) : .failed(failure), at: workspace.path)
    }

    private static var cutShort: WorkspaceCommandRun {
        WorkspaceCommandRun(
            command: "",
            started: Date(),
            duration: nil,
            result: .cancelled,
            output: WorkspaceCommandRun.cutShort
        )
    }
}
