import DrakkarModel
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
    /// The file a side deleted, kept: Keep.
    case kept
    /// Deleted: Delete, or Accept of the side that deleted it.
    case deleted
    /// The file of a file against a folder or a link kept, the other gone: Keep file.
    case fileKept
    /// The folder of a file against a folder kept, the file gone: Keep folder.
    case folderKept
    /// The link of a file against a link kept, the file gone: Keep link.
    case linkKept
    /// The result of Merge….
    case merged
    /// Resolved outside Drakkar, as with `git add` in a terminal.
    case outside

    /// How `choice` resolved a conflict no edit of a file resolves.
    init(_ choice: ConflictChoice) {
        switch choice {
        case .keep: self = .kept
        case .delete: self = .deleted
        case .accept(let side): self = .accepted(side)
        case .keepFile: self = .fileKept
        case .keepFolder: self = .folderKept
        case .keepLink: self = .linkKept
        }
    }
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
    /// What the conflict is when no edit of the file resolves it; `nil` for a text file with markers and for a
    /// synced file, which Accept and Merge… resolve.
    package var kind: ConflictKind?
    /// The line under the buttons while the file is selected alone: what each side holds, or why Merge… does
    /// not open it; `nil` for none.
    package var line: String?
    /// True when Merge… opens it: text on both sides.
    package var opensMerge = true

    /// Returns what `side` did to the file.
    package func change(on side: ConflictSide) -> ConflictChange {
        switch side {
        case .branch: branch
        case .incoming: incoming
        }
    }
}

/// A button of Conflicts that resolves the selected files.
package enum ConflictsResolve: Sendable, Hashable {
    /// Accept: each file as `side` has it, or what `side` did to a conflict no edit resolves
    /// (``ConflictKind/choice(accepting:)``).
    case accept(ConflictSide)
    /// One choice of the one conflict no edit resolves selected: Keep, Delete, Keep file….
    case choose(ConflictChoice)

    /// Returns the button's title, the sides named `names`: `Accept fix-reattach`, `Keep`, `Keep folder`.
    package func title(names: OperationText.SideNames) -> String {
        switch self {
        case .accept(let side): OperationText.choiceTitle(.accept(side), names: names)
        case .choose(let choice): OperationText.choiceTitle(choice, names: names)
        }
    }
}

/// The buttons beside the Conflicts table for what is selected, and the line under them.
package struct ConflictsActions: Sendable, Hashable {
    /// The buttons that resolve the selection, in order.
    package var resolves: [ConflictsResolve]
    /// Merge… after them: `nil` where the kind has none, true when it opens.
    package var merge: Bool?
    package var line: String?
}

/// A resolution of Conflicts read and ready to run: the files it resolves, each conflict no edit resolves with
/// the choice it takes, and the question it asks first when it loses work.
package struct ConflictsChoice: Sendable, Hashable {
    package var resolve: ConflictsResolve
    /// The stop the conflicts were read at.
    package var operation: GitOperation?
    /// The synced files it resolves.
    package var synced: [String]
    /// The text files git stopped on that it resolves.
    package var texts: [String]
    /// The conflicts no edit of a file resolves, as read for this choice, with the choice each takes.
    package var picks: [Pick]
    /// What it asks before it goes ahead; `nil` when it loses no work.
    package var question: ConflictQuestion?

    /// A conflict no edit of a file resolves and the choice that resolves it.
    package struct Pick: Sendable, Hashable {
        package var details: ConflictDetails
        package var choice: ConflictChoice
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
    /// The file's bytes on disk when Merge… opened, `nil` when there was none: Apply writes only over them.
    var onDisk: Data?

    /// Reads the input for the file at `path` from its versions; `nil` when a side is missing or is not text
    /// Merge… can edit.
    init?(path: String, isSynced: Bool, sides: MergeSides) {
        guard let leftData = sides.left, let rightData = sides.right,
            let left = try? TextFormat.decode(leftData), let right = try? TextFormat.decode(rightData)
        else { return nil }
        let base = sides.base.flatMap { try? TextFormat.decode($0).text } ?? ""
        self.path = path
        self.isSynced = isSynced
        self.base = Self.lines(base)
        self.left = Self.lines(left.text)
        self.right = Self.lines(right.text)
        format = left.format
        endsWithNewline = left.text.hasSuffix("\n")
        original = left.text
        onDisk = sides.onDisk
    }

    /// Returns Merge…'s result `text` as the file's bytes: with the left version's line endings, byte order
    /// mark and final line break.
    func contents(of text: String) -> Data {
        let body = endsWithNewline && !text.hasSuffix("\n") ? text + "\n" : text
        return format.encode(body, previous: original).data
    }

    /// The lines of `text` as Merge… shows them: no extra empty line after a final line break.
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

/// One file's versions Merge… starts from: the common one and both sides'.
struct MergeSides {
    var base: Data?
    /// The workspace's.
    var left: Data?
    /// The target's.
    var right: Data?
    /// The file in the work tree, which Apply writes over.
    var onDisk: Data?

    /// Reads the versions of `path` that git keeps at `stop`: the common one, the branch's on the left and the
    /// incoming one on the right, whichever of them git calls ours; and the file on disk.
    static func read(_ path: String, at stop: GitOperation, in folder: URL, git: any GitClient) async throws
        -> MergeSides
    {
        let stage = { (side: ConflictSide) in Revision.stage(side.stage(at: stop)) }
        let onDisk = await git.workTreeContents(path, in: folder)
        return MergeSides(
            base: try await git.fileContents(path, at: .stage(1), in: folder),
            left: try await git.fileContents(path, at: stage(.branch), in: folder),
            right: try await git.fileContents(path, at: stage(.incoming), in: folder),
            onDisk: onDisk
        )
    }
}

/// What the question before Abort or Skip of the Conflicts dialog names, for ``OperationText``: the stop
/// with the files resolved so far as its unmerged ones, and the files changed since it beyond them (`nil` when
/// they could not be counted).
package struct ConflictsQuestion: Sendable, Hashable {
    package var operation: GitOperation
    package var changes: Int?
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

    /// The names of the sides: the workspace's and the target's.
    package var names: OperationText.SideNames {
        OperationText.SideNames(branch: workspace.name, incoming: into.name)
    }

    /// The buttons for the selected `paths`: the choices of one conflict no edit of a file resolves, Accept
    /// either side for anything else, with Merge… after them and the line under them.
    package func actions(for paths: [String]) -> ConflictsActions {
        let accept: [ConflictsResolve] = [.accept(.branch), .accept(.incoming)]
        guard paths.count == 1, let entry = entries.first(where: { $0.path == paths[0] }) else {
            return ConflictsActions(
                resolves: accept,
                merge: false,
                line: paths.count > 1 ? "Merge… takes one file at a time." : nil
            )
        }
        guard let kind = entry.kind else {
            return ConflictsActions(resolves: accept, merge: entry.opensMerge, line: entry.line)
        }
        let merge: Bool? =
            switch kind {
            case .fileAgainstFolder, .fileAgainstLink: nil
            default: entry.opensMerge
            }
        return ConflictsActions(resolves: kind.choices.map(ConflictsResolve.choose), merge: merge, line: entry.line)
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

/// The synced files' choices a merge from Conflicts asks this Mac's host to write once every check before git passed.
struct SyncedChoices {
    /// What each file becomes: the check for synced conflicts leaves them to the write.
    var resolutions: [AgentFileResolution]
    /// Takes the files whose copy or base changed since their choice: the host wrote none.
    var changed: ([String]) async -> Void
    /// Takes that the host wrote every choice.
    var written: () async -> Void
}
