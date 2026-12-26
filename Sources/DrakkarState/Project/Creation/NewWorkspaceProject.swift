import DrakkarModel
import Foundation

@MainActor
package protocol NewWorkspaceProject: AnyObject {
    var creations: WorkspaceCreation { get }
}

@MainActor
package protocol NewWorkspaceFormSettings: AnyObject {
    var revision: Int { get }
    var sharedDatabaseWarning: Bool { get }
    func snapshot() -> WorkspaceSettingsSnapshot
}

extension WorkspaceSettingsState: NewWorkspaceFormSettings {}

@MainActor
package protocol NewWorkspaceFormProject: NewWorkspaceProject {
    var settingsOfForm: any NewWorkspaceFormSettings { get }
    var uncommittedInMainFolder: Int { get }
    var workspaces: [WorkspaceModel] { get }
    /// The branch of the main folder, `nil` while it is detached.
    var mainFolderBranch: String? { get }
    var newBranchTypes: [String] { get }
    var mainAgent: AgentKind { get }
    /// The agents a workspace may start, the main one first.
    var agentChoices: [AgentKind] { get }
    func shownPath(_ path: URL) -> String
    func dismissSharedDatabaseWarning()
}

extension ProjectStore: NewWorkspaceFormProject {
    package var settingsOfForm: any NewWorkspaceFormSettings { settings }
    package var uncommittedInMainFolder: Int { gitState.uncommittedCount }
    package func dismissSharedDatabaseWarning() { setups.dismissSharedDatabaseWarning() }
    package var mainFolderBranch: String? { main.branch }
    package var newBranchTypes: [String] { windowApp?.settings.branchTypes ?? BranchName.defaultTypes }
}
