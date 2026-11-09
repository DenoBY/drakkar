import DrakkarModel
import Foundation

/// Why a worktree entry was not dropped.
package enum WorktreeAdminError: Error, Sendable, Hashable {
    /// The id is not one folder name, so it could point outside `<common dir>/worktrees`.
    case invalidID(String)
    case entryNotFound(id: String)
    /// The entry has no readable `gitdir` file, so whether its worktree exists is unknown.
    case unreadableGitdir(id: String)
    /// The worktree the entry points to is still there; `git worktree remove` is the way to go.
    case worktreeExists(path: String)
    case removeFailed(path: String, reason: String)
}

/// Repairs git's bookkeeping of worktrees directly where git has no command for it.
package struct WorktreeAdmin: Sendable {
    package init() {}

    /// Deletes the entry `<common dir>/worktrees/<id>` of a worktree whose folder is gone.
    ///
    /// The "Forget" action for a missing worktree: unlike `git worktree prune`, it drops one entry,
    /// locked or not, and leaves every other alone.
    ///
    /// - Parameters:
    ///   - id: The entry's folder name under `<common dir>/worktrees`.
    ///   - commonDir: The repository's common git directory.
    /// - Throws: `WorktreeAdminError`; nothing is deleted unless the `gitdir` file names a path that
    ///   does not exist.
    package func dropEntry(id: String, commonDir: URL) throws(WorktreeAdminError) {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else {
            throw .invalidID(id)
        }
        let entry = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
            .appending(path: id, directoryHint: .isDirectory)
        let entryPath = entry.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: entryPath, isDirectory: &isDirectory), isDirectory.boolValue else {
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
            throw .removeFailed(path: entryPath, reason: error.localizedDescription)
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
        let path = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return nil
        }
        let url = path.hasPrefix("/") ? URL(filePath: path) : gitdir.appending(path: path)
        return url.standardizedFileURL
    }
}
