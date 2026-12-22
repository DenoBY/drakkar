import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

extension AgentRuns {
    /// Keeps this Mac's host told what only the window knows of the work of the workspaces its agents created: how
    /// far each is from its agent's start (`agent.childSetup`); again whenever what it reads changes.
    func tellWorkspaceWork() {
        tellChildSetups()
    }

    /// Tells the setups of the workspaces agents created, again whenever what they read changes.
    private func tellChildSetups() {
        let setups = withObservationTracking {
            childSetups()
        } onChange: { [weak self] in
            Task { @MainActor in self?.tellChildSetups() }
        }
        agentPlacements.tell(setups: setups)
    }

    /// The setup of each workspace an agent created in the open projects that is made ready or whose setup failed,
    /// by folder.
    func childSetups() -> [String: ChildSetupState] {
        var setups: [String: ChildSetupState] = [:]
        for project in appWindows.projects {
            // Named but not made yet: the host may list its folder before the window has it.
            if let folder = project.watch.worktreeLayout?.workspacesFolder(project: project.project.root) {
                for pending in project.creations.pending where pending.createdBy == .agent && !pending.name.isEmpty {
                    let path = folder.appending(path: pending.name, directoryHint: .isDirectory)
                    setups[path.path(percentEncoded: false)] = .preparing
                }
            }
            for workspace in project.workspaces where workspace.record.createdBy == .agent {
                guard let setup = project.childSetup(of: workspace) else { continue }
                setups[workspace.path.path(percentEncoded: false)] = setup
            }
        }
        return setups
    }
}

extension ProjectStore {
    /// How far `workspace`, which an agent created, is from its agent's start: made ready while it is created, its
    /// setup runs or waits for "Run this setup?", and until its agent's start reached the host, which then counts
    /// that agent instead; its setup failed; `nil` once its agent started, or with no agent to start.
    func childSetup(of workspace: WorkspaceModel) -> ChildSetupState? {
        if creations.agentStage(of: workspace) == .setupFailed {
            var output = ""
            if case .failed(let failure) = setups.status(at: workspace.path) {
                let runs = setups.group(at: workspace.path)?.failures ?? []
                output =
                    runs.isEmpty
                    ? WorkspaceToolFacts.lastLines(of: failure.output)
                    : WorkspaceToolFacts.setupFailures(runs.map { ($0.project, $0.run) })
            }
            return .failed(output: output)
        }
        let preparing =
            isBeingCreated(workspace)
            || setups.running[PathKey.normalized(workspace.path)] != nil
            || setups.waitsForApproval(workspace.path)
            || setups.group(at: workspace.path)?.phase == .running
        if preparing { return .preparing }
        // Its agent's start is on its way to the host: until the host has it, the workspace has no agent at work.
        let agents = tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind.isAgent }
        return agents.contains { $0.isStarting && $0.command == nil } ? .preparing : nil
    }
}
