import Foundation

/// A row of a tree read from file paths: a folder with what it holds, or a file.
package struct FolderTreeNode: Sendable, Hashable, Identifiable {
    /// Its path from the root of the tree.
    package var path: String
    package var isFolder: Bool
    /// What a folder holds, in the order of the tree; empty for a file.
    package var children: [FolderTreeNode] = []

    package var id: String { path }

    /// The last part of its path.
    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}

/// A node with how many folders it lies in.
package struct FolderTreeRow: Sendable, Hashable {
    package var node: FolderTreeNode
    package var depth: Int
}

extension FolderTreeNode {
    /// Reads file paths as a tree: on each level the folders, then the files, naturally and without case.
    ///
    /// - Parameters:
    ///   - paths: The files by their path from the root; folders come from these paths.
    ///   - main: A file of the root that goes before everything else.
    /// - Returns: The top level of the tree.
    package static func tree(of paths: [String], main: String? = nil) -> [FolderTreeNode] {
        let top = level(of: paths.map { $0.split(separator: "/").map(String.init) }, in: "")
        return top.filter { $0.path == main } + top.filter { $0.path != main }
    }

    private static func level(of paths: [[String]], in folder: String) -> [FolderTreeNode] {
        var files: [FolderTreeNode] = []
        var held: [String: [[String]]] = [:]
        for parts in paths {
            guard let first = parts.first else { continue }
            if parts.count == 1 {
                files.append(FolderTreeNode(path: join(folder, first), isFolder: false))
            } else {
                held[first, default: []].append(Array(parts.dropFirst()))
            }
        }
        let folders = held.map { name, inside in
            let path = join(folder, name)
            return FolderTreeNode(path: path, isFolder: true, children: level(of: inside, in: path))
        }
        return folders.sorted(by: goesFirst) + files.sorted(by: goesFirst)
    }

    /// The path of `name` in `folder`; just the name for the root, whose path is empty.
    package static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : "\(folder)/\(name)"
    }

    /// The folders a path lies in, the nearest first; none for a path at the root.
    package static func folders(above path: String) -> [String] {
        var parts = path.split(separator: "/").map(String.init).dropLast()
        var folders: [String] = []
        while !parts.isEmpty {
            folders.append(parts.joined(separator: "/"))
            parts = parts.dropLast()
        }
        return folders
    }

    /// The folder a path lies in; empty for a path at the root.
    package static func folder(of path: String) -> String {
        folders(above: path).first ?? ""
    }

    private static func goesFirst(_ left: FolderTreeNode, _ right: FolderTreeNode) -> Bool {
        let order = left.name.localizedStandardCompare(right.name)
        // The same name in another case, on a volume that tells them apart: an order that holds between reads.
        return order == .orderedSame ? left.name < right.name : order == .orderedAscending
    }

    /// The rows of a tree that show, depth first: what lies in a collapsed folder does not.
    ///
    /// - Parameters:
    ///   - tree: The top level of the tree.
    ///   - isCollapsed: Whether the folder at a path is collapsed.
    /// - Returns: The rows, top to bottom.
    package static func rows(of tree: [FolderTreeNode], isCollapsed: (String) -> Bool) -> [FolderTreeRow] {
        rows(of: tree, depth: 0, isCollapsed: isCollapsed)
    }

    private static func rows(
        of nodes: [FolderTreeNode],
        depth: Int,
        isCollapsed: (String) -> Bool
    ) -> [FolderTreeRow] {
        nodes.flatMap { node -> [FolderTreeRow] in
            let row = FolderTreeRow(node: node, depth: depth)
            guard node.isFolder, !isCollapsed(node.path) else { return [row] }
            return [row] + rows(of: node.children, depth: depth + 1, isCollapsed: isCollapsed)
        }
    }
}
