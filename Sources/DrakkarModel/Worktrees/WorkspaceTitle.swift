/// The name a workspace goes by in the sidebar and in Drakkar's tools.
package enum WorkspaceTitle {
    /// The user's name for the workspace, else its branch without its type (`login-form` for `feature/login-form`),
    /// else its folder's name.
    ///
    /// - Parameters:
    ///   - renamed: The name Rename gave it, `nil` for none.
    ///   - branch: The branch it works on, `nil` for a worktree that is no workspace or a detached HEAD.
    ///   - folderName: Its folder's name.
    /// - Returns: The name.
    package static func shown(renamed: String?, branch: String?, folderName: String) -> String {
        if let renamed { return renamed }
        if let branch, let slash = branch.firstIndex(of: "/") {
            let title = branch[branch.index(after: slash)...]
            if !title.isEmpty { return String(title) }
        }
        return folderName
    }
}
