import DrakkarCore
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
        }
    }

    /// The mark of a change git reports.
    package init(_ kind: FileChangeKind) {
        switch kind {
        case .added, .copied: self = .added
        case .untracked: self = .untracked
        case .conflicted: self = .conflicted
        case .modified, .renamed, .deleted: self = .modified
        }
    }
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
    /// A folder read from disk and found empty: it has nothing to open, so no chevron.
    package var isEmpty = false
    /// Where a symbolic link points, as written: `../shared`.
    package var link: String?
    /// A link to a folder above it: shown, but it does not open.
    package var isLoop = false
    /// An open folder that could not be read; the tree says so under it.
    package var isUnreadable = false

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
    /// Ignored and tool folders (`.venv`, `node_modules`) can hold thousands of files: they stay closed
    /// until opened by hand, like links, which lead out of the copy.
    package var opensWithExpandAll: Bool {
        isFolder && mark != .ignored && link == nil && !NoisePaths.isNoise(id)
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
    /// Paths never shown, such as the workspaces' folder.
    package var hidden: Set<String>

    package init(
        contents: [String: FolderRead] = [:],
        files: [String] = [],
        ignored: [String] = [],
        marks: [String: GitMark] = [:],
        hidden: Set<String> = []
    ) {
        self.contents = contents
        self.files = files
        self.ignored = IgnoredPaths(ignored)
        self.marks = marks
        self.hidden = hidden
    }

    /// Visible rows, folders before files at every level.
    ///
    /// - Parameters:
    ///   - filter: The disk, or changes only.
    ///   - expanded: Folder paths (no trailing `/`) that are open; every other folder is closed.
    ///   - showsIgnored: False leaves ignored files and folders out of Project.
    /// - Returns: The rows top to bottom.
    package func rows(filter: TreeFilter, expanded: Set<String>, showsIgnored: Bool) -> [FileTreeRow] {
        var rows: [FileTreeRow] = []
        switch filter {
        case .project:
            projectRows(in: "", depth: 0, expanded: expanded, showsIgnored: showsIgnored, into: &rows)
        case .changes:
            let root = Node(name: "", path: "")
            for file in files where marks[file]?.isChange == true && !isHidden(file) {
                root.insert(file, mark: marks[file])
            }
            root.flatten(into: &rows, depth: 0, isOpen: { expanded.contains($0) })
        }
        return rows
    }

    /// The colour of a path: its change, else ignored when git ignores it.
    package func mark(of path: String) -> GitMark? {
        if let mark = marks[path], mark.isChange { return mark }
        return ignored.contains(path) ? .ignored : nil
    }

    /// The only entry of a read folder when it is a plain folder, so the two show as one row.
    ///
    /// Ignored folders and links are never joined: they open on their own.
    package func onlyFolder(in folder: String, showsIgnored: Bool) -> String? {
        guard !ignored.contains(folder), case .some(.entries) = contents[folder] else { return nil }
        let children = visibleChildren(of: folder, showsIgnored: showsIgnored)
        guard children.count == 1, let only = children.first, only.entry.isFolder, only.entry.link == nil,
            !only.isIgnored
        else { return nil }
        return only.path
    }

    /// Every folder above the files `filter` shows, paths without the trailing `/`.
    ///
    /// Taken from git's list, nothing read from disk: Expand all and Collapse all stay fast on a large
    /// repository, and ignored folders, which git does not list, stay closed.
    package func folders(filter: TreeFilter) -> Set<String> {
        var folders = Set<String>()
        for file in files where (filter == .project || marks[file]?.isChange == true) && !isHidden(file) {
            var end = file.endIndex
            // From the file's own folder up; a folder met before had its parents added then.
            while let slash = file[..<end].lastIndex(of: "/") {
                guard folders.insert(String(file[..<slash])).inserted else { break }
                end = slash
            }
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
    }

    private func visibleChildren(of folder: String, showsIgnored: Bool) -> [Child] {
        guard case .entries(let entries) = contents[folder] else { return [] }
        let children = entries.compactMap { entry -> Child? in
            let path = folder.isEmpty ? entry.name : folder + "/" + entry.name
            guard !hidden.contains(path) else { return nil }
            let isIgnored = ignored.contains(path)
            if isIgnored, !showsIgnored { return nil }
            return Child(entry: entry, path: path, isIgnored: isIgnored)
        }
        return children.sorted { lhs, rhs in
            if lhs.entry.isFolder != rhs.entry.isFolder { return lhs.entry.isFolder }
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }
    }

    private func projectRows(
        in folder: String,
        depth: Int,
        expanded: Set<String>,
        showsIgnored: Bool,
        into rows: inout [FileTreeRow]
    ) {
        for child in visibleChildren(of: folder, showsIgnored: showsIgnored) {
            guard child.entry.isFolder else {
                var row = FileTreeRow(
                    id: child.path,
                    name: child.entry.name,
                    depth: depth,
                    isFolder: false,
                    isExpanded: false,
                    mark: mark(of: child.path)
                )
                row.link = child.entry.link
                rows.append(row)
                continue
            }
            // A chain of folders with one folder each is one row, as in the compact view.
            var shown = child.path
            var name = child.entry.name
            if child.entry.link == nil {
                while let only = onlyFolder(in: shown, showsIgnored: showsIgnored) {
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
            row.isEmpty =
                read != nil && read != .unreadable
                && visibleChildren(of: shown, showsIgnored: showsIgnored).isEmpty
            row.link = child.entry.link
            row.isLoop = child.entry.isLoop
            row.isUnreadable = read == .unreadable
            rows.append(row)
            if open {
                projectRows(in: shown, depth: depth + 1, expanded: expanded, showsIgnored: showsIgnored, into: &rows)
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
    var children: [String: Node] = [:]

    init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    func insert(_ relative: String, mark: GitMark?) {
        var node = self
        let parts = relative.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            let childPath = node.path.isEmpty ? part : node.path + "/" + part
            let child = node.children[part] ?? Node(name: part, path: childPath)
            node.children[part] = child
            if index == parts.count - 1 {
                child.isFolder = false
                child.mark = mark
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
                rows.append(
                    FileTreeRow(
                        id: child.path,
                        name: child.name,
                        depth: depth,
                        isFolder: false,
                        isExpanded: false,
                        mark: child.mark
                    )
                )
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
