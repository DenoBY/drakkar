import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DiskWorkspaceMaker {
    /// Keeps the folders a new workspace of `project` goes to out of the main checkout's status, as `info/exclude`
    /// lines, and the agents' copy folders too.
    ///
    /// - Throws: `WorktreeError.fileOperationFailed` when the line for the workspaces' folder cannot be read or
    ///   written: in-repository worktrees would show as untracked folders an agent's `git add -A` takes in.
    func excludeWorkspaceFolders(of project: URL, layout: WorktreeLayout) async throws {
        let exclude = try await gitCall { try await git.gitPath("info/exclude", in: project) }
        if layout.root != nil {
            if let folder = layout.rootFolder(inside: project) {
                try await excludeFromStatus(folder, in: exclude)
            }
        } else {
            try await excludeFromStatus(layout.inRepositoryFolder, in: exclude)
        }
        for folder in agents.copyFolders {
            do {
                try await InfoExclude.apply(.folder(folder), to: exclude)
            } catch {
                // An unreadable info/exclude must not stop a workspace from being made: copies only show in status.
                platform.log.error("Excluding the agents' copies failed", error: error)
            }
        }
    }

    private func excludeFromStatus(_ folder: String, in exclude: URL) async throws {
        do {
            try await InfoExclude.apply(.folder(folder), to: exclude)
        } catch .readFailed(let path, let reason), .writeFailed(let path, let reason) {
            throw WorktreeError.fileOperationFailed(path: path, reason: reason)
        } catch {
            let path = exclude.path(percentEncoded: false)
            throw WorktreeError.fileOperationFailed(path: path, reason: ErrorText.of(error))
        }
    }
}
