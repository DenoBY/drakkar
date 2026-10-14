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

/// Which files the tree shows (`All | Changes`).
package enum TreeFilter: Sendable, Hashable {
    case all
    /// Only changed and new files, every folder open.
    case changes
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
    /// An ignored folder read from disk and found empty: it has nothing to open, so no chevron.
    package var isEmpty = false

    /// The path without the folder's trailing `/`.
    package var path: String {
        isFolder ? String(id.dropLast()) : id
    }

    /// The row as keyboard moves through the tree see it.
    package var node: TreeNode {
        TreeNode(depth: depth, isFolder: isFolder, isExpanded: isExpanded)
    }

    /// True for a folder Expand all opens in All.
    ///
    /// Ignored and tool folders (`.venv`, `node_modules`) can hold thousands of files: they stay closed
    /// until opened by hand.
    package var opensWithExpandAll: Bool {
        isFolder && mark != .ignored && !NoisePaths.isNoise(id)
    }
}

/// Builds the rows of the Files tree from a copy's file list and git status.
package struct FileTree: Sendable {
    /// Files of the copy, relative to its root.
    package var files: [String]
    /// Ignored entries; folders end with `/`.
    package var ignored: [String]
    /// Contents of ignored folders read from disk so far, by folder path (no trailing `/`).
    package var ignoredContents: [String: [FolderEntry]]
    /// Git marks of changed files.
    package var marks: [String: GitMark]

    package init(
        files: [String],
        ignored: [String] = [],
        ignoredContents: [String: [FolderEntry]] = [:],
        marks: [String: GitMark] = [:]
    ) {
        self.files = files
        self.ignored = ignored
        self.ignoredContents = ignoredContents
        self.marks = marks
    }

    /// Visible rows, folders before files at every level.
    ///
    /// - Parameters:
    ///   - filter: All files, or changes only.
    ///   - expanded: Folder paths (no trailing `/`) that are open; every other folder is closed.
    ///   - hideNoise: Leaves out tool folders such as `.venv` and `node_modules`.
    /// - Returns: The rows top to bottom.
    package func rows(
        filter: TreeFilter,
        expanded: Set<String>,
        hideNoise: Bool
    ) -> [FileTreeRow] {
        let root = Node(name: "", path: "")
        for file in files where filter == .all || marks[file]?.isChange == true {
            if hideNoise, NoisePaths.isNoise(file) { continue }
            root.insert(file, mark: marks[file], ignored: false)
        }
        if filter == .all {
            for entry in ignored {
                let path = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
                if hideNoise, NoisePaths.isNoise(path) { continue }
                root.insert(path, mark: .ignored, ignored: true, isFolder: entry.hasSuffix("/"))
            }
            // Parents first: a subfolder's contents go under the node its parent's contents made.
            for folder in ignoredContents.keys.sorted() {
                guard let node = root.find(folder), node.isFolder, node.isIgnored else { continue }
                node.isRead = true
                // The folder was shown, so it was not noise; only tool folders nested in it are
                // (`vendor/x/node_modules`). A root-only name such as `vendor` is noise for everything
                // below it, which would empty the very folder the user opened.
                for entry in ignoredContents[folder] ?? []
                where !(hideNoise && NoisePaths.anywhere.contains(entry.name)) {
                    node.insert(entry.name, mark: .ignored, ignored: true, isFolder: entry.isFolder)
                }
            }
        }
        var rows: [FileTreeRow] = []
        root.flatten(into: &rows, depth: 0, isOpen: { expanded.contains($0) })
        return rows
    }

    /// Every folder above the files `filter` shows, paths without the trailing `/`.
    ///
    /// Ignored entries are not in ``files``, so their folders are left out. One pass over the listed
    /// paths, nothing read from disk: Expand all and Collapse all stay fast on a large repository.
    package func folders(filter: TreeFilter) -> Set<String> {
        var folders = Set<String>()
        for file in files where filter == .all || marks[file]?.isChange == true {
            var end = file.endIndex
            // From the file's own folder up; a folder met before had its parents added then.
            while let slash = file[..<end].lastIndex(of: "/") {
                guard folders.insert(String(file[..<slash])).inserted else { break }
                end = slash
            }
        }
        return folders
    }
}

/// A folder or file while the tree is built.
private final class Node {
    let name: String
    let path: String
    var isFolder = true
    var mark: GitMark?
    var isIgnored = false
    /// An ignored folder whose contents were read from disk.
    var isRead = false
    var children: [String: Node] = [:]

    init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    func insert(_ relative: String, mark: GitMark?, ignored: Bool, isFolder: Bool = false) {
        var node = self
        let parts = relative.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            let childPath = node.path.isEmpty ? part : node.path + "/" + part
            let child = node.children[part] ?? Node(name: part, path: childPath)
            node.children[part] = child
            if last {
                child.isFolder = isFolder
                child.mark = mark
                child.isIgnored = ignored
            }
            node = child
        }
    }

    func find(_ relative: String) -> Node? {
        var node: Node? = self
        for part in relative.split(separator: "/") {
            node = node?.children[String(part)]
        }
        return node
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
            // A chain of folders with one folder each is one row, as in the compact view.
            var shown = child
            var name = child.name
            while !shown.isIgnored, shown.children.count == 1, let only = shown.children.values.first, only.isFolder,
                !only.isIgnored
            {
                shown = only
                name += "/" + only.name
            }
            let open = isOpen(shown.path)
            rows.append(
                FileTreeRow(
                    id: shown.path + "/",
                    name: name,
                    depth: depth,
                    isFolder: true,
                    isExpanded: open,
                    mark: shown.isIgnored ? .ignored : nil,
                    isEmpty: shown.isRead && shown.children.isEmpty
                )
            )
            if open { shown.flatten(into: &rows, depth: depth + 1, isOpen: isOpen) }
        }
    }
}
