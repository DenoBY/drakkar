import DrakkarCore
import Foundation

/// What a CHANGED FILES action works on: a file, the files of a folder row, the UNVERSIONED group, or the
/// whole list.
package nonisolated enum ReviewScope: Sendable, Hashable {
    case file(String)
    /// A folder of the tracked tree: its tracked files at any depth.
    case folder(String)
    /// The UNVERSIONED group: every untracked file.
    case unversioned
    /// A folder inside the UNVERSIONED group: its untracked files at any depth.
    case unversionedFolder(String)
    /// The CHANGED FILES header.
    case all

    /// The files of `files` the scope covers, in their order.
    package func files(in files: [ReviewFile]) -> [ReviewFile] {
        switch self {
        case .file(let path): files.filter { $0.path == path }
        case .folder(let folder): files.filter { $0.kind != .untracked && $0.path.hasPrefix(folder + "/") }
        case .unversioned: files.filter { $0.kind == .untracked }
        case .unversionedFolder(let folder): files.filter { $0.kind == .untracked && $0.path.hasPrefix(folder + "/") }
        case .all: files
        }
    }

    /// The path of the file or folder on disk the scope names, `nil` for the group and the header.
    package var path: String? {
        switch self {
        case .file(let path), .folder(let path), .unversionedFolder(let path): path
        case .unversioned, .all: nil
        }
    }
}

/// Which changed files Rollback, Add to git and Delete… work on, and how the Rollback dialog sums them up.
package nonisolated enum ReviewFileActions {
    /// Files Rollback can take back: untracked ones are left out, git has nothing to go back to.
    package static func rollbackable(_ files: [ReviewFile]) -> [ReviewFile] {
        files.filter { $0.kind != .untracked }
    }

    /// Files Add to git can start tracking.
    package static func untracked(_ files: [ReviewFile]) -> [ReviewFile] {
        files.filter { $0.kind == .untracked }
    }

    /// True when the file's path is new to git, so that a rollback takes it out of the index.
    package static func isAdded(_ file: ReviewFile) -> Bool {
        switch file.kind {
        case .added, .copied, .renamed: true
        case .modified, .deleted, .conflicted, .untracked: false
        }
    }

    /// The paths git rolls back for `files`: a renamed file also gets its old path back.
    ///
    /// A copy's source is left alone: the copy did not change it, and when it changed itself it is
    /// listed, and checked, on its own.
    package static func gitPaths(_ files: [ReviewFile]) -> [String] {
        var paths: [String] = []
        let named = files.flatMap { [$0.path, $0.kind == .renamed ? $0.oldPath : nil].compactMap(\.self) }
        for path in named where !paths.contains(path) {
            paths.append(path)
        }
        return paths
    }

    /// The checked files by kind of change: `1 added · 2 modified`, or `Nothing checked`.
    package static func summary(_ files: [ReviewFile]) -> String {
        guard !files.isEmpty else { return "Nothing checked" }
        let groups: [(String, (FileChangeKind) -> Bool)] = [
            ("added", { $0 == .added || $0 == .copied }),
            ("modified", { $0 == .modified }),
            ("deleted", { $0 == .deleted }),
            ("renamed", { $0 == .renamed }),
            ("conflicted", { $0 == .conflicted }),
        ]
        return groups.compactMap { word, matches in
            let count = files.count { matches($0.kind) }
            return count > 0 ? "\(count) \(word)" : nil
        }
        .joined(separator: " · ")
    }
}
