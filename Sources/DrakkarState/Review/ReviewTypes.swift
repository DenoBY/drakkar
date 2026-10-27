import DrakkarCore
import DrakkarServices
import Foundation

/// Services Review needs beyond the project's: GitHub, reading files of a working copy, moving
/// them to the Trash, rolling back blocks of changes and keeping notes between launches.
package nonisolated struct ReviewServices: Sendable {
    package var github: any GitHubClient
    /// Moves a file of a working copy to the Trash.
    package var trash: @Sendable (URL) async throws -> Void
    /// Reads a file of a working copy, `nil` when there is none.
    package var readFile: @Sendable (URL) async throws -> Data?
    /// The size in bytes of a file of a working copy, `nil` when it is not known.
    package var fileSize: @Sendable (URL) async throws -> Int?
    /// Rolls blocks of changes of a file back: ``BlockRollbacker/rollBack(_:)``.
    package var rollBackBlocks: @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome
    /// Keeps notes and drafts for the next launch; `nil` keeps them only while Drakkar runs.
    package var notes: (any ReviewNotesStore)?

    package init(
        github: any GitHubClient,
        trash: @escaping @Sendable (URL) async throws -> Void,
        readFile: @escaping @Sendable (URL) async throws -> Data?,
        fileSize: @escaping @Sendable (URL) async throws -> Int?,
        rollBackBlocks: @escaping @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome,
        notes: (any ReviewNotesStore)? = nil
    ) {
        self.github = github
        self.trash = trash
        self.readFile = readFile
        self.fileSize = fileSize
        self.rollBackBlocks = rollBackBlocks
        self.notes = notes
    }
}

/// A changed file in the CHANGED FILES list.
package nonisolated struct ReviewFile: Sendable, Hashable, Identifiable {
    package var id: String { path }
    /// Path relative to the working copy's root; in a copy of several repositories it starts with the
    /// project's folder, `web/src/a.ts`.
    package var path: String
    /// Previous path of a renamed file.
    package var oldPath: String?
    package var kind: FileChangeKind
    package var additions: Int
    package var deletions: Int
    /// Why the file has no lines to show; `nil` for text.
    package var unreadable: UnreadableText?
    /// True for a file listed only for its notes: it no longer differs, so nothing acts on it but the notes.
    package var isKeptForNotes: Bool
    /// The ``CopyProject/prefix`` of the project that holds the file in a copy of several repositories,
    /// `web/`; empty for the root's own files and in a copy of one.
    package var projectPrefix = ""

    package init(
        path: String,
        oldPath: String? = nil,
        kind: FileChangeKind,
        additions: Int,
        deletions: Int,
        unreadable: UnreadableText? = nil,
        isKeptForNotes: Bool = false
    ) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
        self.unreadable = unreadable
        self.isKeptForNotes = isKeptForNotes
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

    /// The tooltip of the file's row: `Deleted · 12 lines` for a deleted file, `nil` for other changes.
    package var deletedHint: String? {
        kind == .deleted ? ReviewNaming.deletedHint(lines: unreadable == nil ? deletions : nil) : nil
    }

    /// What the changed-files trees show in place of `+a −d`: `bin`, the size of a file too large to
    /// read (`3.1 MB`), nothing for one not in UTF-8, whose lines are not counted; `nil` for text.
    package var countsStandIn: String? {
        switch unreadable {
        case nil: nil
        case .binary: "bin"
        case .notUTF8: ""
        case .tooLarge(let bytes): UnreadableText.size(bytes)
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
            unreadable: diff.unreadable
        )
    }
}

/// A project of a copy of several repositories as the CHANGED FILES tree heads its files.
package nonisolated struct ReviewTreeProject: Sendable, Hashable {
    /// The project's name: `web`.
    package var name: String
    /// Where its files' paths start: `web/`, empty for the root's own repository.
    package var prefix: String
    /// The base the review compares the project with, `vs main` on its row; `nil` when it has none.
    package var base: String?

    package init(name: String, prefix: String, base: String? = nil) {
        self.name = name
        self.prefix = prefix
        self.base = base
    }
}

/// A row of the CHANGED FILES tree: a folder or a file, `depth` levels below the root, the UNVERSIONED
/// group that holds the files git does not track yet, or, in a copy of several repositories, a project that
/// heads its own folders, files and group.
package nonisolated enum ReviewTreeRow: Sendable, Hashable {
    /// A folder; `path` is its full path, `name` the shown name: a chain of folders that each hold only the
    /// next folder is one row, `app/Domains`. `isUnversioned` marks a folder inside the UNVERSIONED group,
    /// which may share its path with a folder of the tracked tree.
    case folder(path: String, name: String, depth: Int, fileCount: Int, isUnversioned: Bool = false)
    case file(ReviewFile, depth: Int)
    /// The UNVERSIONED group, the last row of CHANGED FILES or of a project; its files are one level below it.
    /// `project` is the prefix of the project it belongs to, `nil` outside a copy of several.
    case unversioned(fileCount: Int, depth: Int = 0, project: String? = nil)
    /// A project with changed files, `vs <base>` and the lines its tracked files add and remove.
    case project(ReviewTreeProject, additions: Int, deletions: Int)

    /// The key of the group row and the prefix of the keys of the folders inside it; no git path holds NUL.
    package static let unversionedKey = "\u{0}unversioned"
    /// The prefix of the keys of the project rows.
    package static let projectKey = "\u{0}project\u{0}"

    /// The full path of the folder or file, the prefix of a project, empty for the group.
    package var path: String {
        switch self {
        case .folder(let path, _, _, _, _): path
        case .file(let file, _): file.path
        case .unversioned: ""
        case .project(let project, _, _): project.prefix
        }
    }

    /// What the cursor and folding keep: unique across the tracked tree, the groups, the folders in them and
    /// the projects.
    ///
    /// A tracked folder's or a file's key is its path.
    package var key: String {
        switch self {
        case .folder(let path, _, _, _, let isUnversioned):
            isUnversioned ? Self.unversionedKey + "/" + path : path
        case .file(let file, _): file.path
        case .unversioned(_, _, let project): project.map { Self.unversionedKey + "\u{0}" + $0 } ?? Self.unversionedKey
        case .project(let project, _, _): Self.projectKey + project.prefix
        }
    }

    /// What the row's menu and shortcuts work on.
    package var scope: ReviewScope {
        switch self {
        case .folder(let path, _, _, _, let isUnversioned):
            if isUnversioned { .unversionedFolder(path) } else { .folder(path) }
        case .file(let file, _): .file(file.path)
        case .unversioned(_, _, let project): project.map(ReviewScope.projectUnversioned) ?? .unversioned
        case .project(let project, _, _): .project(project.prefix)
        }
    }

    /// True for a row that folds: a folder, a group or a project.
    package var folds: Bool {
        if case .file = self { return false }
        return true
    }

    /// True for an UNVERSIONED group row, whose fold its owner keeps.
    package var isUnversionedGroup: Bool {
        if case .unversioned = self { return true }
        return false
    }

    /// The row for keyboard moves; a folder or a project is open unless its key is in `collapsed`, a group
    /// while `unversionedOpen`.
    package func node(collapsed: Set<String>, unversionedOpen: Bool = true) -> TreeNode {
        switch self {
        case .folder(_, _, let depth, _, _):
            TreeNode(depth: depth, isFolder: true, isExpanded: !collapsed.contains(key))
        case .file(_, let depth):
            TreeNode(depth: depth, isFolder: false, isExpanded: false)
        case .unversioned(_, let depth, _):
            TreeNode(depth: depth, isFolder: true, isExpanded: unversionedOpen)
        case .project:
            TreeNode(depth: 0, isFolder: true, isExpanded: !collapsed.contains(key))
        }
    }
}

/// The tree of changed files, nested by folder and compacted as in the compact view.
package nonisolated enum ReviewTree {
    /// Builds the rows of `files` as they are, folders before files at every level, leaving out what is
    /// inside folders whose keys are in `collapsed`.
    ///
    /// - Parameters:
    ///   - files: The files, each path starting with `prefix`.
    ///   - prefix: The folder of a project the files are in, `web/`: its folders start below it.
    ///   - collapsed: Keys of the closed folders.
    /// - Returns: The rows top to bottom.
    package static func rows(_ files: [ReviewFile], under prefix: String = "", collapsed: Set<String> = [])
        -> [ReviewTreeRow]
    {
        tree(files, depth: 0, prefix: prefix, collapsed: collapsed, isUnversioned: false)
    }

    /// Builds CHANGED FILES: the tree of tracked files, then the UNVERSIONED group with the untracked
    /// files one level below it while `unversionedOpen`; without untracked files there is no group.
    ///
    /// In a copy of several repositories each project with changed files is a row of its own, in the order
    /// of `projects`, with its tree and its group one level below it; a project without changes has no row.
    ///
    /// - Parameters:
    ///   - files: The changed files, untracked ones among them.
    ///   - projects: The projects of a copy of several repositories; fewer than two show no project rows.
    ///   - collapsed: Keys (``ReviewTreeRow/key``) of the closed folders and projects.
    ///   - unversionedOpen: True when the groups show their files.
    /// - Returns: The rows top to bottom.
    package static func groupedRows(
        _ files: [ReviewFile],
        projects: [ReviewTreeProject] = [],
        collapsed: Set<String> = [],
        unversionedOpen: Bool
    ) -> [ReviewTreeRow] {
        guard projects.count > 1 else {
            return group(files, of: nil, collapsed: collapsed, unversionedOpen: unversionedOpen)
        }
        var rows: [ReviewTreeRow] = []
        for project in projects {
            let own = files.filter { $0.projectPrefix == project.prefix }
            guard !own.isEmpty else { continue }
            let counts = ReviewFileGroups(own)
            let row = ReviewTreeRow.project(project, additions: counts.additions, deletions: counts.deletions)
            rows.append(row)
            guard !collapsed.contains(row.key) else { continue }
            rows += group(own, of: project.prefix, collapsed: collapsed, unversionedOpen: unversionedOpen)
        }
        return rows
    }

    /// The tracked tree of `files`, then their UNVERSIONED group: at the top, or one level below the project
    /// with the prefix `project`, its folders starting below the project's.
    private static func group(
        _ files: [ReviewFile],
        of project: String?,
        collapsed: Set<String>,
        unversionedOpen: Bool
    ) -> [ReviewTreeRow] {
        let depth = project == nil ? 0 : 1
        let prefix = project ?? ""
        let split = ReviewFileGroups(files)
        var rows = tree(split.tracked, depth: depth, prefix: prefix, collapsed: collapsed, isUnversioned: false)
        guard !split.unversioned.isEmpty else { return rows }
        rows.append(.unversioned(fileCount: split.unversioned.count, depth: depth, project: project))
        if unversionedOpen {
            rows += tree(split.unversioned, depth: depth + 1, prefix: prefix, collapsed: collapsed, isUnversioned: true)
        }
        return rows
    }

    private static func tree(
        _ files: [ReviewFile],
        depth: Int,
        prefix: String,
        collapsed: Set<String>,
        isUnversioned: Bool
    ) -> [ReviewTreeRow] {
        let root = ReviewFolder(name: "", path: String(prefix.dropLast()))
        for file in files { root.insert(file, below: prefix) }
        var rows: [ReviewTreeRow] = []
        root.flatten(into: &rows, depth: depth, collapsed: collapsed, isUnversioned: isUnversioned)
        return rows
    }

    /// The keys of every folder and project row of CHANGED FILES, inside the UNVERSIONED groups too: the keys
    /// Collapse all puts in `collapsed`.
    package static func folders(_ files: [ReviewFile], projects: [ReviewTreeProject] = []) -> Set<String> {
        Set(
            groupedRows(files, projects: projects, unversionedOpen: true).compactMap {
                switch $0 {
                case .folder, .project: $0.key
                case .file, .unversioned: nil
                }
            }
        )
    }

    /// Closes the folders of the UNVERSIONED group the first time they show, so opening the group does not
    /// bring a wall of untracked files; the folders on the way to `reveal` stay open.
    ///
    /// - Parameters:
    ///   - untracked: The untracked files, the group's content.
    ///   - keyPrefix: What goes before a folder's path in the keys of `collapsed`.
    ///   - reveal: The picked untracked file, if any.
    ///   - seen: Keys already decided; the user's later folding is not touched.
    ///   - collapsed: Keys of the closed folders.
    package static func foldNewFolders(
        of untracked: [ReviewFile],
        keyPrefix: String,
        reveal: String?,
        seen: inout Set<String>,
        collapsed: inout Set<String>
    ) {
        for row in folderRows(untracked) {
            guard case .folder(let path, _, _, _, _) = row, seen.insert(keyPrefix + path).inserted else { continue }
            if let reveal, reveal.hasPrefix(path + "/") { continue }
            collapsed.insert(keyPrefix + path)
        }
    }

    /// Opens the folders of the UNVERSIONED group on the way to the untracked file `path`.
    package static func revealFolders(
        to path: String,
        in untracked: [ReviewFile],
        keyPrefix: String,
        collapsed: inout Set<String>
    ) {
        for row in folderRows(untracked) {
            if case .folder(let folder, _, _, _, _) = row, path.hasPrefix(folder + "/") {
                collapsed.remove(keyPrefix + folder)
            }
        }
    }

    /// The rows of `files` built under each project's folder, as CHANGED FILES shows them.
    private static func folderRows(_ files: [ReviewFile]) -> [ReviewTreeRow] {
        Dictionary(grouping: files, by: \.projectPrefix).flatMap { prefix, files in rows(files, under: prefix) }
    }

    /// What Expand all and Collapse all can do with the shown `rows`.
    ///
    /// Expand all leaves the UNVERSIONED groups as they are, so a closed group gives it nothing to do; Collapse
    /// all closes an open group too.
    package static func folds(_ rows: [ReviewTreeRow], collapsed: Set<String>, unversionedOpen: Bool) -> TreeFolds {
        let folders = rows.filter {
            switch $0 {
            case .folder, .project: true
            case .file, .unversioned: false
            }
        }
        let canExpand = folders.contains { collapsed.contains($0.key) }
        let canCollapse =
            folders.contains { !collapsed.contains($0.key) }
            || (unversionedOpen && rows.contains(where: \.isUnversionedGroup))
        return TreeFolds(canExpand: canExpand, canCollapse: canCollapse)
    }

    /// Files in the order CHANGED FILES shows them: tracked ones in tree order, then the untracked ones; in a
    /// copy of several repositories so for each project in turn.
    package static func ordered(_ files: [ReviewFile], projects: [ReviewTreeProject] = []) -> [ReviewFile] {
        groupedRows(files, projects: projects, unversionedOpen: true).compactMap {
            if case .file(let file, _) = $0 { return file }
            return nil
        }
    }
}

/// The changed files split as CHANGED FILES groups them: tracked ones, and the untracked ones of the
/// UNVERSIONED group.
package nonisolated struct ReviewFileGroups: Sendable, Hashable {
    package var tracked: [ReviewFile]
    package var unversioned: [ReviewFile]

    package init(_ files: [ReviewFile]) {
        tracked = files.filter { $0.kind != .untracked }
        unversioned = files.filter { $0.kind == .untracked }
    }

    /// Lines added by the tracked files: the counts of the header and the target chip leave untracked
    /// files out.
    package var additions: Int { tracked.reduce(0) { $0 + $1.additions } }
    /// Lines removed by the tracked files.
    package var deletions: Int { tracked.reduce(0) { $0 + $1.deletions } }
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

    /// Puts `file` in its folder, its path read from below `prefix`.
    func insert(_ file: ReviewFile, below prefix: String) {
        var folder = self
        for part in file.path.dropFirst(prefix.count).split(separator: "/").dropLast().map(String.init) {
            let child =
                folder.folders[part]
                ?? ReviewFolder(name: part, path: folder.path.isEmpty ? part : folder.path + "/" + part)
            folder.folders[part] = child
            folder = child
        }
        folder.files.append(file)
    }

    func flatten(into rows: inout [ReviewTreeRow], depth: Int, collapsed: Set<String>, isUnversioned: Bool) {
        for child in folders.values.sorted(by: { Self.precedes($0.name, $1.name) }) {
            var shown = child
            var name = child.name
            while shown.files.isEmpty, shown.folders.count == 1, let only = shown.folders.values.first {
                shown = only
                name += "/" + only.name
            }
            let row = ReviewTreeRow.folder(
                path: shown.path,
                name: name,
                depth: depth,
                fileCount: shown.fileCount,
                isUnversioned: isUnversioned
            )
            rows.append(row)
            if !collapsed.contains(row.key) {
                shown.flatten(into: &rows, depth: depth + 1, collapsed: collapsed, isUnversioned: isUnversioned)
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
    /// The branch it goes into: the parent workspace's, else the main checkout's.
    package var target: String
    /// Where it goes, with the folder git merges in.
    package var into: MergeTarget
    /// Commits of the branch not in the target, newest first.
    package var commits: [Commit]
    package var fileCount: Int
    package var additions: Int
    package var deletions: Int
    /// Uncommitted changes of the target's folder: put aside during a merge into main, a refusal for a
    /// parent workspace.
    package var uncommittedInTarget: Int
    /// Why Merge does not run, `nil` when it can.
    package var refusal: MergeRefusal?
    /// The message of a merge commit, prefilled with ``ChildMergeMessage``; the Merge dialog edits it.
    package var message: String
    /// The message of the one commit a squash makes, titled after the session and ending with the task;
    /// the Merge dialog edits it while Squash is chosen.
    package var squashMessage = ""
    /// What the workspace was made to do; a squash commit ends with it.
    package var task: String?
    package var unsentNotes: Int
    /// Uncommitted files of the workspace, lost when it is deleted after the merge.
    package var uncommittedInWorkspace: [String]
    /// Tip of the workspace branch when the dialog opened; a squash deletes the branch only at this tip.
    package var tip: String?
    /// What the other worktrees of its linked workspace keep that the merge leaves out; `nil` when none.
    package var linkedWarning: String?
}

/// A file the merge stops on.
package nonisolated struct ConflictFile: Sendable, Hashable {
    package var path: String
    /// Conflicting places in the file, `nil` when unknown.
    package var conflicts: Int?
    /// True for an agent file (`CLAUDE.md`, `.claude/…`), which git does not merge: Drakkar carries it.
    package var isAgentFile = false
}

/// What the "Can't merge cleanly" dialog shows.
package struct ConflictFacts {
    package var workspace: WorkspaceModel
    package var branch: String
    package var target: String
    package var files: [ConflictFile]
    /// True when only uncommitted changes of ``folder`` are in the way.
    package var withUncommittedChanges: Bool
    /// The folder the merge ran in: the main checkout or the parent workspace.
    package var folder: URL
    /// The way the Merge dialog chose; Resolve myself rebases for Rebase and merges otherwise.
    package var way = MergeWay.mergeCommit
    /// Delete workspace after merge, as the Merge dialog left it.
    package var deleteAfter = false
    /// The Merge dialog's messages, which the merge after Resolve myself keeps.
    var message = ""
    var squashMessage = ""
    /// What Resolve myself asks before it starts, `nil` while it asks nothing.
    package var resolveFirst: ResolveFirst?
    /// The project of a workspace of several repositories whose merge stopped, `web`; `nil` for a workspace
    /// of one.
    package var project: String?
    /// The workspace of several repositories ``workspace`` is a project of; `nil` for a workspace of one.
    package var group: WorkspaceModel?
    /// The projects of that workspace merged before this one stopped and put back since: `api`.
    package var putBack: [String] = []
    /// The projects of that workspace with commits the merge never reached: `api`.
    package var notMerged: [String] = []
}

/// The agent-file edits a Delete loses with one worktree, not carried to its base: git holds none of
/// them, so they go with its folder.
package struct LostAgentFiles: Hashable {
    /// The worktree that holds them.
    package var worktree: URL
    /// Its name, as the rows name it: `agent-7c02`, `ws-4`.
    package var name: String
    /// True for the worktree the user deletes, which the row does not name.
    package var isTarget: Bool
    /// The edits, never none.
    package var edits: AgentFileEdits
    /// The name of the checkout they were not carried to: `main`, `ws-4`.
    package var base: String

    /// The row's words for these edits, before their paths.
    ///
    /// `2 synced files not carried to main`, `2 synced files in agent-7c02 not carried to ws-4`,
    /// `Synced files could not be read`, `Synced files in agent-7c02 could not be read`.
    package var summary: String {
        let place = isTarget ? "" : " in \(name)"
        guard let count = edits.count else { return "Synced files\(place) could not be read" }
        return ReviewNaming.plural(count, "synced file", "synced files") + "\(place) not carried to \(base)"
    }

    /// The edited files' paths; empty when they could not be read.
    package var paths: [String] {
        if case .files(let paths) = edits { paths } else { [] }
    }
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
    /// The workspace itself as the removal sees it: what keeps it busy, its work, its branch.
    package var removed: RemovedWorktree
    /// Agents' copies and other worktrees removed with it, deepest first.
    package var children: [RemovedWorktree]
    /// The project's teardown command, run in the workspace right before its folder goes; `nil` without one.
    package var teardown: String?
    /// The linked workspace the workspace belongs to, `nil` for an ordinary one: Delete then offers
    /// Delete both and Unlink.
    package var link: WorkspaceLink?
    /// The link's members in other projects that git still lists, as Delete both would remove them.
    package var linkedMembers: [LinkedRemoval]
    /// What Delete does unless the user picks otherwise: the branch as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// What was read, for the check before anything is removed.
    var snapshot: RemovalSnapshot
    /// The agent-file edits the removal loses, the worktrees inside first, which "Delete this work too"
    /// must agree to; empty when it loses none (a merged worktree's are carried first).
    package var lostAgentFiles: [LostAgentFiles] = []

    /// The agent-file edits of the worktrees in the workspace's own repository: those a removal of its
    /// ``snapshot`` alone loses, without the link's other members.
    var ownLostAgentFiles: [LostAgentFiles] {
        let own = Set(snapshot.members.map { PathKey.normalized($0.path) })
        return lostAgentFiles.filter { own.contains(PathKey.normalized($0.worktree)) }
    }

    /// Commits `Delete the branch too` would lose: the branch's commits on no other branch and not on origin.
    package var lostWithBranch: Int { removed.uniqueCommits }

    /// What agents of this Drakkar left running in the worktrees of its own repository, which Delete
    /// stops first without asking.
    package var stoppedFirst: [(pid: Int32, name: String)] { snapshot.leftBehind }

    /// True when the workspace is at the tip a squash merge took: "when merged" deletes its branch
    /// with `-D`, and only its own; the members of a link keep their branch unless merged or ticked.
    package var isSquashedAtTip: Bool { snapshot.squashedAtTip }

    /// What the removal needs before it can run with ``defaultChoice``.
    package var outcome: DeleteOutcome { outcome(for: defaultChoice) }

    /// Returns what the removal needs before it can run with `choice`.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        snapshot.outcome(choice)
    }

    /// Returns what Delete both needs before it can run with `choice`: every member's confirmations in
    /// one summary, this workspace's last; blocked when any member is.
    package func outcomeDeletingBoth(for choice: RemovalChoice) -> DeleteOutcome {
        var merged: RemovalSummary?
        for outcome in linkedMembers.map({ $0.outcome(for: choice) }) + [outcome(for: choice)] {
            switch outcome {
            case .ready:
                continue
            case .blocked:
                return outcome
            case .needsConfirmation(let summary):
                guard var combined = merged else {
                    merged = summary
                    continue
                }
                combined.entries += summary.entries
                combined.losesWork = combined.losesWork || summary.losesWork
                combined.isBusy = combined.isBusy || summary.isBusy
                merged = combined
            }
        }
        return merged.map(DeleteOutcome.needsConfirmation) ?? .ready
    }

    /// Returns the agent-file edits these facts lose that `old`, the facts the dialog showed, did not,
    /// `nil` when there are none: the user has not agreed to lose them.
    func agentFilesChange(since old: DeleteFacts) -> String? {
        for lost in lostAgentFiles {
            let key = PathKey.normalized(lost.worktree)
            let before = old.lostAgentFiles.first { PathKey.normalized($0.worktree) == key }
            guard let count = lost.edits.count else {
                if before?.edits == .unreadable { continue }
                return "Synced files of \(lost.name) could not be read."
            }
            let shown = Set(before?.paths ?? [])
            let added = lost.paths.filter { !shown.contains($0) }
            if !added.isEmpty { return "New synced-file edits in \(lost.name): " + added.joined(separator: ", ") }
            if count > before?.edits.count ?? 0 { return "\(lost.name) has new synced-file edits." }
        }
        return nil
    }

    /// Returns `choice` agreeing to lose the workspace's own uncommitted files when the worktrees inside
    /// it lose nothing: the Merge dialog and the first Delete dialog list those files and nothing else.
    func confirmingOwnWork(_ choice: RemovalChoice) -> RemovalChoice {
        guard case .needsConfirmation(let summary) = outcome(for: choice) else { return choice }
        var confirmed = choice
        confirmed.confirmedLosingWork = summary.entries.allSatisfy { entry in
            entry.isTarget || (entry.uncommittedFiles == 0 && entry.lostCommits == 0)
        }
        return confirmed
    }
}

/// Another project's member of a linked workspace, as Delete both would remove it: by the rules of
/// its own repository, against its own base.
package struct LinkedRemoval {
    /// Root of the member's project.
    package var projectRoot: URL
    /// The branch its work is measured against, the base it was made from.
    package var base: String
    /// The member's worktree as the removal sees it.
    package var removed: RemovedWorktree
    /// Agents' copies and other worktrees removed with it, deepest first.
    package var children: [RemovedWorktree]
    /// Its project's teardown command, run in the worktree right before its folder goes; `nil` without one.
    package var teardown: String?
    /// The agent of its tab when its project is open, `nil` without one.
    package var agent: AgentKind?
    /// True while that agent works or waits.
    package var agentBusy: Bool
    var snapshot: RemovalSnapshot

    /// The repository's folder name, such as `frontend`.
    package var repository: String { projectRoot.standardizedFileURL.lastPathComponent }

    /// What agents of this Drakkar left running in its worktrees, which Delete stops first without asking.
    package var stoppedFirst: [(pid: Int32, name: String)] { snapshot.leftBehind }

    /// Returns what removing this member needs before it can run with `choice`.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        snapshot.outcome(choice)
    }
}

/// What Delete does with a linked workspace.
package enum LinkedDeleteAction: Sendable, Hashable {
    /// Every member goes, each by the rules of its repository, and the link with them.
    case deleteBoth
    /// Only the link goes: every member stays as an ordinary workspace.
    case unlink
}

/// One worktree a Delete removes, with what removing it costs.
package nonisolated struct RemovedWorktree: Sendable, Hashable {
    package var path: URL
    package var kind: WorktreeKind
    package var branch: String?
    /// The lock git keeps on it; Delete clears it with `git worktree unlock`.
    package var lock: WorktreeLock?
    /// True when its folder is already gone: only git's entry is dropped.
    package var isMissing: Bool
    /// What keeps it busy; the workspace's own tabs are left out, they close with it.
    package var busy: [BusyReason]
    /// Uncommitted files, untracked ones included, nested worktrees left out.
    package var uncommitted: [String]
    /// Commits on no other branch and not on origin; for a detached HEAD, the commits not in the main branch.
    package var uniqueCommits: Int
    /// True when its branch is in the main branch, so `git branch -d` deletes it.
    package var mergedIntoBase: Bool
    /// Tip of its branch, or its HEAD when detached.
    package var head: String?

    /// Folder name, such as `agent-7c02`.
    package var name: String { path.lastPathComponent }
    /// True when something other than a dead Claude lock holds it.
    package var isBusy: Bool { busy.contains(where: \.needsConfirmation) }
}

/// What a Delete needs before it runs.
package nonisolated enum DeleteOutcome: Sendable, Hashable {
    /// Nothing is lost and nothing is busy: Delete runs as is.
    case ready
    /// Work would be lost or a worktree is busy; the summary lists each and the user confirms.
    case needsConfirmation(RemovalSummary)
    /// The removal cannot be planned; the text says why.
    case blocked(String)
}

/// What the Rollback Changes dialog shows.
package struct RollbackFacts {
    package var workspace: WorkspaceModel
    /// The copy's name in the title: your branch, or the workspace.
    package var name: String
    /// The files with uncommitted changes, untracked ones left out, in tree order.
    package var files: [ReviewFile]
    /// Paths checked when the dialog opens.
    package var checked: Set<String>
    /// What the files go back to: `HEAD`, as Rollback only discards uncommitted changes.
    package var revision: String
    /// Short hash of the last commit, `nil` before the first one.
    package var head: String?
    /// Status of the workspace's agent while it works or waits: it may write the files again.
    package var busyAgent: AgentStatus?
    /// Uncommitted changes of the listed files when the dialog opened, by path; a file changed since
    /// is not rolled back.
    package var shown: [String: FileDiff]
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
    /// The name offered for a `ws-N` branch that is not pushed yet; `nil` once it has a name.
    package var proposal: BranchProposal?
    /// What the other worktrees of its linked workspace keep that the pull request leaves out; `nil`
    /// when none.
    package var linkedWarning: String?
}

/// The name offered for a workspace branch that has none yet (`ws-N`) before its first push.
package nonisolated struct BranchProposal: Sendable, Hashable {
    /// The branch as it is now, such as `ws-4`.
    package var current: String
    /// Branch type from Settings, such as `feature`; `nil` when Settings list none.
    package var type: String?
    /// Slug of the session title, or the current name without a title.
    package var name: String
    /// The session title the name comes from.
    package var sessionTitle: String?

    /// The full name: `feature/login-redirect`.
    package var branch: String { BranchName.compose(type: type, name: name) }
}

/// Whether a name can be a workspace branch here and on origin.
package nonisolated enum PushNameCheck: Sendable, Hashable {
    case free
    /// Git would not accept it as a branch name, or nothing is left of it.
    case invalid
    /// It is the main branch's name.
    case mainBranch
    /// A local branch has it already; `suggestion` is free in both places.
    case takenLocally(suggestion: String?)
    /// origin has a branch with it already; `suggestion` is free in both places.
    case takenOnOrigin(suggestion: String?)

    /// One sentence on why the name cannot be used, `nil` when it can.
    package func problem(for name: String) -> String? {
        switch self {
        case .free: nil
        case .invalid: "Git does not accept \(name) as a branch name."
        case .mainBranch: "\(name) is the main branch."
        case .takenLocally: "A local branch \(name) exists already."
        case .takenOnOrigin: "origin already has a branch \(name)."
        }
    }
}

/// A dialog Review shows over the window.
package enum ReviewDialog {
    case merge(MergeFacts)
    case conflict(ConflictFacts)
    /// The files a merge or rebase of the target into the workspace stopped on, resolved one by one.
    case conflicts(ConflictsFacts)
    case delete(DeleteFacts)
    case rollback(RollbackFacts)
    case trash(TrashFacts)
    case pullRequest(PullRequestFacts)
    /// Merge of a workspace of several repositories: every project with commits, all or none.
    case groupMerge(GroupMergeFacts)
    /// Create pull requests of a workspace of several repositories: one per project with commits.
    case groupPullRequest(GroupPullRequestFacts)
}

/// What Undo on a Delete notice brings back.
package nonisolated struct DeleteUndo: Sendable, Hashable {
    /// The trash batch of the Delete.
    package var batch: UUID
    /// The deleted worktree's name, for the notice when Undo fails.
    package var name: String
    /// True when the project's teardown waits for the purge: Undo brings back what it would clean up.
    package var teardownWaits = false

    package init(batch: UUID, name: String) {
        self.batch = batch
        self.name = name
    }
}

/// What a failed teardown printed, for Show full output on the Deleted notice.
package nonisolated struct TeardownOutput: Sendable, Hashable {
    /// The workspace it ran in.
    package var workspace: String
    /// The last lines it printed, stdout then stderr.
    package var text: String
}

/// A notice Review shows at the bottom right of the window.
package nonisolated enum ReviewNotice: Sendable, Hashable {
    /// Push branch went through; `linkedWarning` says what the other worktrees of its linked workspace
    /// keep that the push left out.
    case pushed(remoteBranch: String, localBranch: String, workspace: URL, linkedWarning: String?)
    case pullRequestOpened(number: Int, url: URL, remoteBranch: String, base: String, isDraft: Bool)
    /// A clean merge; `stash` names the stash commit when the uncommitted changes could not come back.
    /// `target` is the branch it went into. `undo` brings back a workspace the merge deleted into the
    /// trash, as Undo of a Delete does; the merge stays. `nil` when nothing was deleted or the folders
    /// were erased. `agentFiles` counts the agent files the merge carried into the target.
    /// `deletesAfterTurn` when the workspace's own agent merged it with delete: it goes once that agent's
    /// turn ends.
    case merged(
        name: String,
        target: String,
        commits: Int,
        files: Int,
        workspaceDeleted: Bool,
        stash: String?,
        undo: DeleteUndo? = nil,
        agentFiles: Int = 0,
        deletesAfterTurn: Bool = false
    )
    case failure(title: String, detail: String)
    /// A merge went through and kept its workspace: agent-file edits a carry left, or files it could not
    /// read, would have gone with the folder. Open in Review shows `workspace`, the worktree that holds
    /// them (the merged one, or a copy inside it), at `file` when one is known.
    case keptAgentFiles(title: String, detail: String, workspace: URL, file: String?)
    /// Delete went through: `ws-3 deleted`, or with something to tell, such as a branch that stays or why
    /// the teardown won't run at the purge; `teardownFailed` when the project's teardown ran and failed
    /// because the folder was erased instead of trashed, `output` what that teardown printed (`nil` when
    /// it printed nothing). `undo` is `nil` when the folders were erased, not trashed.
    case deleted(title: String, detail: String, teardownFailed: Bool, output: TeardownOutput?, undo: DeleteUndo?)
    /// Blocks of changes went back: `Change rolled back`, `daemon/conn.py · lines 52–53 as in HEAD`.
    case rolledBack(title: String, detail: String)
    /// Nothing was rolled back: the file changed on disk since its diff was shown; the diff reloads.
    case changedOnDisk(path: String)
    /// Merge, Push or pull requests of a workspace of several repositories: a line per project, Retry for
    /// what failed.
    case groupFinished(GroupFinishReport)
}
