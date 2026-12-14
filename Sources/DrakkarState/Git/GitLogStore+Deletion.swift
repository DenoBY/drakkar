import DrakkarModel
import DrakkarServices
import Foundation

/// Deleting branches picked in the tree, and Undo of it: each project's branches in its own repository.
extension GitLogStore {
    /// Classifies the picked branches by what was read at the last reload, without waiting for git, for the
    /// menus.
    ///
    /// - Parameter keys: Local and remote branches, of several projects in a folder of several.
    /// - Returns: What Delete would remove, ask about and keep.
    package func deletionPlan(for keys: Set<BranchKey>) -> BranchDeletionPlan {
        let order = projectOrder
        var sources: [String?: BranchSource] = [:]
        for name in order where keys.contains(where: { $0.project == name }) {
            guard let owner = store(of: name) else { continue }
            sources[name] = BranchSource(
                refs: refs(of: name),
                remotes: remotes(of: name),
                merged: merged(of: name),
                holders: owner.branchHolders
            )
        }
        return BranchDeletionPlan.make(keys, sources: sources, order: order)
    }

    /// Counts, for the question before deleting, the commits each unmerged local branch of `plan` takes with it:
    /// those no branch that stays holds.
    ///
    /// - Returns: The count by branch; a branch git could not count for is missing, which is logged.
    package func lostCommits(of plan: BranchDeletionPlan) async -> [BranchKey: Int] {
        var lost: [BranchKey: Int] = [:]
        for name in Set(plan.unmerged.map(\.key.project)) {
            guard let folder = project?.repositoryFolder(of: name), let git = store(of: name)?.services.git else {
                continue
            }
            let going = plan.going.filter { $0.key.project == name }.map(\.ref.fullName)
            do {
                let counts = try await git.lostCommits(deleting: going, in: folder)
                for item in plan.unmerged where item.key.project == name {
                    lost[item.key] = counts[item.ref.fullName]
                }
            } catch {
                gitLog.error("Lost commits uncounted", error: error)
            }
        }
        return lost
    }

    /// Deletes the branches of `plan`, which the user agreed to, after reading the branches again: one that moved
    /// since, or was merged then and now needs a question, is kept.
    ///
    /// A branch git refuses is reported and the others still go.
    ///
    /// - Parameter plan: The plan the menu or the question showed.
    /// - Returns: What went, stayed and failed, with the Undo of the local branches; `nil` while another
    ///   deletion or Undo runs.
    package func deleteBranches(_ plan: BranchDeletionPlan) async -> BranchDeletionResult? {
        guard !isChangingBranches else { return nil }
        isChangingBranches = true
        defer { isChangingBranches = false }
        let (fresh, unread) = await freshPlan(for: plan.keys)
        let confirmed = plan.confirmed(by: fresh)
        var result = BranchDeletionResult(plan: confirmed, deleted: [], failures: unread, undo: nil)
        var restorable: [BranchDeletionUndo.Branch] = []
        for item in confirmed.going {
            guard let owner = store(of: item.key.project), let folder = project?.repositoryFolder(of: item.key.project)
            else { continue }
            let git = owner.services.git
            do {
                if let remote = item.remote {
                    // At the commit the plan showed: commits pushed there since must not go unseen.
                    try await git.deleteRemoteBranch(
                        remote.branch,
                        remote: remote.remote,
                        at: item.ref.target,
                        in: folder
                    )
                } else {
                    let branch = try await undoRecord(of: item, in: owner, folder: folder)
                    // At the commit the plan showed, which Undo puts it back on.
                    try await git.deleteBranch(item.ref.name, at: item.ref.target, in: folder)
                    restorable.append(branch)
                }
                result.deleted.append(item)
            } catch GitError.pushRejected(.staleLease) {
                await settleMovedRemote(item, git: git, folder: folder, into: &result)
            } catch {
                result.failures.append(.init(item: item, message: ProjectStore.message(of: error)))
            }
        }
        result.undo = restorable.isEmpty ? nil : BranchDeletionUndo(branches: restorable)
        clearBranchFilter(ifDeleted: result.deleted)
        await reloadAfterBranchChange(in: Set(confirmed.keys.map(\.project)))
        return result
    }

    /// Settles a remote branch whose delete found it moved since the plan: one the remote no longer has went as
    /// asked, as someone deleted it meanwhile; one at another commit stays.
    private func settleMovedRemote(
        _ item: BranchDeletionPlan.Item,
        git: any GitClient,
        folder: URL,
        into result: inout BranchDeletionResult
    ) async {
        guard let remote = item.remote else { return }
        do {
            if try await git.fetchRemoteBranch(remote.branch, remote: remote.remote, in: folder) == nil {
                result.deleted.append(item)
            } else {
                result.plan.keep(item, because: .moved)
            }
        } catch {
            result.failures.append(.init(item: item, message: ProjectStore.message(of: error)))
        }
    }

    /// Puts back the local branches a deletion removed: each on its commit, with its upstream and its star.
    ///
    /// - Returns: What came back and what git refused; `nil` while another deletion or Undo runs.
    package func undoDeletion(_ undo: BranchDeletionUndo) async -> BranchRestoreResult? {
        guard !isChangingBranches else { return nil }
        isChangingBranches = true
        defer { isChangingBranches = false }
        var result = BranchRestoreResult(restored: [], failureLines: [])
        for branch in undo.branches {
            guard let owner = store(of: branch.key.project),
                let folder = project?.repositoryFolder(of: branch.key.project)
            else { continue }
            let git = owner.services.git
            do {
                try await git.createBranch(branch.name, at: branch.target, checkout: false, in: folder)
                if let tracking = branch.tracking {
                    try await git.setTracking(tracking, of: branch.name, in: folder)
                }
                // The reload after the deletion took the star off the branch that was gone. A reload in flight
                // read the refs before the branch came back and would take it off again.
                if branch.isFavourite {
                    dropReloadsInFlight()
                    owner.restoreFavourite(branch.key.ref)
                }
                result.restored.append(branch)
            } catch {
                result.failureLines.append("\(branch.name): \(ProjectStore.message(of: error))")
            }
        }
        await reloadAfterBranchChange(in: Set(undo.branches.map(\.key.project)))
        return result
    }

    /// The projects in the tree's order: those of a folder of several, or the single repository as `nil`.
    var projectOrder: [String?] {
        isMultiRepo ? projects.map(\.name) : [nil]
    }

    /// The plan for `keys` from the branches read again now.
    ///
    /// - Returns: The plan, and a failure for each picked branch of a project whose branches git could not read,
    ///   which is left out.
    private func freshPlan(
        for keys: Set<BranchKey>
    ) async -> (BranchDeletionPlan, [BranchDeletionResult.Failure]) {
        let order = projectOrder
        var sources: [String?: BranchSource] = [:]
        var failures: [BranchDeletionResult.Failure] = []
        for name in order where keys.contains(where: { $0.project == name }) {
            guard let owner = store(of: name), let folder = project?.repositoryFolder(of: name) else { continue }
            let git = owner.services.git
            do {
                async let merged = git.mergedBranches(in: folder)
                let refs = try await git.refs(in: folder)
                sources[name] = BranchSource(
                    refs: refs,
                    remotes: remotes(of: name),
                    merged: try await merged,
                    holders: owner.branchHolders
                )
            } catch {
                let message = ProjectStore.message(of: error)
                for ref in refs(of: name) where keys.contains(BranchKey(project: name, ref: ref.fullName)) {
                    let item = BranchDeletionPlan.Item(key: BranchKey(project: name, ref: ref.fullName), ref: ref)
                    failures.append(.init(item: item, message: message))
                }
            }
        }
        return (BranchDeletionPlan.make(keys, sources: sources, order: order), failures)
    }

    /// What Undo needs to put a local branch back, read before it is deleted.
    private func undoRecord(
        of item: BranchDeletionPlan.Item,
        in owner: ProjectStore,
        folder: URL
    ) async throws -> BranchDeletionUndo.Branch {
        BranchDeletionUndo.Branch(
            key: item.key,
            name: item.ref.name,
            target: item.ref.target,
            tracking: try await owner.services.git.tracking(of: item.ref.name, in: folder),
            isFavourite: owner.isFavourite(item.ref)
        )
    }

    /// Drops from the Branch filter each branch deleted from every project it showed.
    private func clearBranchFilter(ifDeleted deleted: [BranchDeletionPlan.Item]) {
        var cleared = filters
        cleared.branches.removeAll { branch in
            let gone = Set(deleted.filter { $0.ref.name == branch.ref }.map(\.key.project))
            guard !gone.isEmpty else { return false }
            return !projectOrder.contains { name in
                (branch.project == nil || branch.project == name) && !gone.contains(name)
                    && refs(of: name).contains { $0.name == branch.ref }
            }
        }
        filters = cleared
    }

    /// Reads the log and the projects' git state again after their branches changed.
    func reloadAfterBranchChange(in names: Set<String?>) async {
        await reload()
        for name in projectOrder where names.contains(name) {
            await store(of: name)?.refreshGit()
        }
    }
}
