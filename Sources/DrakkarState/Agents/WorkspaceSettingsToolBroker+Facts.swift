import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// Has this Mac's host answer `workspace_settings` or `workspace_setup_guide` for the agent of `agentID`, which
    /// works in `place`, with what only the window knows of the settings: the preferences and the last runs go to the
    /// host first, which reads them itself.
    func askHost(
        _ tool: String,
        _ arguments: [String: JSONValue],
        agentID: String,
        place: ProjectStore,
        app: any WorkspaceSettingsToolApp
    ) async -> MCPToolResult {
        var context = ToolContext.agent
        if tool == WorkspaceSettingsMCPTools.workspaceSettings {
            await app.services.preferences?.flush()
            for store in [place] + place.members { await store.services.workspaceRuns.saved() }
            // Re-check after await: the pane may have closed meanwhile, or moved to another workspace's tab.
            guard app.place(ofAgent: agentID)?.project === place else { return AgentWorkspaceBroker.noPane(agentID) }
            context = .pane(.settings(settingsFacts(of: place, app: app), rows: nil))
        }
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID, context: context) {
        case .success(let answer): return answer.result
        case .failure(let error): return .error(AppStore.hostToolFailure(tool, error, check: tool))
        }
    }

    /// What the window holds of the project `place` and of each project of its folder it has read: the machines and
    /// the workspaces it lists.
    func settingsFacts(of place: ProjectStore, app: any WorkspaceSettingsToolApp) -> SettingsToolFacts {
        let members = place.repository.projects.filter { !$0.isRoot }.compactMap { place.projectStore(at: $0.path) }
        var projects: [String: SettingsToolFacts.Project] = [:]
        for store in [place] + members {
            let root = store.project.root
            let machines = app.sharedFilesOfTools.machines(holding: store)
            projects[PathKey.normalized(root)] = SettingsToolFacts.Project(
                machines: machines.count > 1 ? machines.map(\.name) : [],
                workspaces: store.workspaces.map { workspace in
                    SettingsToolFacts.Workspace(
                        name: store.toolName(of: workspace),
                        path: PathKey.normalized(workspace.path)
                    )
                },
                worktrees: worktrees(of: root, in: place)
            )
        }
        return SettingsToolFacts(projects: projects)
    }

    /// The worktrees of the project at `root` in the workspaces of several repositories of the folder `folder`, by
    /// the workspace's name.
    private func worktrees(of root: URL, in folder: ProjectStore) -> [SettingsToolFacts.Workspace] {
        folder.groups.workspaceGroups.compactMap { group in
            guard let member = group.member(of: root) else { return nil }
            let folderKey = PathKey.normalized(group.folder)
            let name = folder.workspaces.first { PathKey.normalized($0.path) == folderKey }.map(folder.toolName(of:))
            return SettingsToolFacts.Workspace(name: name ?? group.name, path: PathKey.normalized(member.worktree))
        }
    }
}
