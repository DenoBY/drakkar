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
        guard folder != model.main.path else {
            return WorkspaceEnvironment.variables(ofAgentIn: nil, layout: watch.worktreeLayout)
        }
        guard let workspace = model.workspaces.first(where: { $0.path == folder }), workspace.isWorkspace else {
            return [:]
        }
        let group = groups.workspaceGroup(of: workspace).map { group in
            WorkspaceEnvironment.Place.Group(
                root: model.project.root,
                projects: groups.groupProjectNames(at: group.folder)
            )
        }
        return WorkspaceEnvironment.variables(
            ofAgentIn: WorkspaceEnvironment.Place(folder: workspace.path, ports: workspace.record.ports, group: group),
            layout: watch.worktreeLayout
        )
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
        group.leftOut(of: model.repository.projects.filter { !$0.isRoot }.map(\.path))
    }
}
