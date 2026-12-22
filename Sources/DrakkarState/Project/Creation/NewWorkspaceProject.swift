import DrakkarModel
import Foundation

@MainActor
package protocol NewWorkspaceProject: AnyObject {
    var creations: WorkspaceCreation { get }
}

@MainActor
package protocol NewWorkspaceFormProject: NewWorkspaceProject {
    var settings: WorkspaceSettingsState { get }
    var setups: WorkspaceSetups { get }
    var gitState: ProjectGitState { get }
    var workspaces: [WorkspaceModel] { get }
    /// The branch of the main folder, `nil` while it is detached.
    var mainFolderBranch: String? { get }
    var newBranchTypes: [String] { get }
    func shownPath(_ path: URL) -> String
}

extension ProjectStore: NewWorkspaceFormProject {
    package var mainFolderBranch: String? { main.branch }
    package var newBranchTypes: [String] { windowApp?.settings.branchTypes ?? BranchName.defaultTypes }
}
