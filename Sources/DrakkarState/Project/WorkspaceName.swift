import Foundation

/// Why a name cannot be used for a workspace.
package enum WorkspaceNameProblem: Sendable, Hashable {
    /// Only spaces, or nothing.
    case empty
    /// A `/` would put the folder one level deeper than the workspaces folder.
    case slash
    /// The branch `<prefix><name>` breaks the rules of `git check-ref-format`.
    case invalidBranch
    /// Another workspace uses it as its folder or display name.
    case taken

    /// One sentence for the New workspace form.
    package var message: String {
        switch self {
        case .empty: "Type a name or leave the field empty for the next ws-N"
        case .slash: "A name can’t contain /"
        case .invalidBranch: "Not usable in a branch name: no spaces, ~ ^ : ? * [ \\, .. or @{"
        case .taken: "Taken"
        }
    }
}

/// Names of workspaces: the folder `<worktrees>/<name>` and the branch `<prefix><name>`.
package enum WorkspaceName {
    private static let forbidden = CharacterSet(charactersIn: " ~^:?*[\\").union(.controlCharacters)

    /// The problem with `name` for the branch prefix `prefix`, `nil` when it can be used.
    ///
    /// Checks the rules of `git check-ref-format --branch` that a single folder name can break,
    /// so git never refuses the branch after the form accepted it.
    package static func problem(with name: String, branchPrefix prefix: String) -> WorkspaceNameProblem? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return .empty }
        guard !trimmed.contains("/") else { return .slash }
        let branch = prefix + trimmed
        let components = branch.split(separator: "/", omittingEmptySubsequences: false)
        let badComponent = components.contains { component in
            component.isEmpty || component.hasPrefix(".") || component.hasSuffix(".lock")
        }
        let invalid =
            badComponent || branch.hasPrefix("-") || branch.hasSuffix(".") || branch == "@"
            || branch.contains("..") || branch.contains("@{")
            || branch.unicodeScalars.contains { forbidden.contains($0) }
        return invalid ? .invalidBranch : nil
    }
}
