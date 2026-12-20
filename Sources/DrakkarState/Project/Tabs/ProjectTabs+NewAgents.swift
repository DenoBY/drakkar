import DrakkarModel
import Foundation

/// The agents of workspaces just made, which start in tabs of their own once the setup let them.
extension ProjectStore {
    /// Opens the agent's tab in a workspace that was just made.
    ///
    /// A child workspace's agent starts with its task sent, in a tab named after the workspace that
    /// opens in the background.
    func startAgent(in workspace: URL, agent: AgentKind) {
        let key = PathKey.normalized(workspace)
        guard let created = workspaces.first(where: { PathKey.normalized($0.path) == key }) else { return }
        // A task kept for an earlier workspace at this path is not this one's.
        if agent.isAgent, let task = creations.agentTasks.removeValue(forKey: key), task.workspace === created {
            let tab = addTab(in: created.path, kind: agent, start: task.start, activating: false)
            tab.rename(task.title)
            return
        }
        addTab(in: created.path, kind: agent, start: agent.isAgent ? .new(sessionID: UUID()) : nil)
    }

    /// Starts the agent in the shell pane that waited for it, or in a new tab.
    func startAgent(at path: URL, agent: AgentKind, replacing shellPaneID: UUID?) {
        if agent.isAgent, let pane = setups.shellPane(shellPaneID), let tab = tab(of: pane) {
            let task = creations.agentTasks.removeValue(forKey: PathKey.normalized(path))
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
}
