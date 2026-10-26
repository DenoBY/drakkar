import DrakkarCore
import DrakkarServices
import Foundation

/// What Resolve myself asks before it starts a merge in the workspace.
package enum ResolveFirst: Sendable, Hashable {
    /// The workspace holds uncommitted changes, which Abort could not put back: Commit… for its folder
    /// comes first, then Resolve myself again.
    case uncommitted([String])
    /// An agent works or waits in the workspace: the merge changes files under it.
    case agentBusy
}

/// How a file of the Conflicts dialog left its list.
package enum ConflictResolution: Sendable, Hashable {
    /// One side's version taken whole: kept, or deleted where that side deleted the file.
    case accepted(ConflictSide)
    /// The result of Merge….
    case merged
    /// Resolved outside Drakkar, as with `git add` in a terminal.
    case outside
}

/// A file a merge or rebase stopped on, as the Conflicts dialog lists it.
package struct ConflictEntry: Sendable, Hashable {
    package var path: String
    /// What the workspace's branch did to it: the left column.
    package var branch: ConflictChange
    /// What the target did to it: the right column.
    package var incoming: ConflictChange
    /// True for a synced file, which git does not merge: Drakkar writes it right before the merge.
    package var isSynced = false
    /// Why Merge… does not open it, `nil` when it does: a side deleted it, or it is not text.
    package var mergeRefusal: String?

    /// Returns what `side` did to the file.
    package func change(on side: ConflictSide) -> ConflictChange {
        switch side {
        case .branch: branch
        case .incoming: incoming
        }
    }
}

/// Where the Conflicts dialog stands.
package enum ConflictsStage: Sendable, Hashable {
    /// The target's merge into the workspace, stopped before its commit.
    case merge(GitOperation)
    /// The rebase onto the target, stopped at one of the workspace's commits.
    case rebase(GitOperation)
    /// The rebase replayed every commit: the merge into the target is next.
    case rebased
    /// Only synced files conflict: git was not started.
    case syncedOnly

    /// The stop git waits at, `nil` when none does.
    package var operation: GitOperation? {
        switch self {
        case .merge(let operation), .rebase(let operation): operation
        case .rebased, .syncedOnly: nil
        }
    }
}

/// The main button of the Conflicts dialog.
package enum ConflictsAction: Sendable, Hashable {
    /// `Commit and merge into main`: the merge commit in the workspace, then Merge.
    case commitAndMerge
    /// `Continue`: the rebase commits this commit and replays the next ones.
    case continueRebase
    /// `Continue and merge into main`: the rebase commits its last commit and finishes, then Merge.
    case continueAndMerge
    /// `Merge into main`.
    case merge
}

/// What a Merge… editor starts from: one file's common version and both sides', in lines.
package struct MergeFileInput: Sendable, Hashable {
    package var path: String
    package var isSynced: Bool
    /// The version both sides started from; empty when there was none.
    package var base: [String]
    /// The workspace's version: the left column.
    package var left: [String]
    /// The target's version: the right column.
    package var right: [String]
    /// How Apply writes the result: the workspace's line endings and byte order mark.
    package var format: TextFormat
    /// True when the workspace's version ends with a line break, which the lines leave out.
    package var endsWithNewline: Bool
    /// The workspace's version as text, which a file mixing line endings keeps its endings from.
    var original: String
}

/// One file's versions Merge… starts from: the common one and both sides'.
struct MergeSides {
    var base: Data?
    /// The workspace's.
    var left: Data?
    /// The target's.
    var right: Data?
}

/// What the question before Abort or Skip of the Conflicts dialog names, for ``OperationText``: the stop
/// with the files resolved so far as its unmerged ones, and the files changed since it beyond them.
package struct ConflictsQuestion: Sendable, Hashable {
    package var operation: GitOperation
    package var changes: Int
}

/// What the Conflicts dialog shows: the files a merge or rebase of the target into a workspace stopped
/// on, and the synced files that conflict, until each is resolved.
package struct ConflictsFacts {
    package var workspace: WorkspaceModel
    /// The workspace's branch: the left side.
    package var branch: String
    /// Where the workspace merges: the right side, and where the final Merge goes.
    package var into: MergeTarget
    /// How the final Merge goes; Rebase resolves commit by commit.
    package var way: MergeWay
    package var stage: ConflictsStage
    /// The files git stopped on when Conflicts first read this stop, the resolved ones too.
    package var files: [ConflictEntry]
    /// The synced files that conflict, the resolved ones too.
    package var synced: [ConflictEntry] = []
    /// How each resolved file was resolved, by path.
    package var resolved: [String: ConflictResolution] = [:]
    /// Deletes the workspace after the final Merge, as in the Merge dialog.
    package var deleteAfter: Bool
    /// Commits the rebase left out with Skip commit.
    package var skipped = 0
    /// The file open in Merge…, `nil` while none is.
    package var editor: MergeFileInput?
    /// The final Merge's messages as the Merge dialog left them; `nil` takes the defaults it would start with.
    var message: String?
    var squashMessage: String?
    /// The synced files' versions as Conflicts read them, by path: the editor's sides and what a choice
    /// is checked against before it is written.
    var syncedVersions: [String: AgentFileVersions] = [:]
    /// What each resolved synced file becomes, by path, `nil` deleting it.
    ///
    /// Only the final Merge writes them.
    var syncedChoices: [String: Data?] = [:]

    /// Every file listed: git's first, then the synced ones.
    package var entries: [ConflictEntry] { files + synced }

    /// The files still to resolve, in list order.
    package var open: [ConflictEntry] { entries.filter { resolved[$0.path] == nil } }

    /// True once nothing is left to resolve.
    package var isAllResolved: Bool { open.isEmpty }

    /// The main button: none while a merge still has files to resolve.
    package var mainAction: ConflictsAction? {
        switch stage {
        case .merge: isAllResolved ? .commitAndMerge : nil
        case .rebase(let operation): Self.isLastStop(operation) ? .continueAndMerge : .continueRebase
        case .rebased, .syncedOnly: .merge
        }
    }

    /// Why the main button is off, `nil` when it is on: `Resolve the 2 files with conflicts first`.
    ///
    /// Continue waits for this commit's files; whatever merges into the target waits for every file.
    package var mainActionBlock: String? {
        guard let mainAction else { return nil }
        let waiting = mainAction == .continueRebase ? open.filter { !$0.isSynced }.count : open.count
        switch waiting {
        case 0: return nil
        case 1: return "Resolve the file with conflicts first"
        default: return "Resolve the \(waiting) files with conflicts first"
        }
    }

    /// Why Merge… does not open for the selected `paths`, `nil` when it does.
    package func mergeRefusal(for paths: [String]) -> String? {
        guard paths.count == 1, let path = paths.first else {
            return paths.isEmpty ? nil : "Merge… takes one file at a time."
        }
        return entries.first { $0.path == path }?.mergeRefusal
    }

    /// The paths of the git files resolved at this stop.
    var resolvedFiles: [String] {
        files.map(\.path).filter { resolved[$0] != nil }
    }

    /// True for a stop at the last commit the rebase replays.
    static func isLastStop(_ operation: GitOperation) -> Bool {
        guard case .rebase(let step, let total) = operation.kind else { return false }
        return total > 0 && step >= total
    }
}
