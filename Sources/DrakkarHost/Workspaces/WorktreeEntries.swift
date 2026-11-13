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

/// Repairs git's bookkeeping of worktrees directly where git has no command for it.
struct WorktreeEntries: Sendable {
    /// Deletes the entry `<common dir>/worktrees/<id>` of a worktree whose folder is gone.
    ///
    /// The "Forget" action for a missing worktree: unlike `git worktree prune`, it drops one entry,
    /// locked or not, and leaves every other alone.
    ///
    /// - Parameters:
    ///   - id: The entry's folder name under `<common dir>/worktrees`.
    ///   - commonDir: The repository's common git directory.
    /// - Throws: `WorktreeEntryError`; nothing is deleted unless the `gitdir` file names a path that
    ///   does not exist.
    func dropEntry(id: String, commonDir: URL) throws(WorktreeEntryError) {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else {
            throw .invalidID(id)
        }
        let entry = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
            .appending(path: id, directoryHint: .isDirectory)
        let entryPath = entry.path(percentEncoded: false)
        var info = stat()
        guard stat(entryPath, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw .entryNotFound(id: id)
        }
        guard let dotGit = Self.worktreeDotGit(gitdir: entry) else {
            throw .unreadableGitdir(id: id)
        }
        let dotGitPath = dotGit.path(percentEncoded: false)
        guard !FileManager.default.fileExists(atPath: dotGitPath) else {
            throw .worktreeExists(path: dotGit.deletingLastPathComponent().path(percentEncoded: false))
        }
        do {
            try FileManager.default.removeItem(at: entry)
        } catch {
            throw .removeFailed(path: entryPath, reason: FileFailure.text(of: error))
        }
    }

    /// Returns the `.git` file of the worktree a gitdir belongs to, from the gitdir's `gitdir` file.
    ///
    /// Git writes the path relative to the gitdir with `worktree.useRelativePaths`.
    static func worktreeDotGit(gitdir: URL) -> URL? {
        let file = gitdir.appending(path: "gitdir")
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        let path = data.lossyUTF8.trimming(.whitespacesAndNewlines)
        guard !path.isEmpty else {
            return nil
        }
        let url = path.hasPrefix("/") ? URL(filePath: path) : gitdir.appending(path: path)
        return url.standardizedFileURL
    }
}

/// How the trash and the removal of worktrees compare and find worktree folders on the host's disk.
enum WorktreePaths {
    /// The path of `url` with links resolved as far as it exists, the part that does not exist appended as given.
    static func canonical(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let trimmedURL = URL(filePath: trimmed)
        let parent = trimmedURL.deletingLastPathComponent().path(percentEncoded: false)
        let parentTrimmed = parent.count > 1 && parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        guard !FileManager.default.fileExists(atPath: trimmed), !parentTrimmed.isEmpty, parentTrimmed != trimmed else {
            return URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory)
        }
        return canonical(URL(filePath: parentTrimmed, directoryHint: .isDirectory))
            .appending(path: trimmedURL.lastPathComponent, directoryHint: .isDirectory)
    }

    /// The gitdir of each linked worktree of the repository whose common dir is `commonDir`, by its canonical path.
    static func gitdirs(commonDir: URL) -> [URL: URL] {
        let folder = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        // The folder appears with the first linked worktree.
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else {
            return [:]
        }
        var gitdirs: [URL: URL] = [:]
        for id in ids {
            let gitdir = folder.appending(path: id, directoryHint: .isDirectory)
            guard let dotGit = WorktreeEntries.worktreeDotGit(gitdir: gitdir) else { continue }
            gitdirs[canonical(dotGit.deletingLastPathComponent())] = gitdir
        }
        return gitdirs
    }

    /// A path to compare by, for folders that may be gone: links cannot be resolved then, so the `/private` git
    /// prints for `/var` and `/tmp` is dropped instead.
    static func key(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        if path.hasPrefix("/private/") {
            path.removeFirst("/private".count)
        }
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// The path of `url` with every link resolved and no trailing `/`; for one that does not exist, its
    /// nearest existing folder's resolved, so a gone folder under `/var` still matches its `/private/var` path.
    static func realPath(_ url: URL) -> String {
        let given = url.standardizedFileURL.path(percentEncoded: false)
        var missing: [String] = []
        var existing = given
        var path = given
        while true {
            if let pointer = realpath(existing, nil) {
                defer { free(pointer) }
                path = missing.reduce(String(cString: pointer)) { $0.hasSuffix("/") ? $0 + $1 : $0 + "/" + $1 }
                break
            }
            let trimmed = existing.count > 1 && existing.hasSuffix("/") ? String(existing.dropLast()) : existing
            guard let slash = trimmed.lastIndex(of: "/") else { break }
            let up = slash == trimmed.startIndex ? "/" : String(trimmed[..<slash])
            guard up != trimmed, !up.isEmpty else { break }
            missing.insert(String(trimmed[trimmed.index(after: slash)...]), at: 0)
            existing = up
        }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
