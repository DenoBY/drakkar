import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DiskWorkspaceMaker {
    /// Takes back the worktrees a failed creation added, newest first, and removes `folder` when that leaves it
    /// empty.
    ///
    /// - Returns: What could not be removed: a worktree stays as an ordinary workspace of its project, its marker
    ///   without the group id.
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
        removeIfEmpty(folder)
        return failures
    }

    /// Clears the group id of a worktree that stays after a failed creation: the group was not saved.
    private func forgetMembership(of worktree: URL) async {
        do {
            try await changeMarker(of: worktree, .group(nil))
        } catch {
            platform.log.error("Clearing the group of a kept worktree failed", detail: String(describing: error))
        }
    }

    /// Removes a workspace folder a rolled back creation leaves empty.
    func removeIfEmpty(_ folder: URL) {
        let path = folder.path(percentEncoded: false)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path), entries.isEmpty else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            // An empty folder only takes a name: the next free ws-N skips it.
            platform.log.error("Removing an empty folder failed", detail: FileFailure.text(of: error))
        }
    }
}
