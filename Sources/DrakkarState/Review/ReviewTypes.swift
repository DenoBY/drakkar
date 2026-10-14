import DrakkarCore
import DrakkarServices
import Foundation

/// Services Review needs beyond the project's: GitHub, reading files of a working copy, moving
/// them to the Trash and rolling back blocks of changes.
package nonisolated struct ReviewServices: Sendable {
    package var github: any GitHubClient
    /// Moves a file of a working copy to the Trash.
    package var trash: @Sendable (URL) async throws -> Void
    /// Reads a file of a working copy, `nil` when there is none.
    package var readFile: @Sendable (URL) async throws -> Data?
    /// Rolls blocks of changes of a file back: ``BlockRollbacker/rollBack(_:)``.
    package var rollBackBlocks: @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome

    package init(
        github: any GitHubClient,
        trash: @escaping @Sendable (URL) async throws -> Void,
        readFile: @escaping @Sendable (URL) async throws -> Data?,
        rollBackBlocks: @escaping @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome
    ) {
        self.github = github
        self.trash = trash
        self.readFile = readFile
        self.rollBackBlocks = rollBackBlocks
    }
}

/// A changed file in the CHANGED FILES list.
package nonisolated struct ReviewFile: Sendable, Hashable, Identifiable {
    package var id: String { path }
    /// Path relative to the working copy's root.
    package var path: String
    /// Previous path of a renamed file.
    package var oldPath: String?
    package var kind: FileChangeKind
    package var additions: Int
    package var deletions: Int
    package var isBinary: Bool

    package init(
        path: String,
        oldPath: String? = nil,
        kind: FileChangeKind,
        additions: Int,
        deletions: Int,
        isBinary: Bool = false
    ) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
    }

    /// The file name without its folder.
    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder of the file, empty at the root.
    package var folder: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// The letter in front of the name: `A`, `M`, `D`, `R`, `U`.
    package var letter: String {
        switch kind {
        case .added, .untracked, .copied: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .conflicted: "U"
        }
    }

    /// Creates the entry of a parsed diff, counting its lines.
    package init(_ diff: FileDiff) {
        let lines = diff.hunks.flatMap(\.lines)
        self.init(
            path: diff.change.path,
            oldPath: diff.change.oldPath,
            kind: diff.change.kind,
            additions: lines.count(where: { $0.kind == .added }),
            deletions: lines.count(where: { $0.kind == .removed }),
            isBinary: diff.isBinary
        )
    }
}

/// A row of the CHANGED FILES tree: a folder or a file, `depth` levels below the root.
package nonisolated enum ReviewTreeRow: Sendable, Hashable {
    /// A folder; `path` is its full path and the key for collapsing it, `name` the shown name: a chain
    /// of folders that each hold only the next folder is one row, `app/Domains`.
    case folder(path: String, name: String, depth: Int, fileCount: Int)
    case file(ReviewFile, depth: Int)

    /// The full path of the folder or file: what the cursor of the tree keeps.
    package var path: String {
        switch self {
        case .folder(let path, _, _, _): path
        case .file(let file, _): file.path
        }
    }

    /// The row for keyboard moves; a folder is open unless it is in `collapsed`.
    package func node(collapsed: Set<String>) -> TreeNode {
        switch self {
        case .folder(let path, _, let depth, _):
            TreeNode(depth: depth, isFolder: true, isExpanded: !collapsed.contains(path))
        case .file(_, let depth):
            TreeNode(depth: depth, isFolder: false, isExpanded: false)
        }
    }
}

/// The tree of changed files, nested by folder and compacted as in the compact view.
package nonisolated enum ReviewTree {
    /// Builds the rows, folders before files at every level, leaving out what is inside folders in `collapsed`.
    package static func rows(_ files: [ReviewFile], collapsed: Set<String> = []) -> [ReviewTreeRow] {
        let root = ReviewFolder(name: "", path: "")
        for file in files { root.insert(file) }
        var rows: [ReviewTreeRow] = []
        root.flatten(into: &rows, depth: 0, collapsed: collapsed)
        return rows
    }

    /// The paths of every folder row, the keys Collapse all puts in `collapsed`.
    package static func folders(_ files: [ReviewFile]) -> Set<String> {
        Set(
            rows(files).compactMap {
                if case .folder(let path, _, _, _) = $0 { return path }
                return nil
            }
        )
    }

    /// Files in the order the tree shows them, for picking the first one.
    package static func ordered(_ files: [ReviewFile]) -> [ReviewFile] {
        rows(files).compactMap {
            if case .file(let file, _) = $0 { return file }
            return nil
        }
    }
}

/// A folder of the CHANGED FILES tree while the rows are built.
private nonisolated final class ReviewFolder {
    let name: String
    let path: String
    var folders: [String: ReviewFolder] = [:]
    var files: [ReviewFile] = []

    init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    /// Changed files at any depth below.
    var fileCount: Int {
        files.count + folders.values.reduce(0) { $0 + $1.fileCount }
    }

    func insert(_ file: ReviewFile) {
        var folder = self
        for part in file.path.split(separator: "/").dropLast().map(String.init) {
            let child =
                folder.folders[part]
                ?? ReviewFolder(name: part, path: folder.path.isEmpty ? part : folder.path + "/" + part)
            folder.folders[part] = child
            folder = child
        }
        folder.files.append(file)
    }

    func flatten(into rows: inout [ReviewTreeRow], depth: Int, collapsed: Set<String>) {
        for child in folders.values.sorted(by: { Self.precedes($0.name, $1.name) }) {
            var shown = child
            var name = child.name
            while shown.files.isEmpty, shown.folders.count == 1, let only = shown.folders.values.first {
                shown = only
                name += "/" + only.name
            }
            rows.append(.folder(path: shown.path, name: name, depth: depth, fileCount: shown.fileCount))
            if !collapsed.contains(shown.path) {
                shown.flatten(into: &rows, depth: depth + 1, collapsed: collapsed)
            }
        }
        for file in files.sorted(by: { Self.precedes($0.name, $1.name) }) {
            rows.append(.file(file, depth: depth))
        }
    }

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}

/// A note on a line or a range, with the row of the diff it shows under.
package nonisolated struct LineNote: Sendable, Hashable, Identifiable {
    package var note: ReviewNote
    /// True when the note shows under a removed line: `rowLine` is then its number in the old file
    /// (and so is `note.line` of a one-line note).
    package var onRemovedLine: Bool
    /// The line the note shows under: `note.line` for a one-line note, the last picked row of a range.
    package var rowLine: Int

    package var id: UUID { note.id }

    /// Creates a note shown under `rowLine`, by default its own line.
    package init(note: ReviewNote, onRemovedLine: Bool, rowLine: Int? = nil) {
        self.note = note
        self.onRemovedLine = onRemovedLine
        self.rowLine = rowLine ?? note.line
    }
}

/// The file shown in the diff, with what Whole file and Final are made of.
package nonisolated struct ReviewSelection: Sendable, Hashable {
    package var file: ReviewFile
    package var diff: FileDiff
    /// Lines of the file in the working copy; `nil` when unknown (binary, unreadable).
    package var newFileLines: [String]?
}

/// A pull request of a workspace branch.
package nonisolated struct ReviewPullRequest: Sendable, Hashable {
    package enum State: Sendable, Hashable {
        case open
        case draft
        case closed
        case merged
    }

    package var number: Int
    package var url: URL
    package var state: State

    package init(number: Int, url: URL, state: State) {
        self.number = number
        self.url = url
        self.state = state
    }

    /// The word after the number in the chip: `open`, `draft`.
    package var word: String {
        switch state {
        case .open: "open"
        case .draft: "draft"
        case .closed: "closed"
        case .merged: "merged"
        }
    }
}

/// Whether pull requests can be made, as far as Review knows.
package nonisolated enum GitHubState: Sendable, Hashable {
    case checking
    case notInstalled
    case signedOut
    case ready
    /// `gh` could not be asked, such as after a timeout; the text says why.
    case failed(String)
}

/// How Merge into main puts the branch in.
package nonisolated enum MergeWay: Sendable, Hashable, CaseIterable {
    case mergeCommit
    case squash
    case rebase
}

/// What the Merge dialog shows about a workspace.
package struct MergeFacts {
    package var workspace: WorkspaceModel
    package var branch: String
    /// The branch it goes into: the main checkout's.
    package var target: String
    /// Commits of the branch not in the target, newest first.
    package var commits: [Commit]
    package var fileCount: Int
    package var additions: Int
    package var deletions: Int
    /// Uncommitted changes of the main checkout, put aside during the merge.
    package var uncommittedInTarget: Int
    package var unsentNotes: Int
    /// Uncommitted files of the workspace, lost when it is deleted after the merge.
    package var uncommittedInWorkspace: [String]
    /// Tip of the workspace branch when the dialog opened; a squash deletes the branch only at this tip.
    package var tip: String?
}

/// A file the merge stops on.
package nonisolated struct ConflictFile: Sendable, Hashable {
    package var path: String
    /// Conflicting places in the file, `nil` when unknown.
    package var conflicts: Int?
}

/// What the "Can't merge cleanly" dialog shows.
package struct ConflictFacts {
    package var workspace: WorkspaceModel
    package var branch: String
    package var target: String
    package var files: [ConflictFile]
    /// True when only the main checkout's uncommitted changes are in the way.
    package var withUncommittedChanges: Bool
}

/// What the Delete workspace dialog shows.
package struct DeleteFacts {
    package var workspace: WorkspaceModel
    package var branch: String?
    /// The folder relative to the project root: `.worktrees/fix-reattach`.
    package var folder: String
    package var unsentNotes: Int
    package var uncommitted: [String]
    /// Commits of the branch not in the main branch; zero after a merge.
    package var unmergedCommits: Int
    package var target: String
    /// The agent of the workspace's tab, `nil` without one.
    package var agent: AgentKind?
    /// True while the agent works or waits: deleting stops it mid-work.
    package var agentBusy: Bool
    package var isMerged: Bool
    /// Tip of the workspace branch when the dialog opened.
    package var tip: String?
}

/// What the Rollback Changes dialog shows.
package struct RollbackFacts {
    package var workspace: WorkspaceModel
    /// The copy's name in the title: your branch, or the workspace.
    package var name: String
    /// The files that can go back, untracked ones left out, in tree order.
    package var files: [ReviewFile]
    /// Paths checked when the dialog opens.
    package var checked: Set<String>
    /// What the files go back to: `HEAD` for your branch, where the workspace left main for a workspace.
    package var revision: String
    /// Short hash of the last commit of your branch, `nil` for a workspace.
    package var head: String?
    /// The main branch: a workspace's files go back to how they are there.
    package var base: String
    /// Status of the workspace's agent while it works or waits: it may write the files again.
    package var busyAgent: AgentStatus?
}

/// What the Delete… confirmation of CHANGED FILES shows.
package struct TrashFacts {
    package var workspace: WorkspaceModel
    package var files: [ReviewFile]
    /// The folder right-clicked, `nil` for a file or the whole list.
    package var folder: String?
}

/// A branch a pull request can go into.
package nonisolated struct BaseBranch: Sendable, Hashable {
    package var name: String
    package var isRemote: Bool
    /// The main checkout's branch: the default base.
    package var isDefault: Bool
}

/// What the Create pull request dialog starts with.
package struct PullRequestFacts {
    package var workspace: WorkspaceModel
    package var localBranch: String
    /// Name of the branch on origin: fixed once pushed, otherwise made from the session title.
    package var remoteBranch: String
    package var isPushed: Bool
    package var title: String
    package var body: String
    package var bases: [BaseBranch]
    package var defaultBase: String
    /// `github.com/owner/repo` of origin, when known.
    package var repository: String?
}

/// A dialog Review shows over the window.
package enum ReviewDialog {
    case merge(MergeFacts)
    case conflict(ConflictFacts)
    case delete(DeleteFacts)
    case rollback(RollbackFacts)
    case trash(TrashFacts)
    case pullRequest(PullRequestFacts)
}

/// A notice Review shows at the bottom right of the window.
package nonisolated enum ReviewNotice: Sendable, Hashable {
    /// Push branch went through.
    case pushed(remoteBranch: String, localBranch: String, workspace: URL)
    case pullRequestOpened(number: Int, url: URL, remoteBranch: String, base: String, isDraft: Bool)
    /// A clean merge; `stash` names the stash commit when the uncommitted changes could not come back.
    case merged(name: String, commits: Int, files: Int, workspaceDeleted: Bool, stash: String?)
    case failure(title: String, detail: String)
    /// Blocks of changes went back: `Change rolled back`, `daemon/conn.py · lines 52–53 as in HEAD`.
    case rolledBack(title: String, detail: String)
    /// Nothing was rolled back: the file changed on disk since its diff was shown; the diff reloads.
    case changedOnDisk(path: String)
}
