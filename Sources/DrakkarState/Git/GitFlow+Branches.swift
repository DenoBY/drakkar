import DrakkarModel
import Foundation

extension GitFlow {
    // MARK: - New branch and Checkout

    /// Opens New branch…, starting from `base` when given.
    @discardableResult
    package func showNewBranch(_ project: ProjectStore, base: String? = nil) async -> NewBranchStore? {
        guard project.repository.isGit, !isBusy else { return nil }
        return await presentNewBranch(NewBranchStore(project: project, base: base), for: project)
    }

    /// Opens New branch in all projects… of a folder of several repositories.
    @discardableResult
    package func showNewBranchInAllProjects(_ root: ProjectStore) async -> NewBranchStore? {
        guard root.repository.isMultiRepo, !isBusy else { return nil }
        return await presentNewBranch(NewBranchStore(allProjectsOf: root), for: root)
    }

    private func presentNewBranch(_ store: NewBranchStore, for project: ProjectStore) async -> NewBranchStore? {
        await store.load()
        weak var shown: (any GitShownDialog)?
        let close = closing({ shown }, for: project)
        let dialog = GitDialog.newBranch(
            store,
            onCreate: { [weak self, weak project] in
                Task {
                    guard let self, let project, let report = await store.create() else { return }
                    close()
                    self.tell(report, for: project)
                    await self.log.reload()
                }
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
        guard shown != nil else { return nil }
        return store
    }

    /// Opens Checkout tag or revision….
    ///
    /// - Parameter project: The project whose main checkout changes.
    /// - Returns: The window's model once it is shown and loading, `nil` when it was not shown.
    @discardableResult
    package func showCheckout(_ project: ProjectStore) async -> CheckoutStore? {
        guard project.repository.isGit, !isBusy else { return nil }
        let store = CheckoutStore(project: project, details: services(for: project).details)
        weak var shown: (any GitShownDialog)?
        let close = closing({ shown }, for: project)
        let dialog = GitDialog.checkout(
            store,
            onCheckout: { [weak self, weak project] in
                Task {
                    guard let self, let project, let report = await store.checkout() else { return }
                    close()
                    self.tell(report, for: project)
                    await self.log.reload()
                }
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
        guard shown != nil else { return nil }
        Task { await store.load() }
        return store
    }

    /// Checks out `ref` in the main checkout, then shows the notice and reads the Git log again.
    ///
    /// As in the Checkout window, a refusal shows its reason in a red notice. A second Checkout while one
    /// runs, or one while a Git dialog is open or an update runs, is ignored: two at once would race for git's
    /// index lock.
    package func checkOut(_ ref: BranchRef, in project: ProjectStore) async {
        let report: GitActionReport?
        do {
            report = try await actions.checkOut(ref, in: project, details: services(for: project).details)
        } catch {
            post(.message(NoticeMessage(.error, title: "Checkout failed", detail: ErrorText.of(error))), for: project)
            return
        }
        guard let report else { return }
        tell(report, for: project)
        await log.reload()
    }

    // MARK: - Merge, Rebase and Cherry-pick

    /// Runs Merge or Rebase of a branch's menu in the corner of the status bar, then tells its outcome: a notice
    /// with View commits, the stop with Resolve in Commit, or git's refusal.
    ///
    /// - Parameters:
    ///   - mode: Merge `branch` into the main checkout's branch, or rebase that branch onto it.
    ///   - branch: The branch, as its menu names it.
    ///   - project: Its repository.
    /// - Returns: The work; `nil` when it did not start.
    @discardableResult
    package func integrate(_ mode: PullMode, _ branch: String, in project: ProjectStore) -> Task<Void, Never>? {
        actions.integrate(mode, branch, in: project, details: services(for: project).details) { [weak self, log] in
            self?.tell($0, for: project)
            await log.reload()
        }
    }

    /// Runs Cherry-pick in the corner of the status bar, then tells its outcome as Merge does.
    ///
    /// - Returns: The work; `nil` when it did not start.
    @discardableResult
    package func cherryPick(_ commit: String, in project: ProjectStore) -> Task<Void, Never>? {
        actions.cherryPick(commit, in: project, details: services(for: project).details) { [weak self, log] in
            self?.tell($0, for: project)
            await log.reload()
        }
    }

    private func tell(_ outcome: BranchIntegration.Outcome, for project: ProjectStore) {
        switch outcome {
        case .done(let report): tell(report, for: project)
        case .stopped(let operation): post(.project(.operationStopped(operation)), category: nil, for: project)
        case .failed(let message): post(.message(message), for: project)
        }
    }

    // MARK: - Rename

    /// Opens Rename branch… for a local branch of the window's Git log; after a rename, posts its notice and
    /// reads the log again.
    ///
    /// - Parameters:
    ///   - project: The project whose window shows the form: the Git log's own, or a repository of its folder of
    ///     several.
    ///   - key: The local branch as the window's Git log keys it: by project in a folder of several repositories.
    /// - Returns: The form's model once it is shown, `nil` when it was not shown.
    @discardableResult
    package func showRenameBranch(_ project: ProjectStore, key: BranchKey) async -> BranchRenameStore? {
        // A remote branch has no Rename. Another Git dialog of the window keeps this one from showing.
        guard project.repository.hasRepositories, key.ref.hasPrefix("refs/heads/"), !isBusy else { return nil }
        let log = log
        let store = BranchRenameStore(log: log, key: key)
        await store.load()
        weak var shown: (any GitShownDialog)?
        let close = closing({ shown }, for: project)
        let dialog = GitDialog.renameBranch(
            store,
            onRename: { [weak self, weak project] in
                Task {
                    guard let self, let project, let result = await store.rename() else { return }
                    close()
                    self.post(.branchRenamed(result), for: project)
                    await log.reload()
                }
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
        guard shown != nil else { return nil }
        return store
    }

    /// Retry on origin on the notice of a renamed branch: does again what origin refused and tells how it went;
    /// a Retry that does nothing says why in a red notice.
    ///
    /// - Returns: True once it told the outcome of the rename; false when the Retry did nothing.
    package func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) async -> Bool {
        do throws(BranchRenameError) {
            let result = try await log.retryRenameOnOrigin(retry)
            post(.branchRenamed(result), for: project)
            return true
        } catch {
            let message = NoticeMessage(
                .error,
                title: "Not renamed on origin",
                detail: error.message,
                alert: error.output.isEmpty ? nil : error.output.joined(separator: "\n")
            )
            post(.message(message), for: project)
            return false
        }
    }

    // MARK: - Delete

    /// Deletes the branches of `plan`, picked in the tree of the Git log or in a branch menu: merged local ones go
    /// at once, the others once the question about them is agreed to, then `Deleted 6 branches` with Undo for the
    /// local ones.
    ///
    /// - Parameters:
    ///   - plan: The branches to delete.
    ///   - project: A project of the log's window.
    ///   - asking: Asks even when `plan` would not, as the item picked promised a question.
    /// - Returns: The work; `nil` when no branch goes.
    @discardableResult
    package func deleteBranches(
        _ plan: BranchDeletionPlan,
        of project: ProjectStore,
        asking: Bool = false
    ) -> Task<Void, Never>? {
        guard !plan.going.isEmpty else { return nil }
        return Task { [self, weak project] in
            guard let project else { return }
            guard plan.asks || asking else {
                await delete(plan, of: project)
                return
            }
            let lost = await log.lostCommits(of: plan)
            ask(plan, lost: lost, of: project)
        }
    }

    /// Delete… of a branch the Git log has not read yet: reads the log, then plans and asks, as its `…` promised.
    package func deleteBranchOnceRead(_ ref: BranchRef, of project: ProjectStore) async {
        await log.reload()
        deleteBranches(log.deletionPlan(for: [key(of: ref, in: project)]), of: project, asking: true)
    }

    private func ask(_ plan: BranchDeletionPlan, lost: [BranchKey: Int], of project: ProjectStore) {
        weak var shown: (any GitShownDialog)?
        let close = closing({ shown }, for: project)
        let dialog = GitDialog.deleteBranches(
            BranchDeletionQuestion(plan: plan, lost: lost),
            onDelete: { [weak self, weak project] in
                close()
                Task {
                    guard let self, let project else { return }
                    await self.delete(plan, of: project)
                }
            },
            onCancel: close
        )
        shown = present(dialog, for: project)
    }

    /// Deletes and tells what went, with Undo for the local branches; a deletion while another or an Undo
    /// runs is ignored.
    private func delete(_ plan: BranchDeletionPlan, of project: ProjectStore) async {
        guard let result = await log.deleteBranches(plan) else { return }
        // A reply to the user's own Delete, with its Undo: it always shows.
        post(.branchesDeleted(result), category: nil, for: project)
    }

    /// Undo on the notice of deleted branches: brings the local ones back and closes the notice.
    ///
    /// What git refused gets a notice of its own. An Undo while another deletion runs is ignored, and the
    /// notice stays.
    @discardableResult
    package func undoBranchDeletion(
        _ undo: BranchDeletionUndo,
        in project: ProjectStore,
        notice: UUID
    ) -> Task<Void, Never> {
        Task { [weak self, log] in
            guard let restored = await log.undoDeletion(undo) else { return }
            guard let window = self?.window, window.noticeUndone(notice, for: project) else { return }
            guard !restored.failureLines.isEmpty else { return }
            window.post(.branchesRestored(restored), category: nil, for: project)
        }
    }
}
