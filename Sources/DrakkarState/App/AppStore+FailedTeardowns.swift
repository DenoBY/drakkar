import DrakkarCore
import DrakkarServices
import Foundation

/// A notice about the teardown the trash purge runs for a deleted workspace, shown in the window of its
/// project; a project that is not open shows it once it opens.
///
/// `ws-3 · teardown failed` stays until it is closed: the folder waits in the trash. Run teardown again
/// turns it into `ws-3 · running teardown`, then `ws-3 erased` or the failure again; Erase anyway into
/// `ws-3 erased`.
package struct TeardownNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The teardown failed (``TrashedWorktree/failedTeardown``): the entry stays in the trash.
        case failed
        /// Run teardown again runs it now.
        case running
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

    /// True while Run teardown again runs the teardown of `entry`.
    package func isRunningTeardown(_ entry: TrashedWorktree) -> Bool {
        runningTeardowns.contains(entry.recordFile)
    }

    /// Reads the trashed worktrees whose teardown failed at the purge, newest first: they stay in the trash
    /// until ``runTeardownAgain(_:)`` passes or ``eraseWithoutTeardown(_:)`` erases them.
    ///
    /// - Returns: The entries, which ``failedTeardownEntries`` keeps too.
    @discardableResult
    package func failedTeardowns() async -> [TrashedWorktree] {
        let entries = await trash.failedTeardowns(settings: settings, projects: projects.map(\.project.root))
        failedTeardownEntries = entries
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
        guard runningTeardowns.insert(entry.recordFile).inserted else { return nil }
        let before = teardownNotices.first { $0.entry.recordFile == entry.recordFile }
        showTeardownNotice(TeardownNotice(entry: entry, kind: .running))
        let result = await trash.retry(entry, teardown: .run)
        runningTeardowns.remove(entry.recordFile)
        guard let result else {
            if let before { showTeardownNotice(before) } else { dropTeardownNotice(of: entry) }
            return nil
        }
        await show(result, of: entry, tornDown: true)
        return result
    }

    /// Erases a trashed worktree whose teardown failed without running it: what it cleans up stays.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    @discardableResult
    package func eraseWithoutTeardown(_ entry: TrashedWorktree) async -> PurgeResult? {
        guard !runningTeardowns.contains(entry.recordFile),
            let result = await trash.retry(entry, teardown: .skip)
        else { return nil }
        await show(result, of: entry, tornDown: false)
        return result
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

    /// Shows what Run teardown again (`tornDown`) or Erase anyway did to `entry`, with the failed
    /// teardowns read again: an erase that failed may have left the entry or only its branch.
    private func show(_ result: PurgeResult, of entry: TrashedWorktree, tornDown: Bool) async {
        let file = entry.recordFile
        let failure = result.failures.first { $0.record.recordFile == file }
        let ran = result.teardowns.first { $0.record.recordFile == file }
        await failedTeardowns()
        // Re-check after await: another purge may have shown a newer notice of the entry meanwhile.
        guard !runningTeardowns.contains(file) else { return }
        let kind: TeardownNotice.Kind
        if let failure {
            // A teardown that ran and failed again; anything else left something for another reason.
            let failedAgain = ran.map { !$0.run.succeeded && $0.run.result != .cancelled } ?? false
            kind = failedAgain ? .failed : .leftover(reason: failure.reason)
        } else {
            kind = .erased(tornDown: tornDown)
        }
        showTeardownNotice(TeardownNotice(entry: failure?.record ?? entry, kind: kind))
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
        failedTeardownEntries.removeAll { $0.recordFile == entry.recordFile }
    }
}
