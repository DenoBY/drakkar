import DrakkarCore
import Foundation
import os

/// Reads and writes Drakkar's marker (`drakkar.json`) in the gitdir of a worktree.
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

    /// Writes the marker of a worktree, replacing the old one in one step.
    ///
    /// - Parameters:
    ///   - marker: The marker to write.
    ///   - worktree: The worktree folder.
    /// - Throws: `GitError` when git cannot locate the gitdir, `WorktreeError.fileOperationFailed` when
    ///   the file cannot be written.
    package func write(_ marker: DrakkarWorktreeMarker, in worktree: URL) async throws {
        try Self.write(marker, to: try await file(in: worktree))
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

    private static func write(_ marker: DrakkarWorktreeMarker, to file: URL) throws {
        do {
            try marker.encoded().write(to: file, options: .atomic)
        } catch {
            throw WorktreeError.fileOperationFailed(
                path: file.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }
}
