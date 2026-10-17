import DrakkarCore
import Foundation
import os

extension GitWorktreeManager {
    private static let folderLog = Logger(subsystem: "dev.drakkar", category: "worktree")
    /// What Drakkar last copied into a workspace's `.drakkar/`, in its gitdir: SHA-256 by path.
    static let copiedFolderFile = "drakkar-folder.json"

    /// Makes a workspace's `.drakkar/` the main checkout's, unless that would erase work done there.
    ///
    /// The folder is replaced only when it holds what Drakkar copied there last time, or when git
    /// tracks it and sees no change in it. Anything else, such as the agent's uncommitted edit to a
    /// script or its edit to a `.drakkar/` kept out of git, stays as it is, and the command that
    /// needed the copy does not run.
    ///
    /// - Returns: The files that could not be copied, or the first file that was kept.
    func mirrorDrakkarFolder(from project: URL, to workspace: URL) async -> [FailedCopy] {
        let wanted = DrakkarFolder.contents(in: project)
        let current = DrakkarFolder.contents(in: workspace)
        guard !wanted.isEmpty, current != wanted else { return [] }
        let record: URL
        do {
            record = try await git.gitPath(Self.copiedFolderFile, in: workspace)
            let copied = Self.readCopied(at: record)
            if !current.isEmpty, current != copied,
                let kept = try await keptFile(current, copied: copied, in: workspace)
            {
                return [
                    FailedCopy(path: kept, reason: "changed in this workspace and not committed; Drakkar keeps it")
                ]
            }
        } catch {
            return [FailedCopy(path: DrakkarFolder.name, reason: Self.reason(error))]
        }
        // Re-check after await: what git was asked about must be what the copy replaces.
        guard DrakkarFolder.contents(in: workspace) == current else {
            return [FailedCopy(path: DrakkarFolder.name, reason: "changed in this workspace meanwhile")]
        }
        let failures = await DrakkarFolder.mirror(from: project, to: workspace)
        guard failures.isEmpty else { return failures }
        do {
            try JSONEncoder().encode(DrakkarFolder.contents(in: workspace)).write(to: record, options: .atomic)
        } catch {
            // Without the note the next copy goes by git alone, as it did before there was one.
            Self.folderLog.error("Noting the copied .drakkar failed: \(String(describing: error), privacy: .private)")
        }
        return []
    }

    /// Returns true when the workspace's `.drakkar/` is exactly what Drakkar last copied there: its
    /// changes in git's eyes are Drakkar's, not anyone's work.
    func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool {
        guard let copied = Self.readCopied(at: try await git.gitPath(Self.copiedFolderFile, in: workspace)) else {
            return false
        }
        return DrakkarFolder.contents(in: workspace) == copied
    }

    /// The first file of `current` that a copy would erase for good, `nil` when there is none.
    ///
    /// A folder git does not see, because `info/exclude` keeps it out ("Kept local"), is only safe
    /// while it is what Drakkar copied; before Drakkar noted a copy, it goes by git, as before.
    private func keptFile(_ current: [String: String], copied: [String: String]?, in workspace: URL) async throws
        -> String?
    {
        // Named by what differs from Drakkar's copy: the files it copied are changes in git's eyes too.
        let edited = copied.flatMap { copied in current.keys.sorted().first { copied[$0] != current[$0] } }
        if copied != nil,
            await WorkspaceFiles.isExcluded(excludeFile: try await git.gitPath("info/exclude", in: workspace))
        {
            return edited ?? DrakkarFolder.name
        }
        let changed = try await git.status(in: workspace).changes.map(\.path).filter(DrakkarFolder.contains)
        guard let first = changed.first else { return nil }
        return edited ?? first
    }

    private static func readCopied(at file: URL) -> [String: String]? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        do {
            return try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            // A note that does not read is no proof the folder is Drakkar's: git decides.
            folderLog.error("Ignoring an unreadable \(copiedFolderFile, privacy: .public): \(error, privacy: .private)")
            return nil
        }
    }
}
