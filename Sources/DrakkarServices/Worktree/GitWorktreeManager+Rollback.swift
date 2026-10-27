import DrakkarCore
import Foundation
import os

/// Something a failed creation across several repositories made and could not take back.
package struct RollbackFailure: Sendable, Hashable {
    /// Root of the project it is in.
    package var project: URL
    /// The worktree that stays, as an ordinary workspace; `nil` when only the branch stays.
    package var worktree: URL?
    package var branch: String
    /// Git's message.
    package var reason: String

    package init(project: URL, worktree: URL?, branch: String, reason: String) {
        self.project = project
        self.worktree = worktree
        self.branch = branch
        self.reason = reason
    }
}

extension GitWorktreeManager {
    private static let rollbackLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Takes back the worktrees a failed creation across several repositories added, newest first, and
    /// removes `folder` when that leaves it empty.
    ///
    /// - Returns: What could not be removed: a worktree stays as an ordinary workspace of its project, its
    ///   marker without the link or group id.
    func rollBack(_ added: [(project: URL, worktree: URL)], branch: String, folder: URL) async -> [RollbackFailure] {
        var failures: [RollbackFailure] = []
        for (project, worktree) in added.reversed() {
            // `worktree remove` would erase a kept worktree inside this one with its folder.
            let holder = WorktreeGroupPath.key(worktree)
            if let inner = failures.compactMap(\.worktree).first(where: {
                WorktreeGroupPath.key($0) != holder && WorktreeGroupPath.key($0).hasPrefix(holder)
            }) {
                await forgetMembership(of: worktree)
                let reason = "It holds \(inner.lastPathComponent), which stays."
                failures.append(RollbackFailure(project: project, worktree: worktree, branch: branch, reason: reason))
                continue
            }
            do {
                // Without force: the worktree was added a moment ago, so git refuses only when
                // something else has written there since, and that is not ours to delete.
                try await git.removeWorktree(at: worktree, force: .none, in: project)
            } catch {
                await forgetMembership(of: worktree)
                failures.append(
                    RollbackFailure(project: project, worktree: worktree, branch: branch, reason: Self.reason(error))
                )
                continue
            }
            do {
                // `-D` is safe: chooseBranch checked the branch did not exist, so this creation made it
                // a moment ago and it holds no commit of anyone's.
                try await git.deleteBranch(branch, force: true, in: project)
            } catch {
                failures.append(
                    RollbackFailure(project: project, worktree: nil, branch: branch, reason: Self.reason(error))
                )
            }
        }
        Self.removeIfEmpty(folder)
        return failures
    }

    /// Clears the link and group ids of a worktree that stays after a failed creation: neither was saved.
    private func forgetMembership(of worktree: URL) async {
        do {
            try await markers.update(in: worktree) { marker in
                marker.linkID = nil
                marker.groupID = nil
            }
        } catch {
            Self.rollbackLog.error(
                "Clearing the link of a kept worktree failed: \(String(describing: error), privacy: .private)"
            )
        }
    }

    /// Removes a workspace folder a rolled back creation leaves empty.
    static func removeIfEmpty(_ folder: URL) {
        let path = folder.path(percentEncoded: false)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path), entries.isEmpty else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            // An empty folder only takes a name: the next free ws-N skips it.
            rollbackLog.error("Removing an empty folder failed: \(String(describing: error), privacy: .private)")
        }
    }

    static func worktreeError(_ error: any Error) -> WorktreeError {
        switch error {
        case let error as WorktreeError: error
        case let error as GitError: .git(error)
        default: .fileOperationFailed(path: "", reason: error.localizedDescription)
        }
    }
}
