import DrakkarCore
import DrakkarServices
import Foundation

/// Services Review needs beyond the project's: GitHub and reading files of a working copy.
package nonisolated struct ReviewServices: Sendable {
    package var github: any GitHubClient
    /// Reads a file of a working copy, `nil` when there is none.
    package var readFile: @Sendable (URL) async throws -> Data?

    package init(github: any GitHubClient, readFile: @escaping @Sendable (URL) async throws -> Data?) {
        self.github = github
        self.readFile = readFile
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

/// A row of the CHANGED FILES tree: a folder with its changed files under it, or a file.
package nonisolated enum ReviewTreeRow: Sendable, Hashable {
    case folder(path: String, fileCount: Int)
    /// A file; `indented` when it sits under a folder row.
    case file(ReviewFile, indented: Bool)
}

/// The tree of changed files: one row per folder (its full path), its files under it, root files last.
package nonisolated enum ReviewTree {
    /// Builds the rows, leaving out the files of folders in `collapsed`.
    package static func rows(_ files: [ReviewFile], collapsed: Set<String> = []) -> [ReviewTreeRow] {
        let byFolder = Dictionary(grouping: files, by: \.folder)
        var rows: [ReviewTreeRow] = []
        for folder in byFolder.keys.sorted() where !folder.isEmpty {
            let inFolder = (byFolder[folder] ?? []).sorted { $0.name < $1.name }
            rows.append(.folder(path: folder, fileCount: inFolder.count))
            if !collapsed.contains(folder) {
                rows += inFolder.map { .file($0, indented: true) }
            }
        }
        rows += (byFolder[""] ?? []).sorted { $0.name < $1.name }.map { .file($0, indented: false) }
        return rows
    }

    /// Files in the order the tree shows them, for picking the first one.
    package static func ordered(_ files: [ReviewFile]) -> [ReviewFile] {
        rows(files).compactMap {
            if case .file(let file, _) = $0 { return file }
            return nil
        }
    }
}

/// A note on a line, with the side of the diff it belongs to.
package nonisolated struct LineNote: Sendable, Hashable, Identifiable {
    package var note: ReviewNote
    /// True on a removed line: `note.line` is then its number in the old file.
    package var onRemovedLine: Bool

    package var id: UUID { note.id }

    package init(note: ReviewNote, onRemovedLine: Bool) {
        self.note = note
        self.onRemovedLine = onRemovedLine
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

/// What the Discard dialog shows: the uncommitted changes of the main checkout.
package struct DiscardFacts {
    package var files: [ReviewFile]
    /// Short hash of the last commit the files go back to.
    package var head: String?
    package var branch: String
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
    case discard(DiscardFacts)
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
}
