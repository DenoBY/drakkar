import DrakkarModel
import Foundation
import os

/// Reads Drakkar's marker (`drakkar.json`) in the gitdir of a worktree; the machine's host writes it
/// (``WorkspaceMaker/changeMarker(of:_:)``), one change at a time.
package struct WorktreeMarkerStore: Sendable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let git: any GitClient

    package init(git: any GitClient) {
        self.git = git
    }

    /// Returns the marker of a worktree.
    ///
    /// - Parameter worktree: The worktree folder; it must exist, since git locates the gitdir from it.
    /// - Returns: `nil` when the gitdir has no marker or one that does not decode.
    /// - Throws: `GitError` when git cannot locate the gitdir.
    package func read(in worktree: URL) async throws -> DrakkarWorktreeMarker? {
        Self.read(at: try await file(in: worktree))
    }

    /// Returns the marker in a gitdir already located, such as one found by the inventory.
    ///
    /// - Parameter gitdir: The worktree's `.git/worktrees/<id>/` folder.
    /// - Returns: `nil` when there is no marker or it does not decode.
    package static func read(gitdir: URL) -> DrakkarWorktreeMarker? {
        read(at: gitdir.appending(path: DrakkarWorktreeMarker.fileName))
    }

    private func file(in worktree: URL) async throws -> URL {
        try await git.gitPath(DrakkarWorktreeMarker.fileName, in: worktree)
    }

    private static func read(at file: URL) -> DrakkarWorktreeMarker? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        guard let marker = DrakkarWorktreeMarker.decode(data) else {
            // A corrupt marker only costs the workspace its kind; the list must still load.
            log.error(
                "Ignoring an unreadable worktree marker at \(file.path(percentEncoded: false), privacy: .private)"
            )
            return nil
        }
        return marker
    }
}
