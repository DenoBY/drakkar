import DrakkarModel
import Foundation

/// The folders of the workspaces of a folder of several repositories on disk: the links to the root's files,
/// Drakkar's own copies in a folder without git and the folders of subagents' copies.
extension GitWorktreeManager {
    package func linkRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async throws -> [FailedCopy] {
        try await maker.linkRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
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

    package func unchangedRootCopies(in folder: URL) async -> [String] {
        await Self.unchangedCopies(in: folder)
    }

    @concurrent
    private static func unchangedCopies(in folder: URL) async -> [String] {
        PlainRootCopies.unchanged(in: folder)
    }

    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {
        // Before the notes go: the note of the copied `.drakkar/workspace/` is among them.
        var failure: (any Error)?
        do {
            try await scripts.removeCopiedDrakkarFolder(in: folder)
        } catch {
            failure = error
        }
        do {
            try await Self.removeOwnCopies(in: folder, roots: roots)
        } catch {
            failure = failure ?? error
        }
        if let failure { throw failure }
    }

    @concurrent
    private static func removeOwnCopies(in folder: URL, roots: [String]) async throws {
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
