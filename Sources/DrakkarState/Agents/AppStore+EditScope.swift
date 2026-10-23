import DrakkarCore
import Foundation

extension AppStore {
    /// Returns the folders the agent in the pane `agentID` may edit files in.
    ///
    /// An agent in a workspace, however the workspace was made and however the agent was started,
    /// edits only its workspace: the folders of every member of a linked workspace, and its subagents'
    /// copies. A retired tab keeps the folder it ran in, gone or not, so its agent cannot fall back on
    /// the main checkout.
    ///
    /// - Returns: The scope; `nil` for the main checkout's agent and a pane Drakkar does not know,
    ///   which edit anywhere.
    func editScope(ofAgent agentID: String) -> AgentEditScope? {
        guard let place = place(ofAgent: agentID) else { return nil }
        let project = place.project
        let folder = place.tab.workspacePath
        guard folder != project.main.path else { return nil }
        let workspace = project.workspace(at: folder)
        let linked = workspace.flatMap { link(of: $0)?.others(than: folder) } ?? []
        var extra =
            project.workspaceEnvironment(of: place.tab)[WorkspaceEnvironment.agentWorktrees].map {
                [URL(filePath: $0, directoryHint: .isDirectory)]
            } ?? []
        if let workspace {
            extra += project.agentWorktrees(of: workspace).map(\.path)
        }
        let folders = [folder] + linked.map(\.worktree)
        let others = project.workspaces.map(\.path).filter { !folders.contains($0) }
        return AgentEditScope(
            name: workspace.map(project.toolName(of:)) ?? folder.lastPathComponent,
            folders: folders,
            extraFolders: extra,
            readOnly: [project.main.path] + linked.map(\.projectRoot) + others
        )
    }
}
