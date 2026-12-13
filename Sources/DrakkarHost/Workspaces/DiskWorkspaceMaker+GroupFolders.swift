import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The folders of the workspaces of a folder of several repositories on the host's disk, as Delete takes them apart:
/// the links to the root's files, Drakkar's own copies in a folder without git and the folders of subagents' copies.
extension DiskWorkspaceMaker {
    package func unlinkRootFiles(_ root: URL, in folder: URL) async throws {
        try RootLinks.unlink(root: root, in: folder)
    }

    package func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> {
        Set(paths.filter { RootLinks.isLink($0, in: folder, root: root) })
    }

    package func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path)
            .filter { !RootLinks.isLink($0, in: folder, root: root) }
            .sorted()
    }

    @concurrent
    package func unchangedRootCopies(in folder: URL) async -> [String] {
        RootCopyNotes.unchanged(in: folder, sha256: platform.sha256)
    }

    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {
        // Before the notes go: the note of the copied `.drakkar/workspace/` is among them.
        var failure: (any Error)?
        do {
            try await removeCopiedDrakkarFolder(in: folder)
        } catch {
            failure = error
        }
        do {
            try await Self.removeOwnCopies(in: folder, roots: roots, sha256: platform.sha256)
        } catch {
            failure = failure ?? error
        }
        if let failure { throw failure }
    }

    /// Removes from the folder of a workspace without git the synced files at `roots` and the copied entries of the
    /// root (``PlainRootCopies``), each when unchanged, then the notes; a root that leads out of the folder stays.
    ///
    /// - Throws: The first error of removing one; the others go all the same.
    @concurrent
    private static func removeOwnCopies(in workspace: URL, roots: [String], sha256: SHA256Source) async throws {
        guard let notes = WorkspaceNotes.folder(of: workspace) else { return }
        let home = DiskFiles.realPath(workspace.path(percentEncoded: false))
        let paths = (roots + RootCopyNotes.unchanged(in: workspace, sha256: sha256)).filter(CLIGitClient.isInside).map {
            workspace.appending(path: $0)
        }.filter {
            DiskFiles.isInside(DiskFiles.realPath($0.deletingLastPathComponent().path(percentEncoded: false)), home)
        }
        var failure: (any Error)?
        for path in paths + [notes] {
            var info = stat()
            guard lstat(path.path(percentEncoded: false), &info) == 0 else { continue }
            do {
                try FileManager.default.removeItem(at: path)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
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
        let path = folder.path(percentEncoded: false)
        var copies: [URL] = []
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() {
            let entry = folder.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            guard lstat(entry.path(percentEncoded: false), &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                Self.hasGit(entry)
            else { continue }
            copies.append(entry)
        }
        return (Self.hasGit(folder) ? [folder] : []) + copies
    }

    package func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return true }
        let names = try FileManager.default.contentsOfDirectory(atPath: path)
        let links = names.filter { name in
            var info = stat()
            return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
                && (info.st_mode & S_IFMT) == S_IFLNK
        }
        // A folder without git is no worktree that git removes: only the hook's links may be left.
        guard links.count == names.count else { return false }
        // Removing a link never touches what it points to.
        for name in links {
            try FileManager.default.removeItem(atPath: folder.appending(path: name).path(percentEncoded: false))
        }
        try FileManager.default.removeItem(atPath: path)
        return true
    }

    private static func hasGit(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: ".git").path(percentEncoded: false), &info) == 0
    }
}
