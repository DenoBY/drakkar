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
        case .invalid(let branch): BranchNameRefusal.invalid(branch).phrase
        case .taken(let branch): BranchNameRefusal.taken(branch).phrase
        case .takenIn(let branch, let repository): BranchNameRefusal.taken(branch, in: repository).phrase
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
        switch BranchName.refusal(of: branch, existing: existing) {
        case .invalid: return .invalid(branch)
        case .taken: return .taken(branch)
        case nil: return nil
        }
    }
}
