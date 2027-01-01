import DrakkarModel
import Foundation

/// The agents of workspaces just made, which start in tabs of their own once the setup let them.
extension ProjectTabs: WorkspaceSetupsTabs {
    func openShell(inPlaceOfAgentIn path: URL) -> UUID? {
        // A child workspace's tabs open in the background, this one too.
        let child = creations.agentTasks[PathKey.normalized(path)] != nil
        return addTab(in: path, kind: .shell, start: nil, activating: !child).orderedPanes.first?.id
    }

    func device(behindAgentAt path: URL) -> String? { creations.agentTasks[PathKey.normalized(path)]?.device }

    func setDevice(_ device: String?, behindAgentAt path: URL) {
        let key = PathKey.normalized(path)
        guard creations.agentTasks[key] != nil else { return }
        creations.agentTasks[key]?.device = device
    }

    /// Opens the agent's tab in a workspace that was just made.
    ///
    /// A child workspace's agent starts with its task sent, in a tab named after the workspace that
    /// opens in the background.
    func startAgent(in workspace: URL, agent: AgentKind, inFront: Bool = true) {
        let key = PathKey.normalized(workspace)
        guard let created = model.workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        // A task kept for an earlier workspace at this path is not this one's.
        if agent.isAgent, let task = creations.agentTasks.removeValue(forKey: key), task.workspace === created {
            let tab = addTab(
                in: created.path,
                kind: agent,
                start: task.start,
                activating: false,
                model: task.model
            )
            tab.rename(task.title)
            return
        }
        addTab(in: created.path, kind: agent, start: agent.isAgent ? .new() : nil, activating: inFront)
    }

    /// Starts the agent in the shell pane that waited for it, or in a new tab.
    func startAgent(at path: URL, agent: AgentKind, replacing shellPaneID: UUID?, inFront: Bool) {
        if agent.isAgent, let pane = setups.shellPane(shellPaneID), let tab = model.tab(of: pane) {
            let task = creations.agentTasks.removeValue(forKey: PathKey.normalized(path))
            // A task kept for an earlier workspace at this path is not this one's.
            if let task, task.workspace === workspace(of: tab) {
                pane.kind = agent
                pane.launch.model = task.model
                programs.launch(pane, start: task.start)
            } else {
                programs.restart(pane)
            }
            if inFront { activate(tab) }
            workspace(of: tab).lastRan = agent
        } else {
            startAgent(in: path, agent: agent, inFront: inFront)
        }
    }
}
