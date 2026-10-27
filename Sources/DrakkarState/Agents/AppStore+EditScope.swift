import DrakkarCore
import Foundation

extension AppStore {
    /// Returns the folders the agent in the pane `agentID` may edit files in.
    ///
    /// An agent in a workspace, however the workspace was made and however the agent was started,
    /// edits only its workspace: the folders of every member of a linked workspace or of a workspace of a
    /// folder of several, and its subagents' copies; the projects that workspace left out are read-only. A
    /// retired tab keeps the folder it ran in, gone or not, so its agent cannot fall back on the main
    /// checkout. An agent in a tab of an agent's copy edits that copy and what the agent of
    /// the workspace or main checkout it belongs to edits: the agent files there are links to it.
    ///
    /// - Returns: The scope; `nil` for the main checkout's agent and a pane Drakkar does not know,
    ///   which edit anywhere.
    func editScope(ofAgent agentID: String) -> AgentEditScope? {
        guard let place = place(ofAgent: agentID) else { return nil }
        let project = place.project
        let folder = place.tab.workspacePath
        let owner = project.copyOwner(of: folder)
        let home = owner ?? folder
        guard owner != nil || folder != project.main.path else { return nil }
        let workspace = project.workspace(at: home)
        let linked = workspace.flatMap { link(of: $0)?.others(than: home) } ?? []
        var extra =
            project.workspaceEnvironment(of: place.tab)[WorkspaceEnvironment.agentWorktrees].map {
                [URL(filePath: $0, directoryHint: .isDirectory)]
            } ?? []
        extra += (project.agentWorktrees[home] ?? []).map(\.path).filter { $0 != folder }
        let group = workspace.flatMap(project.workspaceGroup(of:))
        let members = group?.members.map(\.worktree) ?? []
        let folders = [folder] + (owner.map { [$0] } ?? []) + linked.map(\.worktree) + members
        let own = Set(folders.map(PathKey.normalized))
        // The projects' own workspaces too: a project of a folder of several is read by a store of its own.
        let listed = project.workspaces + project.members.flatMap(\.workspaces)
        let others = listed.map(\.path).filter { !own.contains(PathKey.normalized($0)) }
        let main = home == project.main.path ? [] : [project.main.path]
        let leftOut = group.map(project.projectsLeftOut(of:)) ?? []
        // A root that is a repository has a worktree of its own in the workspace; any other is linked to.
        let sharedRoot = group.flatMap { group in
            group.member(of: group.root) == nil
                ? SharedRoot(root: group.root, projects: project.repository.projects.filter { !$0.isRoot }.map(\.path))
                : nil
        }
        return AgentEditScope(
            name: workspace.map(project.toolName(of:)) ?? folder.lastPathComponent,
            folders: folders,
            extraFolders: extra,
            readOnly: main + linked.map(\.projectRoot) + leftOut + others,
            projectsLeftOut: leftOut,
            sharedRoot: sharedRoot
        )
    }
}
