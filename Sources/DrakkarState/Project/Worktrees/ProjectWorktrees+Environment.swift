import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectWorktrees {
    // MARK: - Environment

    /// The variables a pane in `tab` gets on top of the inherited ones.
    ///
    /// In a workspace, its name, its `ws-N` number and its block of ports, which keep databases and
    /// servers of workspaces apart; in the folder of a workspace of several repositories, also its folder,
    /// its projects and where its block starts. In a workspace and the main checkout, also where the
    /// `worktree-create` hook puts its subagents' copies; in an agent's copy, only that, as its workspace has it.
    func workspaceEnvironment(of tab: TabModel) -> [String: String] {
        guard let owner = copyOwner(of: tab.workspacePath) else { return environment(at: tab.workspacePath) }
        return environment(at: owner).filter { $0.key == WorkspaceEnvironment.agentWorktrees }
    }

    /// The main checkout or workspace the agent's copy at `folder` is shown under; `nil` for a folder
    /// that is no agent's copy.
    func copyOwner(of folder: URL) -> URL? {
        let key = PathKey.normalized(folder)
        return model.agentWorktrees.first { $0.value.contains { PathKey.normalized($0.path) == key } }?.key
    }

    private func environment(at folder: URL) -> [String: String] {
        var own: [String: String] = [:]
        let agentsName: String?
        if folder == model.main.path {
            agentsName = WorktreeLocation.mainAgentsName
        } else if let workspace = model.workspaces.first(where: { $0.path == folder }) {
            guard workspace.isWorkspace else { return [:] }
            own = WorkspaceEnvironment.variables(for: workspace.path)
            own.merge(WorkspaceEnvironment.variables(ports: workspace.record.ports)) { _, port in port }
            if let group = groups.workspaceGroup(of: workspace) {
                own[WorkspaceEnvironment.group] = WorkspaceEnvironment.path(of: group.folder)
                own[WorkspaceEnvironment.groupProject] = WorkspaceEnvironment.path(of: model.project.root)
                own.merge(WorkspaceEnvironment.variables(groupPorts: workspace.record.ports)) { _, port in port }
                let projects = groups.groupProjectNames(at: group.folder)
                own.merge(WorkspaceEnvironment.variables(projects: projects)) { _, names in names }
            }
            agentsName = own[WorkspaceEnvironment.workspace]
        } else {
            return [:]
        }
        if let agentsName, let folder = agentWorktreesFolder(workspace: agentsName) {
            own[WorkspaceEnvironment.agentWorktrees] = WorkspaceEnvironment.path(of: folder)
        }
        return own
    }

    /// The folder the subagents' copies of the workspace `name` go to; `nil` while workspaces live
    /// inside the repository, where the hook leaves them in the agent's own place.
    func agentWorktreesFolder(workspace name: String) -> URL? {
        guard let layout = watch.worktreeLayout, let root = layout.root else { return nil }
        return WorktreeLocation.agentsPath(root: root, key: layout.repoKey, workspace: name)
    }

    // MARK: - Ports

    /// Gives the workspaces made before ports a block each, in their markers, and shows it.
    ///
    /// Each workspace is asked once per run: one that gets no block, such as without a marker, is not
    /// asked again on every refresh.
    func assignMissingPorts() async {
        guard let layout = watch.worktreeLayout else { return }
        let missing = model.workspaces.filter { workspace in
            workspace.isWorkspace && workspace.availability == .present && workspace.record.ports == nil
                && !watch.portsAsked.contains(PathKey.normalized(workspace.path))
        }
        guard !missing.isEmpty else { return }
        watch.portsAsked.formUnion(missing.map { PathKey.normalized($0.path) })
        let given = await services.worktrees.assignPorts(
            to: missing.map(\.path),
            in: model.project.root,
            layout: layout
        )
        // The list may have changed meanwhile: only workspaces still listed take their block.
        for (path, block) in given {
            model.workspaces.first { PathKey.normalized($0.path) == PathKey.normalized(path) }?.record
                .update(ports: block)
        }
    }

    /// The folders the agent in `tab` reads beside its own, which it gets at every start: the
    /// projects a workspace of a folder of several left out, read in place.
    func additionalDirectories(of tab: TabModel) -> [URL] {
        guard let workspace = model.workspaces.first(where: { $0.path == tab.workspacePath }),
            let group = groups.workspaceGroup(of: workspace)
        else { return [] }
        return projectsLeftOut(of: group)
    }

    /// The main checkouts of this folder's projects that `group` does not have: its agent reads them in
    /// place and edits none of them.
    private func projectsLeftOut(of group: WorkspaceGroup) -> [URL] {
        model.repository.projects.filter { !$0.isRoot && group.member(of: $0.path) == nil }.map(\.path)
    }
}
