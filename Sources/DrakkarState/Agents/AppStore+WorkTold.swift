import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

extension AppStore {
    /// Keeps this Mac's host told what only the window knows of the work of the workspaces its agents created: how
    /// far each is from its agent's start (`agent.childSetup`), and the Always rules of each open project's flow its
    /// agents' sessions start with (`agent.flowRules`); again whenever what they read changes.
    func tellWorkspaceWork() {
        tellChildSetups()
        tellFlowRules()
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

    /// Tells the Always rules of the open projects' flows, again whenever the flows or the projects change.
    private func tellFlowRules() {
        let rules = withObservationTracking {
            flowRules()
        } onChange: { [weak self] in
            Task { @MainActor in self?.tellFlowRules() }
        }
        agentPlacements.tell(rules: rules)
    }

    /// The setup of each workspace an agent created in the open projects that is made ready or whose setup failed,
    /// by folder.
    func childSetups() -> [String: ChildSetupState] {
        var setups: [String: ChildSetupState] = [:]
        for project in projects {
            // Named but not made yet: the host may list its folder before the window has it.
            if let folder = project.worktreeLayout?.workspacesFolder(project: project.project.root) {
                for pending in project.creatingWorkspaces where pending.createdBy == .agent && !pending.name.isEmpty {
                    let path = folder.appending(path: pending.name, directoryHint: .isDirectory)
                    setups[path.path(percentEncoded: false)] = .preparing
                }
            }
            for workspace in project.workspaces where workspace.createdBy == .agent {
                guard let setup = project.childSetup(of: workspace) else { continue }
                setups[workspace.path.path(percentEncoded: false)] = setup
            }
        }
        return setups
    }

    /// The Always rules of the flow of each open project for the sessions of each agent, `nil` for none.
    func flowRules() -> [AgentPlacements.RulesKey: String?] {
        var rules: [AgentPlacements.RulesKey: String?] = [:]
        for project in projects {
            let root = project.project.root
            for adapter in services.adapters.all {
                let key = AgentPlacements.RulesKey(project: root.path(percentEncoded: false), agent: adapter.kind)
                rules[key] = .some(flows.rulesContext(forProject: root, limit: adapter.flowDialect.rulesLimit))
            }
        }
        return rules
    }
}

extension ProjectStore {
    /// How far `workspace`, which an agent created, is from its agent's start: made ready while it is created, its
    /// setup runs or waits for "Run this setup?", and until its agent's start reached the host, which then counts
    /// that agent instead; its setup failed; `nil` once its agent started, or with no agent to start.
    func childSetup(of workspace: WorkspaceModel) -> ChildSetupState? {
        if agentStage(of: workspace) == .setupFailed {
            var output = ""
            if case .failed(let failure) = setupStatus(at: workspace.path) {
                output = AgentWorkspaceBroker.lastLines(of: failure.output)
            }
            return .failed(output: output)
        }
        let preparing =
            isBeingCreated(workspace)
            || runningSetups[PathKey.normalized(workspace.path)] != nil
            || waitsForApproval(workspace.path)
            || groupSetup(at: workspace.path)?.phase == .running
        if preparing { return .preparing }
        // Its agent's start is on its way to the host: until the host has it, the workspace has no agent at work.
        let agents = tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind.isAgent }
        return agents.contains { $0.isStarting && $0.command == nil } ? .preparing : nil
    }
}
