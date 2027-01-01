import DrakkarModel
import Foundation

package enum ReviewComparison: Sendable, Hashable {
    /// Only what is not committed yet: the working tree against HEAD.
    case uncommitted
    /// Everything since the branch left its base: commits, pushed or not, and uncommitted changes.
    case sinceBase
    /// One commit against its first parent, a root commit against the empty tree; read-only.
    case commit(Commit)
    case branch(ReviewedBranch)

    /// The commit shown, `nil` for the copy's own changes.
    package var commit: Commit? {
        if case .commit(let commit) = self { commit } else { nil }
    }

    package var branch: ReviewedBranch? {
        if case .branch(let branch) = self { branch } else { nil }
    }

    package var isReadOnly: Bool { commit != nil || branch != nil }

    package var comparesBranches: Bool { self == .sinceBase || branch != nil }

    /// The comparison a copy starts with: your branch shows what is not committed, a workspace all its work.
    static func initial(isMain: Bool) -> ReviewComparison {
        isMain ? .uncommitted : .sinceBase
    }

    /// The comparison a copy of this kind starts with: your branch what is not committed; a workspace, an
    /// agent's copy and an external worktree all their work since the base.
    static func initial(kind: WorktreeKind) -> ReviewComparison {
        if case .main = kind { .uncommitted } else { .sinceBase }
    }
}

package struct ReviewedBranch: Sendable, Hashable {
    package var name: String
    package var project: String

    package init(name: String, project: String = "") {
        self.name = name
        self.project = project
    }

    package var isCommit: Bool { [40, 64].contains(name.count) && name.allSatisfy(\.isHexDigit) }

    package var shownName: String { isCommit ? GitText.short(name) : name }
}
