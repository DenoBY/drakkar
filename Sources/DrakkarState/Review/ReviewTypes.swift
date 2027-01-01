import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Services Review needs beyond the project's: reading files of a working copy, moving them to the Trash,
/// rolling back blocks of changes, reading where Push sends a branch and keeping notes between launches.
///
/// The files are those of the project ``serving(project:)`` names, which their machine keeps the calls in.
package nonisolated struct ReviewServices: Sendable {
    /// Each takes a file and the root of the project it serves, `nil` before ``serving(project:)``.
    private let trashing: @Sendable (URL, URL?) async throws -> Void
    private let reading: @Sendable (URL, URL?) async throws -> Data?
    private let sizing: @Sendable (URL, URL?) async throws -> Int?
    private var project: URL?
    /// Rolls blocks of changes of a file back: ``BlockRollbacker/rollBack(_:)``.
    package var rollBackBlocks: @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome
    /// Upstream, remotes and push config, which Push follows as the Push window does.
    package var details: any GitDetails
    /// Keeps notes and drafts for the next launch; `nil` keeps them only while Drakkar runs.
    package var notes: (any ReviewNotesStore)?

    /// Creates the services; the file calls take a file and the root of its project.
    ///
    /// - Parameters:
    ///   - trash: Moves a file of a working copy to the Trash.
    ///   - readFile: Reads a file of a working copy, `nil` when there is none.
    ///   - fileSize: The size in bytes of a file of a working copy, `nil` when it is not known.
    ///   - rollBackBlocks: Rolls blocks of changes of a file back.
    ///   - details: Upstream, remotes and push config.
    ///   - notes: Keeps notes and drafts for the next launch.
    package init(
        trash: @escaping @Sendable (_ file: URL, _ project: URL?) async throws -> Void,
        readFile: @escaping @Sendable (_ file: URL, _ project: URL?) async throws -> Data?,
        fileSize: @escaping @Sendable (_ file: URL, _ project: URL?) async throws -> Int?,
        rollBackBlocks: @escaping @Sendable (BlockRollbackRequest) async throws -> BlockRollbackOutcome,
        details: any GitDetails,
        notes: (any ReviewNotesStore)? = nil
    ) {
        trashing = trash
        reading = readFile
        sizing = fileSize
        self.rollBackBlocks = rollBackBlocks
        self.details = details
        self.notes = notes
    }

    /// The same services for the files of the project at `root`.
    package func serving(project root: URL) -> ReviewServices {
        var services = self
        services.project = root
        return services
    }

    /// Moves a file of a working copy to the Trash.
    package func trash(_ file: URL) async throws {
        try await trashing(file, project)
    }

    /// Reads a file of a working copy, `nil` when there is none.
    package func readFile(_ file: URL) async throws -> Data? {
        try await reading(file, project)
    }

    /// The size in bytes of a file of a working copy, `nil` when it is not known.
    package func fileSize(_ file: URL) async throws -> Int? {
        try await sizing(file, project)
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

/// A project of a copy of several repositories in the header's project picker: `api  +38 −6`.
package nonisolated struct ReviewProjectChoice: Sendable, Hashable {
    package var name: String
    /// Where its files' paths start: `api/`, empty for the root's own repository.
    package var prefix: String
    /// Lines its tracked files add in the comparison shown.
    package var additions: Int
    /// Lines its tracked files remove.
    package var deletions: Int

    package init(name: String, prefix: String, additions: Int, deletions: Int) {
        self.name = name
        self.prefix = prefix
        self.additions = additions
        self.deletions = deletions
    }
}

package nonisolated struct ReviewCompareLabel: Sendable, Hashable {
    /// The branch of the copy shown: `feature/payments`.
    package var branch: String
    /// The base it is compared with: `main`, or `base` while the projects shown have different ones.
    package var base: String
    /// Why the base is what it is, after its name: `(parent)`.
    package var note: String?
    package var opensBaseList: Bool
    package var isSwapped: Bool
    /// Each project's base while they differ: `api vs main · web vs develop`.
    package var hint: String?

    package init(
        branch: String,
        base: String,
        note: String? = nil,
        opensBaseList: Bool,
        isSwapped: Bool = false,
        hint: String? = nil
    ) {
        self.branch = branch
        self.base = base
        self.note = note
        self.opensBaseList = opensBaseList
        self.isSwapped = isSwapped
        self.hint = hint
    }

    package var sides: (shown: String, other: String) { isSwapped ? (base, branch) : (branch, base) }

    package var names: String { "\(sides.shown) \(opensBaseList ? "⇄" : "vs") \(sides.other)" }

    package var swapHint: String { "Show the changes of \(sides.other)" }

    /// The base a found base's label names and the note after it: `vs fix-reattach (parent)` → `fix-reattach` and
    /// `(parent)`; `branch` alone without a label.
    package static func split(_ label: String?, branch: String) -> (base: String, note: String?) {
        guard var text = label else { return (branch, nil) }
        if text.hasPrefix("vs ") { text.removeFirst("vs ".count) }
        guard text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) else { return (text, nil) }
        return (String(text[..<open.lowerBound]), String(text[text.index(after: open.lowerBound)...]))
    }
}

package nonisolated struct ReviewAheadOfCopy: Sendable, Hashable {
    package var title: String
    package var detail: String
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
/// heads its own tracked folders and files, or its own untracked ones inside the group.
package nonisolated enum ReviewTreeRow: Sendable, Hashable {
    /// A folder; `path` is its full path, `name` the shown name: a chain of folders that each hold only the
    /// next folder is one row, `app/Domains`. `isUnversioned` marks a folder inside the UNVERSIONED group,
    /// which may share its path with a folder of the tracked tree.
    case folder(path: String, name: String, depth: Int, fileCount: Int, isUnversioned: Bool = false)
    case file(ReviewFile, depth: Int)
    /// The UNVERSIONED group, the last row of CHANGED FILES; its files, or in a copy of several repositories
    /// the rows of their projects, are one level below it. `project` is the prefix of the one project picked
    /// among several, `nil` for the group of the whole copy.
    case unversioned(fileCount: Int, depth: Int = 0, project: String? = nil)
    /// A project with changed tracked files, `vs <base>` and the lines its tracked files add and remove.
    case project(ReviewTreeProject, additions: Int, deletions: Int)
    /// A project with untracked files inside the UNVERSIONED group of a copy of several repositories: no base
    /// and no counts, which belong to tracked files; it folds apart from the project's row above.
    case unversionedProject(ReviewTreeProject)

    /// The key of the group row and the prefix of the keys of the folders inside it; no git path holds NUL.
    package static let unversionedKey = "\u{0}unversioned"
    /// The prefix of the keys of the project rows.
    package static let projectKey = "\u{0}project\u{0}"

    /// The key of the row of the project with the prefix `prefix` inside the UNVERSIONED group.
    package static func unversionedProjectKey(_ prefix: String) -> String {
        unversionedKey + "\u{0}" + prefix
    }

    /// The full path of the folder or file, the prefix of a project, empty for the group.
    package var path: String {
        switch self {
        case .folder(let path, _, _, _, _): path
        case .file(let file, _): file.path
        case .unversioned: ""
        case .project(let project, _, _), .unversionedProject(let project): project.prefix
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
        case .unversioned(_, _, let project): project.map(Self.unversionedProjectKey) ?? Self.unversionedKey
        case .project(let project, _, _): Self.projectKey + project.prefix
        case .unversionedProject(let project): Self.unversionedProjectKey(project.prefix)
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
        case .unversionedProject(let project): .projectUnversioned(project.prefix)
        }
    }

    /// True for a row that folds: a folder, a group or a project.
    package var folds: Bool {
        if case .file = self { return false }
        return true
    }

    /// True for an UNVERSIONED group row, whose fold its owner keeps.
    package var isUnversionedGroup: Bool {
        unversionedGroup != nil
    }

    /// For an UNVERSIONED group row, what names it among the open groups: its project's prefix, empty outside
    /// a copy of several repositories; `nil` for any other row.
    package var unversionedGroup: String? {
        if case .unversioned(_, _, let project) = self { return project ?? "" }
        return nil
    }

    /// The row for keyboard moves.
    ///
    /// A folder or a project is open unless its key is in `collapsed`, a group while it is in `openUnversioned`
    /// (``unversionedGroup``). The cursor passes over a group, which a click folds and does not select.
    package func node(collapsed: Set<String>, openUnversioned: Set<String>) -> TreeNode {
        switch self {
        case .folder(_, _, let depth, _, _):
            TreeNode(depth: depth, isFolder: true, isExpanded: !collapsed.contains(key))
        case .file(_, let depth):
            TreeNode(depth: depth, isFolder: false, isExpanded: false)
        case .unversioned(_, let depth, let project):
            TreeNode(
                depth: depth,
                isFolder: true,
                isExpanded: openUnversioned.contains(project ?? ""),
                isSelectable: false
            )
        case .project:
            TreeNode(depth: 0, isFolder: true, isExpanded: !collapsed.contains(key))
        case .unversionedProject:
            TreeNode(depth: 1, isFolder: true, isExpanded: !collapsed.contains(key))
        }
    }
}

/// The tree of changed files, nested by folder, a chain of single folders compacted into one row.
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
    /// files one level below it while it is open; without untracked files there is no group.
    ///
    /// In a copy of several repositories each project with changed tracked files is a row of its own, in the
    /// order of `projects`, with its tree one level below it; then one UNVERSIONED group holds a row for each
    /// project with untracked files, in the same order, with its files one level below that. A project shows
    /// only in the sections it has files in. One project picked among several has no row: its tree and its
    /// group start at its folder.
    ///
    /// - Parameters:
    ///   - files: The changed files, untracked ones among them.
    ///   - projects: The projects of a copy of several repositories; one shows its files from its folder
    ///     without a row, none shows them from the copy's.
    ///   - collapsed: Keys (``ReviewTreeRow/key``) of the closed folders and projects.
    ///   - openUnversioned: The groups that show their files (``ReviewTreeRow/unversionedGroup``): the
    ///     prefix of the one project picked among several, else empty.
    /// - Returns: The rows top to bottom.
    package static func groupedRows(
        _ files: [ReviewFile],
        projects: [ReviewTreeProject] = [],
        collapsed: Set<String> = [],
        openUnversioned: Set<String>
    ) -> [ReviewTreeRow] {
        if projects.isEmpty {
            return group(files, of: nil, depth: 0, collapsed: collapsed, isOpen: openUnversioned.contains(""))
        }
        if let only = projects.first, projects.count == 1 {
            let own = files.filter { $0.projectPrefix == only.prefix }
            let isOpen = openUnversioned.contains(only.prefix)
            return group(own, of: only.prefix, depth: 0, collapsed: collapsed, isOpen: isOpen)
        }
        var rows: [ReviewTreeRow] = []
        var untracked: [(project: ReviewTreeProject, files: [ReviewFile])] = []
        for project in projects {
            let own = ReviewFileGroups(files.filter { $0.projectPrefix == project.prefix })
            if !own.unversioned.isEmpty { untracked.append((project, own.unversioned)) }
            guard !own.tracked.isEmpty else { continue }
            let row = ReviewTreeRow.project(project, additions: own.additions, deletions: own.deletions)
            rows.append(row)
            guard !collapsed.contains(row.key) else { continue }
            rows += tree(own.tracked, depth: 1, prefix: project.prefix, collapsed: collapsed, isUnversioned: false)
        }
        guard !untracked.isEmpty else { return rows }
        rows.append(.unversioned(fileCount: untracked.reduce(0) { $0 + $1.files.count }))
        guard openUnversioned.contains("") else { return rows }
        for (project, files) in untracked {
            let row = ReviewTreeRow.unversionedProject(project)
            rows.append(row)
            guard !collapsed.contains(row.key) else { continue }
            rows += tree(files, depth: 2, prefix: project.prefix, collapsed: collapsed, isUnversioned: true)
        }
        return rows
    }

    /// The tracked tree of `files`, then their UNVERSIONED group, with its files while `isOpen`, `depth` levels
    /// down: of the copy, or of the project with the prefix `project`, its folders starting below the project's.
    private static func group(
        _ files: [ReviewFile],
        of project: String?,
        depth: Int,
        collapsed: Set<String>,
        isOpen: Bool
    ) -> [ReviewTreeRow] {
        let prefix = project ?? ""
        let split = ReviewFileGroups(files)
        var rows = tree(split.tracked, depth: depth, prefix: prefix, collapsed: collapsed, isUnversioned: false)
        guard !split.unversioned.isEmpty else { return rows }
        rows.append(.unversioned(fileCount: split.unversioned.count, depth: depth, project: project))
        if isOpen {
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
            groupedRows(files, projects: projects, openUnversioned: everyGroup(projects)).compactMap {
                switch $0 {
                case .folder, .project, .unversionedProject: $0.key
                case .file, .unversioned: nil
                }
            }
        )
    }

    /// Opens the folders of the UNVERSIONED group on the way to the untracked file `path`.
    package static func revealFolders(
        to path: String,
        in untracked: [ReviewFile],
        keyPrefix: String,
        collapsed: inout Set<String>
    ) {
        for row in folderRows(untracked) {
            if case .folder(let folder, _, _, _, _) = row, PathKey.isStrictlyInside(path, folder) {
                collapsed.remove(keyPrefix + folder)
            }
        }
    }

    /// The rows of `files` built under each project's folder, as CHANGED FILES shows them.
    private static func folderRows(_ files: [ReviewFile]) -> [ReviewTreeRow] {
        Dictionary(grouping: files, by: \.projectPrefix).flatMap { prefix, files in rows(files, under: prefix) }
    }

    /// Every UNVERSIONED group, as ``groupedRows(_:projects:collapsed:openUnversioned:)`` names them.
    private static func everyGroup(_ projects: [ReviewTreeProject]) -> Set<String> {
        Set(projects.map(\.prefix)).union([""])
    }

    /// What Expand all and Collapse all can do with the shown `rows`.
    ///
    /// Expand all leaves the UNVERSIONED groups as they are, so a closed group gives it nothing to do; Collapse
    /// all closes an open group too.
    package static func folds(_ rows: [ReviewTreeRow], collapsed: Set<String>, openUnversioned: Set<String>)
        -> TreeFolds
    {
        let folders = rows.filter {
            switch $0 {
            case .folder, .project, .unversionedProject: true
            case .file, .unversioned: false
            }
        }
        let canExpand = folders.contains { collapsed.contains($0.key) }
        let canCollapse =
            folders.contains { !collapsed.contains($0.key) }
            || rows.contains { $0.unversionedGroup.map(openUnversioned.contains) == true }
        return TreeFolds(canExpand: canExpand, canCollapse: canCollapse)
    }

    /// Files in the order CHANGED FILES shows them: tracked ones in tree order, then the untracked ones; in a
    /// copy of several repositories the tracked ones project by project, then the untracked ones so.
    package static func ordered(_ files: [ReviewFile], projects: [ReviewTreeProject] = []) -> [ReviewFile] {
        groupedRows(files, projects: projects, openUnversioned: everyGroup(projects)).compactMap {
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
    /// Lines of the file in the working copy, or in the commit shown; `nil` when unknown (binary, unreadable).
    package var newFileLines: [String]?
    /// The commit the file is shown from, `nil` for the copy's own changes.
    package var commit: String?
    /// The versions of a changed image or PDF, shown in place of its lines; `nil` for any other file.
    package var pictures: ReviewPictures?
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
    /// Uncommitted changes of the target's folder: put aside during a merge into main when the merge meets
    /// them (`MergeStashReason`), a refusal for a parent workspace.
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
    /// The files open in the editor with edits not on disk in the workspace, lost when it is deleted after the merge.
    package var unsavedInWorkspace: [UnsavedFile] = []
    /// Tip of the workspace branch when the dialog opened; a squash deletes the branch only at this tip.
    package var tip: String?
    /// The key of what this Mac's host read (``MergeDialogFacts/key``), which the merge the user confirms carries.
    var key: String
}

extension MergeFacts {
    /// The facts this Mac's host read of `workspace`, with what only the window knows.
    init(read: MergeDialogFacts, of workspace: WorkspaceModel, unsentNotes: Int, unsaved: [UnsavedFile] = []) {
        self.init(
            workspace: workspace,
            branch: read.branch,
            target: read.into.branch,
            into: read.into,
            commits: read.commits,
            fileCount: read.fileCount,
            additions: read.additions,
            deletions: read.deletions,
            uncommittedInTarget: read.uncommittedInTarget,
            refusal: read.refusal,
            message: read.message,
            squashMessage: read.squashMessage,
            task: read.task,
            unsentNotes: unsentNotes,
            uncommittedInWorkspace: read.uncommittedInWorkspace,
            unsavedInWorkspace: unsaved,
            tip: read.tip,
            key: read.key
        )
    }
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

/// A file open in the editor whose edits are not on disk: a removal of its copy loses them.
package struct UnsavedFile: Hashable, Sendable {
    /// The editor's document.
    package var id: UUID
    /// Root of the copy the file is in.
    package var copy: URL
    /// Its path in the copy.
    package var path: String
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
    /// What Delete does unless the user picks otherwise: the branch as Settings say, nothing confirmed.
    package var defaultChoice: RemovalChoice
    /// What was read, for the check before anything is removed.
    var snapshot: RemovalSnapshot
    /// The agent-file edits the removal loses, the worktrees inside first, which "Delete this work too"
    /// must agree to; empty when it loses none (a merged worktree's are carried first).
    package var lostAgentFiles: [LostAgentFiles] = []
    /// The files open in the editor with edits not on disk in the worktrees it removes, which "Delete this work too"
    /// must agree to.
    package var unsavedFiles: [UnsavedFile] = []
    /// Why the dialog's Save left some of them unsaved, `nil` when it wrote them all or did not run.
    package var unsavedFailure: String?
    /// The key of what this Mac's host read for the dialog, which a Delete the user confirms carries; `nil` for facts
    /// the window read itself (an agent's copy, an external worktree).
    var hostKey: String?

    /// Commits `Delete the branch too` would lose: those of the branch and of the agents' copies inside,
    /// whose branches go with it, on no other branch and not on origin.
    package var lostWithBranch: Int { snapshot.lostWithBranch }

    /// What agents of this Drakkar left running in the worktrees of its own repository, which Delete
    /// stops first without asking.
    package var stoppedFirst: [(pid: Int32, name: String)] { snapshot.leftBehind }

    /// True when the workspace is at the tip a squash merge took: "when merged" deletes its branch
    /// with `-D`, and only its own.
    package var isSquashedAtTip: Bool { snapshot.squashedAtTip }

    /// True when the branch is in the main branch, or at the tip a squash merge took: it goes as Settings say.
    package var isBranchMerged: Bool { removed.mergedIntoBase || isSquashedAtTip }

    /// What the removal needs before it can run with ``defaultChoice``.
    package var outcome: DeleteOutcome { outcome(for: defaultChoice) }

    /// Returns what the removal needs before it can run with `choice`.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        snapshot.outcome(choice)
    }

    /// Returns `choice` agreeing to lose the workspace's own uncommitted files when nothing else is lost
    /// (``RemovalSnapshot/confirmingOwnWork(_:)``): the Merge dialog and the first Delete dialog list those files
    /// and nothing else.
    func confirmingOwnWork(_ choice: RemovalChoice) -> RemovalChoice {
        snapshot.confirmingOwnWork(choice)
    }
}

/// A project's worktree of a workspace of a folder of several repositories, as its Delete removes it: by the
/// rules of its own repository, against its own base.
package struct ProjectRemoval {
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

    /// Commits the branch tick loses in this project: those of its branch and of the agents' copies inside.
    package var lostWithBranch: Int { snapshot.lostWithBranch }

    /// What agents of this Drakkar left running in its worktrees, which Delete stops first without asking.
    package var stoppedFirst: [(pid: Int32, name: String)] { snapshot.leftBehind }

    /// Returns what removing this member needs before it can run with `choice`.
    package func outcome(for choice: RemovalChoice) -> DeleteOutcome {
        snapshot.outcome(choice)
    }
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

/// A branch the base list offers.
package nonisolated struct BaseBranch: Sendable, Hashable {
    package var name: String
    package var isRemote: Bool
}

/// The base list under "vs": the base compared with, the found one with where it comes from, and the other
/// branches.
package nonisolated struct ReviewBaseList: Sendable, Hashable {
    package var current: String
    package var found: ReviewBase?
    package var branches: [BaseBranch]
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
    /// A local branch has it already; `suggestion` is free in both places. `project` names the project of a
    /// workspace of several repositories that has it, `nil` for a workspace of one.
    case takenLocally(suggestion: String?, project: String? = nil)
    /// origin has a branch with it already; `suggestion` is free in both places. `project` names the project
    /// of a workspace of several repositories whose origin has it, `nil` for a workspace of one.
    case takenOnOrigin(suggestion: String?, project: String? = nil)

    /// One sentence on why the name cannot be used, `nil` when it can.
    package func problem(for name: String) -> String? {
        switch self {
        case .free: nil
        case .invalid: BranchNameRefusal.invalid(name).sentence
        case .mainBranch: "\(name) is the main branch."
        case .takenLocally(_, let project): "A local branch \(name) exists already\(Self.place(project))."
        case .takenOnOrigin(_, let project): "origin already has a branch \(name)\(Self.place(project))."
        }
    }

    /// ` in web` for a project, empty without one.
    package static func place(_ project: String?) -> String {
        project.map { " in \($0)" } ?? ""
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
    /// Merge of a workspace of several repositories: every project with commits, all or none.
    case groupMerge(GroupMergeFacts)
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

package nonisolated enum DeletedKind: Sendable, Hashable {
    case byUser
    case byAgent
    case partial
    case teardownFailed
    case notRestored
}

/// A notice Review shows at the bottom right of the window.
package nonisolated enum ReviewNotice: Sendable, Hashable {
    /// Push branch went through.
    case pushed(remoteBranch: String, localBranch: String)
    /// A clean merge; `stash` names the stash commit when the uncommitted changes could not come back.
    /// `target` is the branch it went into. `undo` brings back a workspace the merge deleted into the
    /// trash, as Undo of a Delete does; the merge stays. `nil` when nothing was deleted or the folders
    /// were erased. `agentFiles` counts the agent files the merge carried into the target.
    /// `deletesAfterTurnOf` is the workspace's own agent that merged it with delete: it goes once that agent's
    /// turn ends. `commit` is the target's commit that holds the merge, else the branch's tip that went in;
    /// `nil` when neither could be read.
    case merged(
        name: String,
        target: String,
        commits: Int,
        files: Int,
        workspaceDeleted: Bool,
        stash: String?,
        undo: DeleteUndo? = nil,
        agentFiles: Int = 0,
        deletesAfterTurnOf: AgentKind? = nil,
        commit: String? = nil
    )
    case failure(title: String, detail: String)
    /// Something went through with more to tell, as a submodule whose folder stayed at its commit.
    case done(title: String, detail: String)
    /// A merge went through and kept its workspace: agent-file edits a carry left, or files it could not
    /// read, would have gone with the folder. Open in Review shows `workspace`, the worktree that holds
    /// them (the merged one, or a copy inside it), at `file` when one is known.
    case keptAgentFiles(title: String, detail: String, workspace: URL, file: String?)
    case deleted(title: String, detail: String, kind: DeletedKind, output: TeardownOutput?, undo: DeleteUndo?)
    /// Blocks of changes went back: `Change rolled back`, `daemon/conn.py · lines 52–53 as in HEAD`.
    case rolledBack(title: String, detail: String)
    /// Nothing was rolled back: the file changed on disk since its diff was shown; the diff reloads.
    case changedOnDisk(path: String)
    /// Merge or Push of a workspace of several repositories: a line per project, Retry for
    /// what failed.
    case groupFinished(GroupFinishReport)
    /// Merge of a workspace whose server does not answer: nothing is queued, Reconnect.
    case mergeOffline(machine: String)
}
