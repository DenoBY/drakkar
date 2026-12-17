import DrakkarModel

/// Why the branch made from the New workspace form cannot be used.
package enum BranchNameProblem: Sendable, Hashable {
    /// The name has no letters or digits a branch name could keep.
    case noLetters
    /// Git would not accept the branch.
    case invalid(String)
    /// A local branch of this name exists.
    case taken(String)
    /// A local branch of this name exists in another repository of the workspace.
    case takenIn(branch: String, repository: String)

    /// One sentence for the New workspace form.
    package var message: String {
        switch self {
        case .noLetters: "Use letters or digits in the name, or leave it empty for the next ws-N"
        case .invalid(let branch): "\(branch) is not a usable branch name"
        case .taken(let branch): "Branch \(branch) already exists"
        case .takenIn(let branch, let repository): "Taken in \(repository): branch \(branch) exists"
        }
    }

    /// The problem with `branch`, `nil` when it can be used.
    ///
    /// - Parameters:
    ///   - branch: The composed branch, empty when the name had nothing to keep.
    ///   - existing: Names of the local branches.
    /// - Returns: The problem, `nil` when the branch can be used.
    package static func check(_ branch: String, existing: Set<String>) -> BranchNameProblem? {
        if branch.isEmpty { return .noLetters }
        if !BranchName.isValid(branch) { return .invalid(branch) }
        return existing.contains(branch) ? .taken(branch) : nil
    }
}
