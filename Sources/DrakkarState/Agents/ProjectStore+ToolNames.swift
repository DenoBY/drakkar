import DrakkarCore
import Foundation

extension ProjectStore {
    /// The name the main checkout goes by in Drakkar's tools.
    static let mainToolName = "main"

    /// The name Drakkar's tools give `workspace`, the only one they take for it.
    ///
    /// `main` for the main checkout; else the name the sidebar shows, the branch without its type such as
    /// `login-form`, or the shared `ws-N` of a linked workspace made without a name, whose folder is named
    /// after its repository.
    func toolName(of workspace: WorkspaceModel) -> String {
        if workspace.isMain { return Self.mainToolName }
        if workspace.name == workspace.folderName, let link = app?.link(of: workspace) { return link.name }
        return workspace.name
    }

    /// The name Drakkar's tools give a workspace still being created.
    static func toolName(of pending: PendingWorkspace) -> String {
        pending.title ?? pending.name
    }

    /// The main checkout and the workspaces of this project that go by `name` in Drakkar's tools,
    /// ignoring case; more than one when the user gave two the same name.
    func workspaces(toolNamed name: String) -> [WorkspaceModel] {
        ([main] + workspaces).filter { toolName(of: $0).caseInsensitiveCompare(name) == .orderedSame }
    }
}
