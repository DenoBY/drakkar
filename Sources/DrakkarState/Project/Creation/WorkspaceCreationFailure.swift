import DrakkarModel

/// Why ``WorkspaceCreation/createWorkspace(_:turn:onAdded:)`` made no workspace.
package enum WorkspaceCreationFailure: Error {
    /// The project is not a git repository.
    case notARepository
    /// The repository has no commits, so a worktree has nothing to check out.
    case needsFirstCommit
    /// The branch the request names cannot be used, or another creation running is taking it.
    case branchName(BranchNameProblem)
    case notAProject(String, of: String)
    /// Where workspaces live or the next free name could not be read.
    case unavailable(String)
    /// Git or the file system refused; the error card's text.
    case refused(WorkspaceCreationError)

    /// One sentence on what went wrong.
    @MainActor package var message: String {
        switch self {
        case .notARepository: "The project is not a git repository."
        case .needsFirstCommit: WorktreeError.needsFirstCommit.sentence
        case .branchName(let problem): problem.message
        case .notAProject(let name, let folder): "\(name) is not a project of \(folder)."
        case .unavailable(let message): message
        case .refused(let error): [error.explanation, error.gitMessage].compactMap(\.self).joined(separator: " ")
        }
    }
}
