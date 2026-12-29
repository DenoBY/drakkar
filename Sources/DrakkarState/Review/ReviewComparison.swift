import DrakkarModel
import Foundation

/// What Review compares a copy with: the `Uncommitted | vs <base>` switch of its header, or a commit opened from
/// the Git log, which a chip stands for in the switch's place.
package enum ReviewComparison: Sendable, Hashable {
    /// Only what is not committed yet: the working tree against HEAD.
    case uncommitted
    /// Everything since the branch left its base: commits, pushed or not, and uncommitted changes.
    case sinceBase
    /// One commit against its first parent, a root commit against the empty tree; read-only.
    case commit(Commit)

    /// The commit shown, `nil` for the copy's own changes.
    package var commit: Commit? {
        if case .commit(let commit) = self { commit } else { nil }
    }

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
