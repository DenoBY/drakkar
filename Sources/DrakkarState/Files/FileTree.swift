import DrakkarModel
import DrakkarServices
import Foundation

/// How git sees a file in the tree; sets its colour.
package nonisolated enum GitMark: Sendable, Hashable {
    case modified
    case added
    /// New and not in git yet.
    case untracked
    case conflicted
    case ignored
    /// Gone from disk, still in git: the Changes view lists it, struck through, and nothing opens it.
    case deleted

    /// True for marks the Changes view lists.
    package var isChange: Bool {
        self != .ignored
    }

    /// The word for tooltips: `modified`, `not in git`.
    package var word: String {
        switch self {
        case .modified: "modified"
        case .added: "added"
        case .untracked: "not in git"
        case .conflicted: "conflicted"
        case .ignored: "ignored"
        case .deleted: "deleted"
        }
    }

    /// The mark of a change git reports.
    package init(_ kind: FileChangeKind) {
        switch kind {
        case .added, .copied: self = .added
        case .untracked: self = .untracked
        case .conflicted: self = .conflicted
        case .modified, .renamed: self = .modified
        case .deleted: self = .deleted
        }
    }
}

/// What Rollback… of a tree row finds to take back.
package nonisolated enum TreeRollback: Sendable, Hashable {
    /// Uncommitted changes git can roll back.
    case available
    /// Only files git does not track yet: nothing to go back to.
    case untracked
    /// No uncommitted changes.
    case clean
}

/// Which files the tree shows (`Project | Changes`).
package enum TreeFilter: Sendable, Hashable {
    /// The copy's folder as it is on disk.
    case project
    /// Only changed and new files.
    case changes
}

/// What reading one folder from disk gave.
package enum FolderRead: Sendable, Hashable {
    case entries([FolderEntry])
    /// The folder could not be read: no permission, or gone while it was opening.
    case unreadable
}

/// The paths of a copy that count as ignored: git's ignored entries, or the noise folders of a plain folder.
package nonisolated struct IgnoredPaths: Sendable, Hashable {
    private let paths: Set<String>

    /// Creates the set from listed entries; a folder may end with `/`.
    package init(_ entries: [String]) {
        paths = Set(entries.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
    }

    /// Whether `path` (relative, without a trailing `/`) is ignored or lies in an ignored folder.
    package func contains(_ path: String) -> Bool {
        guard !paths.isEmpty else { return false }
        if paths.contains(path) { return true }
        var end = path.endIndex
        while let slash = path[..<end].lastIndex(of: "/") {
            if paths.contains(String(path[..<slash])) { return true }
            end = slash
        }
        return false
    }
}

/// One visible row of the Files tree.
package struct FileTreeRow: Sendable, Hashable, Identifiable {
    /// Path relative to the copy's root; a folder's ends with `/`.
    package var id: String
    /// Shown name; a chain of single folders is joined: `Sources/Drakkar`.
    package var name: String
    package var depth: Int
    package var isFolder: Bool
    package var isExpanded: Bool
    /// The entry's own mark; a folder only ever carries `.ignored`, never its files' changes.
    package var mark: GitMark?
    /// True for an excluded folder (`node_modules`) and what lies in it, shown only with the eye pressed.
    package var isExcluded = false
    /// True for the excluded folder itself, not what lies in it: its icon says so, and its menu cancels it.
    package var excludesItself = false
    /// Where a symbolic link points, as written: `../shared`.
    package var link: String?
    /// A link to a folder above it: shown, but it does not open.
    package var isLoop = false
    /// An open folder that could not be read; the tree says so under it.
    package var isUnreadable = false
    /// The lines a deleted file had, for its `−N`; `nil` for any other row and a binary file.
    package var deletions: Int?

    /// True for a file gone from disk that git still has: there is nothing to open or reveal.
    package var isDeleted: Bool {
        mark == .deleted
    }

    /// The path without the folder's trailing `/`.
    package var path: String {
        isFolder ? String(id.dropLast()) : id
    }

    /// The row as keyboard moves through the tree see it.
    package var node: TreeNode {
        TreeNode(depth: depth, isFolder: isFolder && !isLoop, isExpanded: isExpanded)
    }

    /// True for a folder Expand all opens in Project.
    ///
    /// Excluded folders (`.venv`, `node_modules`) can hold thousands of files: they stay closed until
    /// opened by hand, like links, which lead out of the copy.
    package var opensWithExpandAll: Bool {
        isFolder && !isExcluded && link == nil
    }

    /// True for a row drawn in the ignored colour: ignored by git, and its change not shown.
    package var showsIgnored: Bool {
        !showsChange && mark == .ignored
    }

    /// True for a row inside an excluded folder, drawn muted unless git colours it.
    package var isInsideExcluded: Bool {
        isExcluded && !excludesItself
    }

    /// The mark whose colour the name takes: its change, `ignored`; none for a new file inside an excluded folder,
    /// which is drawn muted as the rest of the folder.
    package var shownMark: GitMark? {
        if showsChange { return mark }
        return mark == .ignored ? .ignored : nil
    }

    /// The word for the row's tooltip: its change, else `excluded` or `ignored`.
    package var word: String? {
        if showsChange { return mark?.word }
        return isExcluded ? "excluded" : mark?.word
    }

    /// True when the row takes its change's colour: a file new to git in an excluded folder (`.idea`) stays ignored.
    private var showsChange: Bool {
        guard let mark, mark.isChange else { return false }
        return mark != .untracked || !isExcluded
    }

    /// The folders a row stands for, its own path first: `Sources/Drakkar` is `Sources` and `Sources/Drakkar`.
    package var chain: [String] {
        guard isFolder else { return [] }
        var paths = [path]
        var current = path
        for _ in 1..<max(1, name.split(separator: "/").count) {
            current = (current as NSString).deletingLastPathComponent
            paths.append(current)
        }
        return paths
    }
}

/// Builds the rows of the Files tree: the folders read from disk, coloured by git.
package struct FileTree: Sendable {
    /// Contents of the folders read so far, by path without the trailing `/`; `""` is the root.
    package var contents: [String: FolderRead]
    /// Files git lists (tracked and new), relative to the copy's root; Changes is built from them.
    package var files: [String]
    package var ignored: IgnoredPaths
    /// Git marks of changed files.
    package var marks: [String: GitMark]
    /// The lines each deleted file had, by path.
    package var deletions: [String: Int]
    /// Paths never shown, such as the workspaces' folder.
    package var hidden: Set<String>
    /// True once ``files`` and the ignored entries arrived: an unread folder they leave out holds nothing to show.
    package var isListed: Bool
    /// Where the repositories nested in the copy start (`web/`): excluded folders count from each of them too.
    package var roots: [String]
    /// The folders the project leaves out.
    package var excluded: ExcludedFolders
    private let ignoredEntries: [String]

    package init(
        contents: [String: FolderRead] = [:],
        files: [String] = [],
        ignored: [String] = [],
        marks: [String: GitMark] = [:],
        deletions: [String: Int] = [:],
        hidden: Set<String> = [],
        isListed: Bool = false,
        roots: [String] = [],
        excluded: ExcludedFolders = .standard
    ) {
        self.contents = contents
        self.files = files
        self.ignored = IgnoredPaths(ignored)
        self.marks = marks
        self.deletions = deletions
        self.hidden = hidden
        self.isListed = isListed
        self.roots = roots
        self.excluded = excluded
        ignoredEntries = ignored
    }

    /// Whether a path lies in an excluded folder, counted from the copy's root and from each of ``roots``.
    ///
    /// A folder's own path ends with `/`.
    package func isExcluded(_ path: String) -> Bool {
        excluded.isExcluded(path, roots: roots)
    }

    /// Visible rows, folders before files at every level.
    ///
    /// - Parameters:
    ///   - filter: The disk, or changes only.
    ///   - expanded: Folder paths (no trailing `/`) that are open; every other folder is closed.
    ///   - showsExcluded: False leaves excluded folders (`node_modules`) out of Project; ignored files show either way.
    /// - Returns: The rows top to bottom.
    package func rows(filter: TreeFilter, expanded: Set<String>, showsExcluded: Bool) -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        switch filter {
        case .project:
            let pass = pass(showsExcluded: showsExcluded)
            projectRows(in: "", depth: 0, expanded: expanded, pass: pass, into: &rows)
        case .changes:
            let root = Node(name: "", path: "")
            for file in changedFiles {
                root.insert(file, mark: marks[file], deletions: deletions[file])
            }
            root.flatten(into: &rows, depth: 0, isOpen: { expanded.contains($0) })
        }
        return rows
    }

    /// The files Changes lists: git's changed files, and the deleted ones its list leaves out once the deletion
    /// is staged.
    private var changedFiles: [String] {
        let listed = files.filter { marks[$0]?.isChange == true }
        let known = Set(listed)
        let staged = marks.filter { $0.value == .deleted && !known.contains($0.key) }.keys.sorted()
        return (listed + staged).filter { !isHidden($0) }
    }

    /// The colour of a path: its change, else ignored when git ignores it.
    package func mark(of path: String) -> GitMark? {
        if let mark = marks[path], mark.isChange { return mark }
        return ignored.contains(path) ? .ignored : nil
    }

    /// The only entry of a read folder when it is a plain folder, so the two show as one row.
    ///
    /// Ignored and excluded folders and links are never joined: they open on their own.
    package func onlyFolder(in folder: String, showsExcluded: Bool) -> String? {
        onlyFolder(in: folder, pass: pass(showsExcluded: showsExcluded))
    }

    private func onlyFolder(in folder: String, pass: Pass) -> String? {
        guard !ignored.contains(folder), !isExcluded(folder + "/"), case .some(.entries) = contents[folder]
        else { return nil }
        let children = visibleChildren(of: folder, pass: pass)
        guard children.count == 1, let only = children.first, only.entry.isFolder, only.entry.link == nil,
            !only.isIgnored, !only.isExcluded
        else { return nil }
        return only.path
    }

    /// Every folder above the files `filter` shows, paths without the trailing `/`.
    ///
    /// Taken from git's list, nothing read from disk: Expand all and Collapse all stay fast on a large
    /// repository. Ignored folders, which git lists as one entry, are not among them.
    package func folders(filter: TreeFilter) -> Set<String> {
        var folders = Set<String>()
        switch filter {
        case .project:
            for file in files where !isHidden(file) { insertFolders(above: file, into: &folders) }
        case .changes:
            for file in changedFiles { insertFolders(above: file, into: &folders) }
        }
        return folders
    }

    /// Adds the folders above `path` to `folders`, unless the tree never shows its name (`.DS_Store`).
    private func insertFolders(above path: String, into folders: inout Set<String>) {
        guard !NoisePaths.alwaysHidden.contains((path as NSString).lastPathComponent) else { return }
        var end = path.endIndex
        // From the entry's own folder up; a folder met before had its parents added then.
        while let slash = path[..<end].lastIndex(of: "/") {
            guard folders.insert(String(path[..<slash])).inserted else { break }
            end = slash
        }
    }

    /// The folders Expand all opens in Project: git's folders and the ignored ones with their subfolders, but
    /// excluded folders (`node_modules`).
    ///
    /// - Parameter ignoredFiles: The files read from disk inside the ignored entries; their folders count too.
    /// - Returns: Paths without the trailing `/`.
    package func expandableFolders(ignoredFiles: [String]) -> Set<String> {
        var folders = listedFolders(showsExcluded: false) ?? folders(filter: .project)
        for entry in ignoredEntries where entry.hasSuffix("/") {
            let path = String(entry.dropLast())
            if !isHidden(path) { folders.insert(path) }
        }
        for file in ignoredFiles where !isHidden(file) { insertFolders(above: file, into: &folders) }
        return folders.filter { !isExcluded($0 + "/") }
    }

    /// The folders that hold something to show, from git's lists; `nil` before they arrived.
    ///
    /// Every folder above an ignored entry counts too; above an excluded one only with excluded folders shown.
    private func listedFolders(showsExcluded: Bool) -> Set<String>? {
        guard isListed else { return nil }
        var folders = folders(filter: .project)
        for entry in ignoredEntries where showsExcluded || !isExcluded(entry) {
            let path = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            if !isHidden(path) { insertFolders(above: path, into: &folders) }
        }
        return folders
    }

    private func isHidden(_ path: String) -> Bool {
        hidden.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private struct Child {
        var entry: FolderEntry
        var path: String
        var isIgnored: Bool
        var isExcluded: Bool
    }

    /// What one pass over the tree works out once: the folders git's lists vouch for, and which folders show.
    private final class Pass {
        let listed: Set<String>?
        let showsExcluded: Bool
        var shown: [String: Bool] = [:]
        private let files: [String]
        /// Git's entries themselves: a submodule is listed as one, not by the files inside it.
        private lazy var entries = Set(files)

        init(listed: Set<String>?, showsExcluded: Bool, files: [String]) {
            self.listed = listed
            self.showsExcluded = showsExcluded
            self.files = files
        }

        /// Whether git's lists vouch for a folder; true before they arrived.
        func lists(_ folder: String) -> Bool {
            guard let listed else { return true }
            return listed.contains(folder) || entries.contains(folder)
        }
    }

    private func pass(showsExcluded: Bool) -> Pass {
        Pass(listed: listedFolders(showsExcluded: showsExcluded), showsExcluded: showsExcluded, files: files)
    }

    private func visibleChildren(of folder: String, pass: Pass) -> [Child] {
        guard case .entries(let entries) = contents[folder] else { return [] }
        let children = entries.compactMap { entry -> Child? in
            let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
            guard !hidden.contains(path) else { return nil }
            let excluded = isExcluded(entry.isFolder ? path + "/" : path)
            if excluded, !pass.showsExcluded { return nil }
            let child = Child(entry: entry, path: path, isIgnored: ignored.contains(path), isExcluded: excluded)
            return !entry.isFolder || shows(child, pass: pass) ? child : nil
        }
        return children.sorted { lhs, rhs in
            if lhs.entry.isFolder != rhs.entry.isFolder { return lhs.entry.isFolder }
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }
    }

    /// Whether a folder holds a file the tree shows somewhere below: an empty folder has no row.
    ///
    /// A read folder answers from what it holds; an unread one from git's lists, or, when they say nothing
    /// of it (ignored, a link, a plain folder before its listing), from the look its parent's read took inside.
    private func shows(_ folder: Child, pass: Pass) -> Bool {
        guard folder.entry.hasEntries else { return false }
        if let known = pass.shown[folder.path] { return known }
        let shows =
            switch contents[folder.path] {
            case .unreadable: true
            case .entries: !visibleChildren(of: folder.path, pass: pass).isEmpty
            case nil: folder.isIgnored || folder.entry.link != nil || pass.lists(folder.path)
            }
        pass.shown[folder.path] = shows
        return shows
    }

    private func projectRows(
        in folder: String,
        depth: Int,
        expanded: Set<String>,
        pass: Pass,
        into rows: inout [FileTreeRow]
    ) {
        for child in visibleChildren(of: folder, pass: pass) {
            guard child.entry.isFolder else {
                var row = FileTreeRow(
                    id: child.path,
                    name: child.entry.name,
                    depth: depth,
                    isFolder: false,
                    isExpanded: false,
                    mark: mark(of: child.path)
                )
                row.isExcluded = child.isExcluded
                row.link = child.entry.link
                rows.append(row)
                continue
            }
            // A chain of folders with one folder each is compacted into one row.
            var shown = child.path
            var name = child.entry.name
            if child.entry.link == nil {
                while let only = onlyFolder(in: shown, pass: pass) {
                    name += "/" + (only as NSString).lastPathComponent
                    shown = only
                }
            }
            let open = expanded.contains(shown) && !child.entry.isLoop
            let read = contents[shown]
            var row = FileTreeRow(
                id: shown + "/",
                name: name,
                depth: depth,
                isFolder: true,
                isExpanded: open,
                mark: child.isIgnored ? .ignored : nil
            )
            row.isExcluded = child.isExcluded
            row.excludesItself = child.isExcluded && !excluded.isInsideExcluded(child.path + "/", roots: roots)
            row.link = child.entry.link
            row.isLoop = child.entry.isLoop
            row.isUnreadable = read == .unreadable
            rows.append(row)
            if open {
                projectRows(in: shown, depth: depth + 1, expanded: expanded, pass: pass, into: &rows)
            }
        }
    }
}

/// A folder or file while the Changes tree is built.
private final class Node {
    let name: String
    let path: String
    var isFolder = true
    var mark: GitMark?
    var deletions: Int?
    var children: [String: Node] = [:]

    init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    func insert(_ relative: String, mark: GitMark?, deletions: Int?) {
        var node = self
        let parts = relative.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            let childPath = node.path.isEmpty ? part : node.path + "/" + part
            let child = node.children[part] ?? Node(name: part, path: childPath)
            node.children[part] = child
            if index == parts.count - 1 {
                child.isFolder = false
                child.mark = mark
                child.deletions = deletions
            }
            node = child
        }
    }

    func flatten(into rows: inout [FileTreeRow], depth: Int, isOpen: (String) -> Bool) {
        let sorted = children.values.sorted { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for child in sorted {
            guard child.isFolder else {
                var row = FileTreeRow(
                    id: child.path,
                    name: child.name,
                    depth: depth,
                    isFolder: false,
                    isExpanded: false,
                    mark: child.mark
                )
                row.deletions = child.deletions
                rows.append(row)
                continue
            }
            var shown = child
            var name = child.name
            while shown.children.count == 1, let only = shown.children.values.first, only.isFolder {
                shown = only
                name += "/" + only.name
            }
            let open = isOpen(shown.path)
            rows.append(
                FileTreeRow(id: shown.path + "/", name: name, depth: depth, isFolder: true, isExpanded: open)
            )
            if open { shown.flatten(into: &rows, depth: depth + 1, isOpen: isOpen) }
        }
    }
}
