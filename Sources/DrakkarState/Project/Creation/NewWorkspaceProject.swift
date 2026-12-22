@MainActor
package protocol NewWorkspaceProject: AnyObject {
    var creations: WorkspaceCreation { get }
}

extension ProjectStore: NewWorkspaceProject {}
