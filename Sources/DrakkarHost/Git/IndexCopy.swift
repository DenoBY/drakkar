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

/// A copy of a work tree's index that a `git diff` reads through `GIT_INDEX_FILE` in place of the index itself.
///
/// `git diff` refreshes stale stat data (a touched file, the files a merge just wrote) and writes the index back
/// under `index.lock` whatever `GIT_OPTIONAL_LOCKS` says, so the user's own `git add` at that moment fails on the
/// lock. The copy has the same entries; git refreshes and rewrites the copy alone.
struct IndexCopy {
    /// The private folder the copy lives in, with git's `index.lock` of it.
    let folder: URL
    let file: URL

    /// A copy of the index of the work tree whose top folder is `root`; `nil` when `root` is no such folder or
    /// its repository has no index yet, and git then reads the index itself.
    init?(of root: URL) {
        guard let index = Self.index(of: root) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-index-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let file = folder.appending(path: "index", directoryHint: .notDirectory)
        // The index names the user's files: a folder of this call's own, 0700.
        guard mkdir(folder.path(percentEncoded: false), 0o700) == 0 else { return nil }
        do {
            try FileManager.default.copyItem(at: index, to: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        self.folder = folder
        self.file = file
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The index of the work tree at `root`: in `.git` of the main checkout, in the gitdir a linked worktree's or
    /// a submodule's `.git` file names.
    private static func index(of root: URL) -> URL? {
        let gitdir: URL
        if let linked = AgentFilesSync.linkedGitdir(of: root) {
            gitdir = linked
        } else {
            let dotGit = root.appending(path: ".git", directoryHint: .notDirectory)
            var info = stat()
            guard lstat(dotGit.path(percentEncoded: false), &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                return nil
            }
            gitdir = dotGit
        }
        return gitdir.appending(path: "index", directoryHint: .notDirectory)
    }
}
