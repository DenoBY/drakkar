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
            if let folder = Self.rootFolder(of: layout, inside: project) {
                try await excludeFromStatus(folder, in: exclude)
            }
        } else {
            try await excludeFromStatus(layout.legacyFolder, in: exclude)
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

    /// Returns the folder of `project` the layout's root is, or lies in, relative to it, such as `wt`; `nil` when the
    /// root is elsewhere or `nil`.
    static func rootFolder(of layout: WorktreeLayout, inside project: URL) -> String? {
        guard let root = layout.root else { return nil }
        let projectPath = DiskFiles.realPathOfExistingPart(project.standardizedFileURL)
        let rootPath = DiskFiles.realPathOfExistingPart(root.standardizedFileURL)
        guard PathKey.isStrictlyInside(rootPath, projectPath),
            var folder = PathKey.relative(rootPath, to: projectPath)
        else { return nil }
        while folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }

    private func excludeFromStatus(_ folder: String, in exclude: URL) async throws {
        do {
            try await InfoExclude.apply(.folder(folder), to: exclude)
        } catch .readFailed(let path, let reason), .writeFailed(let path, let reason) {
            throw WorktreeError.fileOperationFailed(path: path, reason: reason)
        } catch {
            throw WorktreeError.fileOperationFailed(path: exclude.path(percentEncoded: false), reason: error.sentence)
        }
    }
}
