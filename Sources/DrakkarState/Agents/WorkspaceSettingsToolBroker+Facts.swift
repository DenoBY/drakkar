import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// Has this Mac's host answer `workspace_settings` or `workspace_setup_guide` for the agent of `agentID`, which
    /// works in `place`, with what only the window knows of the settings.
    func askHost(_ tool: String, _ arguments: [String: JSONValue], agentID: String, place: ProjectStore, app: AppStore)
        async -> MCPToolResult
    {
        let facts = tool == WorkspaceSettingsMCPTools.workspaceSettings ? settingsFacts(of: place, app: app) : nil
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID, settings: facts) {
        case .success(let answer): return answer.result
        case .failure(let error): return .error(AppStore.hostToolFailure(tool, error, check: tool))
        }
    }

    /// What the window holds of the project `place` and of each project of its folder it has read: preferences,
    /// machines, the workspaces it lists with their last runs and what runs in each now.
    private func settingsFacts(of place: ProjectStore, app: AppStore) -> SettingsToolFacts {
        let members = place.repository.projects.filter { !$0.isRoot }.compactMap { place.projectStore(at: $0.path) }
        var projects: [String: SettingsToolFacts.Project] = [:]
        for store in [place] + members {
            let root = store.project.root
            let machines = app.sharedFiles.machines(holding: store)
            let runs = store.services.workspaceRuns
            projects[PathKey.normalized(root)] = SettingsToolFacts.Project(
                preferences: app.preferences(for: root),
                machines: machines.count > 1 ? machines.map(\.name) : [],
                workspaces: store.workspaces.map { workspace in
                    let now: SettingsToolFacts.Running? =
                        if store.runsFullSetup(at: workspace.path) {
                            .fullSetup
                        } else if store.runsCommand(at: workspace.path) {
                            .command
                        } else {
                            nil
                        }
                    return SettingsToolFacts.Workspace(
                        name: store.toolName(of: workspace),
                        runs: runs.lastRuns(in: PathKey.normalized(workspace.path)),
                        now: now
                    )
                },
                worktrees: worktrees(of: root, store: store, in: place),
                removed: runs.lastRemoved(in: PathKey.normalized(root))
            )
        }
        return SettingsToolFacts(projects: projects)
    }

    /// The worktrees of the project at `root` in the workspaces of several repositories of the folder `folder`, by
    /// the workspace's name.
    private func worktrees(of root: URL, store: ProjectStore, in folder: ProjectStore)
        -> [SettingsToolFacts.Workspace]
    {
        folder.workspaceGroups.compactMap { group in
            guard let member = group.member(of: root) else { return nil }
            let folderKey = PathKey.normalized(group.folder)
            let name = folder.workspaces.first { PathKey.normalized($0.path) == folderKey }.map(folder.toolName(of:))
            return SettingsToolFacts.Workspace(
                name: name ?? group.name,
                runs: store.services.workspaceRuns.lastRuns(in: PathKey.normalized(member.worktree)),
                now: store.runsCommand(at: member.worktree) ? .command : nil
            )
        }
    }

    /// One setup run for the agent, as ``facts(of:)`` gives it; a stopped setup says who stopped it.
    static func facts(ofSetup run: WorkspaceCommandRun) -> [String: JSONValue] {
        WorkspaceSettingsWords.setupRun(run)
    }

    /// One run for the agent: command, outcome, exit status, start, duration and the end of the output.
    static func facts(of run: WorkspaceCommandRun) -> [String: JSONValue] {
        WorkspaceSettingsWords.run(run)
    }

    /// Whether the commands run, as the tools' words name it.
    static func commands(of settings: WorkspaceSettingsSnapshot) -> WorkspaceSettingsWords.Commands {
        WorkspaceSettingsWords.Commands(
            hasCommands: settings.setup != nil || settings.fullSetup != nil || settings.teardown != nil,
            isTheUsers: settings.approvable == nil,
            waitsForNewText: settings.waitsForNewText,
            isSkipped: settings.isSkipped,
            isApproved: settings.isApproved,
            changedScripts: settings.changedScripts
        )
    }
}
