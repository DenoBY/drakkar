import DrakkarCore
import Foundation

/// The folders of the workspaces of a folder of several repositories on disk: the links to the root's files,
/// Drakkar's own copies in a folder without git and the folders of subagents' copies.
extension GitWorktreeManager {
    package func rootFileNames(_ root: URL, leaving: [URL]) async throws -> [String] {
        let names = try RootFileLinks.linkedNames(root: root, leaving: leaving)
        var info = stat()
        guard !names.isEmpty, lstat(root.appending(path: ".git").path(percentEncoded: false), &info) == 0 else {
            return names
        }
        // A file the root's repository does not ignore is its work, or in the workspace's worktree already.
        let ignored = try await copier.ignored(names, in: root)
        return names.filter { ignored.contains($0) || ignored.contains($0 + "/") }
    }

    package func linkRootFiles(_ root: URL, into folder: URL, leaving: [URL]) async throws -> [FailedCopy] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return RootFileLinks.link(try await rootFileNames(root, leaving: leaving), of: root, into: folder)
    }

    package func unlinkRootFiles(_ root: URL, in folder: URL) async throws {
        try RootFileLinks.unlink(root: root, in: folder)
    }

    package func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> {
        Set(paths.filter { RootFileLinks.isLink($0, in: folder, root: root) })
    }

    package func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path)
            .filter { !RootFileLinks.isLink($0, in: folder, root: root) }
            .sorted()
    }

    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {
        try PlainWorkspaceNotes.removeOwnCopies(in: folder, roots: roots)
    }

    package func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return true }
        guard try FileManager.default.contentsOfDirectory(atPath: path).allSatisfy({ $0 == ".DS_Store" }) else {
            return false
        }
        try FileManager.default.removeItem(atPath: path)
        return true
    }

    package func groupCopyProjects(in folder: URL) async -> [URL] {
        GroupCopyFolder.projectCopies(in: folder)
    }

    package func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool {
        try GroupCopyFolder.removeIfOnlyLinks(folder)
    }
}
