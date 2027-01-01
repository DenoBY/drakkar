import DrakkarModel
import DrakkarProtocol
import Foundation

extension WorkspaceSetups {
    func told(of workspace: WorkspaceModel) -> WorkspaceSetup? {
        let path = workspace.path
        let panes = model.tabs(for: workspace).flatMap(\.orderedPanes)
        let isStarting = panes.contains { $0.kind.isAgent && $0.isStarting && $0.command == nil }
        let comes: WorkspaceSetup.AwaitedAgent? = isStarting || startsAgent(at: path) ? .comes : nil
        if waitsForApproval(path) { return WorkspaceSetup(.waitsForApproval, agent: comes) }
        if runsSetup(at: path) { return WorkspaceSetup(.running, agent: comes, actions: [.stop]) }
        switch status(at: path) {
        case .failed(let failure):
            return ended(
                failure,
                as: failure.code.map { .failed(status: $0) } ?? .couldNotStart(reason: ""),
                in: workspace
            )
        case .stopped(let failure):
            return ended(failure, as: .cancelled, in: workspace)
        case .skipped:
            return WorkspaceSetup(.skipped, agent: comes)
        case .sharedDatabase, .setupReady, .fullSetupFailed, .fullSetupStopped, nil:
            let results = lastSetups(of: workspace)
            guard !results.isEmpty else { return isStarting ? WorkspaceSetup(.preparing, agent: .comes) : nil }
            var last = Self.setup(endedWith: results, holdsAgent: false)
            last.agent = comes
            return last
        }
    }

    private func ended(
        _ failure: SetupFailure,
        as shown: WorkspaceCommandRun.Result,
        in workspace: WorkspaceModel
    ) -> WorkspaceSetup {
        let results = lastSetups(of: workspace).filter { failure.projects.isEmpty || failure.projects.contains($0.0) }
        let isHeld = !failure.agentRuns && failure.agent.isAgent
        var setup = Self.setup(endedWith: results, holdsAgent: isHeld)
        let isLogged = results.contains(where: \.result.holdsAgent)
        if !isLogged {
            setup = WorkspaceSetup(endedWith: shown, holdsAgent: isHeld)
            let reasons = [WorkspaceCommandRun.cutShort, WorkspaceCommandRun.deviceRemoved]
            if reasons.contains(failure.output) { setup.reason = failure.output }
        }
        setup.projects = failure.projects.isEmpty ? nil : failure.projects
        if !isHeld { setup.actions = [.runAgain] }
        return setup
    }

    private static func setup(
        endedWith results: [(project: String, result: WorkspaceCommandRun.Result)],
        holdsAgent: Bool
    ) -> WorkspaceSetup {
        let failures = results.filter(\.result.holdsAgent)
        guard failures.isEmpty else {
            var setup = WorkspaceSetup(failures: failures, holdsAgent: holdsAgent)
            if results.count == 1 { setup.projects = nil }
            return setup
        }
        let isSkipped = results.allSatisfy { $0.result == .notApproved }
        return WorkspaceSetup(isSkipped ? .skipped : .succeeded)
    }

    private func lastSetups(of workspace: WorkspaceModel) -> [(project: String, result: WorkspaceCommandRun.Result)] {
        let last = { (worktree: URL) in
            self.model.services.workspaceRuns.lastRuns(in: PathKey.normalized(worktree))?.setup?.result
        }
        guard let group = multiRepo.workspaceGroup(of: workspace) else {
            return last(workspace.path).map { [(self.model.project.name, $0)] } ?? []
        }
        return model.repository.projects.compactMap { project in
            guard !project.isRoot, let result = group.member(of: project.path).flatMap({ last($0.worktree) }) else {
                return nil
            }
            return (project.name, result)
        }
    }
}
