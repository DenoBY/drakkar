import DrakkarHost
import DrakkarModel
import Foundation

/// The markers of worktrees as a test reads and plants them: by the host's own `WorktreeMarkers`, so a test sees
/// what the app sees.
package struct TestMarkers: Sendable {
    private let git: any GitClient

    package init(git: any GitClient) {
        self.git = git
    }

    package func read(in worktree: URL) async throws -> DrakkarWorktreeMarker? {
        WorktreeMarkers.read(at: try await file(in: worktree), log: .silent)
    }

    package static func read(gitdir: URL) -> DrakkarWorktreeMarker? {
        WorktreeMarkers.read(gitdir: gitdir, log: .silent)
    }

    package func write(_ marker: DrakkarWorktreeMarker, in worktree: URL) async throws {
        try await WorktreeMarkers(log: .silent).write(marker, to: try await file(in: worktree))
    }

    private func file(in worktree: URL) async throws -> URL {
        try await git.gitPath(DrakkarWorktreeMarker.fileName, in: worktree)
    }
}
