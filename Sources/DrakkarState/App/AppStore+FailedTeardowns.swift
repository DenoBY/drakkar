import DrakkarCore
import DrakkarServices
import Foundation

/// A notice about the teardown the trash purge runs for a deleted workspace, shown in the window of its
/// project; a project that is not open shows it once it opens.
///
/// `ws-3 · teardown failed` stays until it is closed: the folder waits in the trash. Run teardown again
/// turns it into `ws-3 · running teardown`, then `ws-3 erased` or the failure again; Erase anyway into
/// `ws-3 · erasing`, then `ws-3 erased`.
package struct TeardownNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The teardown failed (``TrashedWorktree/failedTeardown``): the entry stays in the trash.
        case failed
        /// Run teardown again runs it now.
        case running
        /// Erase anyway erases the folder now.
        case erasing
        /// The entry is erased: after its teardown passed, or without it (Erase anyway).
        case erased(tornDown: Bool)
        /// The purge left something of the entry, with why, such as a branch that got new commits.
        case leftover(reason: String)
    }

    package let id: UUID
    /// The trash entry as it was last read.
    package let entry: TrashedWorktree
    package let kind: Kind

    package init(id: UUID = UUID(), entry: TrashedWorktree, kind: Kind) {
        self.id = id
        self.entry = entry
        self.kind = kind
    }

    /// The main checkout of the project the workspace belonged to.
    package var project: URL {
        URL(filePath: entry.projectRoot, directoryHint: .isDirectory)
    }

    package var name: String {
        entry.workspaceName
    }

    package var title: String {
        switch kind {
        case .failed: "\(name) · teardown failed"
        case .running: "\(name) · running teardown"
        case .erasing: "\(name) · erasing"
        case .erased: "\(name) erased"
        case .leftover: "\(name) · not fully erased"
        }
    }

    /// The second line: why the teardown failed with its last line of output, the command that runs, or
    /// what the erase left.
    package var detail: String {
        switch kind {
        case .failed: entry.failedTeardown.map(Self.failure) ?? "The folder stays in the trash until teardown succeeds."
        case .running: entry.teardown?.command ?? ""
        case .erasing: "Without teardown; what it cleans up stays."
        case .erased(let tornDown):
            tornDown ? "Teardown finished." : "Teardown did not finish; what it cleans up is still there."
        case .leftover(let reason): reason.prefix(1).uppercased() + reason.dropFirst() + "."
        }
    }

    /// `Exited with code 1; the folder stays in the trash until teardown succeeds.` and the last line the
    /// teardown printed.
    package static func failure(_ run: WorkspaceCommandRun) -> String {
        let stays = "the folder stays in the trash until teardown succeeds."
        let how =
            switch run.result {
            case .failed(let status): "Exited with code \(status); "
            case .couldNotStart(let reason): "Did not start (\(reason)); "
            case .succeeded, .cancelled, .keptChanges, .notApproved: "Did not finish; "
            }
        let last = run.output.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return how + stays + (last.map { " \($0)" } ?? "")
    }
}

/// What runs on a trash entry whose teardown failed.
package enum TrashEntryWork: Sendable, Hashable {
    /// Run teardown again.
    case teardown
    /// Erase anyway.
    case erase
}

extension TrashedWorktree {
    /// The workspace's name, as Drakkar's tools called it: `ws-3`, or the folder's name.
    package var workspaceName: String {
        teardown?.workspace ?? name
    }
}

extension AppStore {
    /// The notices of teardowns the purge ran that `window` shows: those of the projects open in it.
    package func teardownNotices(in window: WindowModel) -> [TeardownNotice] {
        let roots = Set(window.projects.map { PathKey.normalized($0.project.root) })
        return teardownNotices.filter { roots.contains(PathKey.normalized($0.project)) }
    }

    /// Removes a teardown notice: closed, faded or replaced; the entry stays in Workspace settings.
    package func dismissTeardownNotice(id: UUID) {
        teardownNotices.removeAll { $0.id == id }
    }

    /// The trashed worktrees of the project at `root` whose teardown failed, newest first, as last read.
    package func failedTeardowns(of root: URL) -> [TrashedWorktree] {
        let key = PathKey.normalized(root)
        return failedTeardownEntries.filter {
            PathKey.normalized(URL(filePath: $0.projectRoot, directoryHint: .isDirectory)) == key
        }
    }

    /// True while Run teardown again or Erase anyway works on `entry`: its actions wait.
    package func isRunningTeardown(_ entry: TrashedWorktree) -> Bool {
        trashEntryWork[entry.recordFile] != nil
    }

    /// Reads the trashed worktrees whose teardown failed at the purge, newest first: they stay in the trash
    /// until ``runTeardownAgain(_:)`` passes or ``eraseWithoutTeardown(_:)`` erases them.
    ///
    /// A read that a purge's failure, Run teardown again or Erase anyway overtook leaves
    /// ``failedTeardownEntries`` as they made it.
    ///
    /// - Returns: The entries as read.
    @discardableResult
    package func failedTeardowns() async -> [TrashedWorktree] {
        let changes = failedTeardownChanges
        let entries = await readFailedTeardowns()
        // Re-check after await: a change made meanwhile is newer than this read.
        if changes == failedTeardownChanges { failedTeardownEntries = entries }
        return entries
    }

    /// Runs the teardown of a trashed worktree again and erases the worktree when it passes; when it fails
    /// again, the entry stays, marked with the new run.
    ///
    /// Its notice says `running teardown` meanwhile, then `erased` or `teardown failed` again.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    @discardableResult
    package func runTeardownAgain(_ entry: TrashedWorktree) async -> PurgeResult? {
        await work(.teardown, on: entry)
    }

    /// Erases a trashed worktree whose teardown failed without running it: what it cleans up stays.
    ///
    /// Its notice says `erasing` meanwhile, then `erased`.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    @discardableResult
    package func eraseWithoutTeardown(_ entry: TrashedWorktree) async -> PurgeResult? {
        await work(.erase, on: entry)
    }

    /// Shows a notice for each teardown that failed at a purge Drakkar started by itself, after the Undo
    /// window or at a sweep, such as the first after launch; teardowns that passed show nothing.
    func notePurge(_ result: PurgeResult) {
        let ran = Set(result.teardowns.map(\.record.recordFile))
        for failure in result.failures where failure.record.failedTeardown != nil {
            guard ran.contains(failure.record.recordFile) else { continue }
            keepFailed(failure.record)
            showTeardownNotice(TeardownNotice(entry: failure.record, kind: .failed))
        }
    }

    /// Runs `work` on `entry` with its notice and row marked meanwhile, then shows what it did.
    private func work(_ work: TrashEntryWork, on entry: TrashedWorktree) async -> PurgeResult? {
        let file = entry.recordFile
        guard trashEntryWork[file] == nil else { return nil }
        trashEntryWork[file] = work
        let before = teardownNotices.first { $0.entry.recordFile == file }
        showTeardownNotice(TeardownNotice(entry: entry, kind: work == .teardown ? .running : .erasing))
        let teardown: TeardownAtPurge = work == .teardown ? .run(limit: TrashKeeper.teardownLimit) : .skip
        let result = await trash.retry(entry, teardown: teardown)
        guard let result else {
            trashEntryWork[file] = nil
            if let before { showTeardownNotice(before) } else { dropTeardownNotice(of: entry) }
            return nil
        }
        let left = await readFailedTeardowns()
        trashEntryWork[file] = nil
        show(result, of: entry, left: left.first { $0.recordFile == file })
        return result
    }

    /// Shows what Run teardown again or Erase anyway did to `entry`; `left` is the entry as the trash
    /// holds it now, `nil` when it is gone.
    ///
    /// `erased` only when the folder went; an entry the purge found gone or moved back by hand goes from
    /// the list and its notice without a word.
    private func show(_ result: PurgeResult, of entry: TrashedWorktree, left: TrashedWorktree?) {
        let file = entry.recordFile
        if let left { keepFailed(left) } else { forgetFailed(entry) }
        let failure = result.failures.first { $0.record.recordFile == file }
        let ran = result.teardowns.first { $0.record.recordFile == file }
        let erased = result.erased.contains { $0.recordFile == file }
        if erased, failure == nil {
            showTeardownNotice(TeardownNotice(entry: entry, kind: .erased(tornDown: ran?.run.succeeded == true)))
        } else if let failure {
            // A teardown that ran and failed again, or ran past its limit: the purge marked the entry with
            // the run. Anything else, such as one stopped by quitting, left something for another reason.
            let failedAgain = ran.map { !$0.run.succeeded && failure.record.failedTeardown == $0.run } ?? false
            showTeardownNotice(
                TeardownNotice(entry: failure.record, kind: failedAgain ? .failed : .leftover(reason: failure.reason))
            )
        } else {
            dropTeardownNotice(of: entry)
        }
    }

    /// The trashed worktrees whose teardown failed, newest first, as the trash holds them now.
    private func readFailedTeardowns() async -> [TrashedWorktree] {
        await trash.failedTeardowns(settings: settings, projects: allStores.map(\.project.root))
    }

    /// Shows `notice` in place of the entry's earlier one.
    private func showTeardownNotice(_ notice: TeardownNotice) {
        dropTeardownNotice(of: notice.entry)
        teardownNotices.append(notice)
    }

    private func dropTeardownNotice(of entry: TrashedWorktree) {
        teardownNotices.removeAll { $0.entry.recordFile == entry.recordFile }
    }

    /// Keeps `entry` among the failed teardowns, in place of what was read of it before, newest first.
    private func keepFailed(_ entry: TrashedWorktree) {
        forgetFailed(entry)
        failedTeardownEntries.append(entry)
        failedTeardownEntries.sort { $0.deletedAt > $1.deletedAt }
    }

    private func forgetFailed(_ entry: TrashedWorktree) {
        failedTeardownChanges += 1
        failedTeardownEntries.removeAll { $0.recordFile == entry.recordFile }
    }
}
