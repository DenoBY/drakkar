import DrakkarModel
import Foundation

/// The folders of the workspaces of a folder of several repositories on their machine: the links to the root's files,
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

    package func refusedRootCopies(of root: URL, projects: [URL], settings: ProjectWorkspaceSettings) async
        -> [String]
    {
        await maker.refusedRootCopies(
            of: root,
            projects: projects,
            copy: settings.copy,
            sync: settings.sync,
            removedPresets: settings.removedPresets
        )
    }

    package func unlinkRootFiles(_ root: URL, in folder: URL) async throws {
        try await remover.unlinkRootFiles(root, in: folder)
    }

    package func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> {
        await remover.rootLinks(among: paths, in: folder, root: root)
    }

    package func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] {
        try await remover.groupFolderEntries(folder, root: root)
    }

    package func unchangedRootCopies(in folder: URL) async -> [String] {
        await remover.unchangedRootCopies(in: folder)
    }

    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {
        try await remover.removeOwnRootCopies(in: folder, roots: roots)
    }

    package func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool {
        try await remover.removeGroupFolderIfEmpty(folder)
    }

    package func groupCopyProjects(in folder: URL) async -> [URL] {
        await remover.groupCopyProjects(in: folder)
    }

    package func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool {
        try await remover.removeGroupCopyFolderIfOnlyLinks(folder)
    }
}
