import DrakkarCore
import DrakkarServices
import Foundation
import os

/// Keeps deleted worktrees in the trash while Undo is offered, then purges them, their teardowns first.
///
/// Undo lasts ``undoWindow`` and ends when the app quits. Entries an earlier run left go at the first sweep
/// once their Undo is over; entries of this run that outlived a failed purge go once they are older than
/// ``maxAge``. An entry whose teardown failed stays until the user runs it again or erases the entry.
final class TrashKeeper {
    /// How long a Delete can be undone.
    static let undoWindow: Duration = .seconds(120)
    /// How old a trash entry of this run no Undo is waiting for may get before it is purged.
    static let maxAge: TimeInterval = 600
    /// How often the trash is checked for entries to purge.
    static let sweepInterval: Duration = .seconds(300)

    /// What one Delete put in the trash.
    struct Batch {
        var records: [TrashedWorktree]
        /// The linked workspace Delete both dissolved; Undo links its members again.
        var link: WorkspaceLink?
        var isBusy = false
        var timer: Task<Void, Never>?
    }

    static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    private let services: StoreServices
    /// When this run started: the sweep purges entries left from before at once.
    private let launched: Date
    private var batches: [UUID: Batch] = [:]
    /// The record files of entries whose failed teardown runs again or which are erased anyway.
    private var retrying: Set<URL> = []
    private var sweeper: Task<Void, Never>?

    init(services: StoreServices, launched: Date = Date()) {
        self.services = services
        // Records keep whole seconds: an entry made in the second this run started is this run's.
        self.launched = Date(timeIntervalSince1970: launched.timeIntervalSince1970.rounded(.down))
    }

    /// Remembers what a removal trashed and purges it once the Undo window closes.
    ///
    /// Several removals of one Delete, such as the members of a linked workspace, share `batch`.
    func keep(_ records: [TrashedWorktree], batch: UUID, link: WorkspaceLink? = nil) {
        guard !records.isEmpty else { return }
        var kept = batches[batch] ?? Batch(records: [])
        kept.records += records
        kept.link = kept.link ?? link
        if kept.timer == nil {
            kept.timer = Task { [weak self] in
                try? await Task.sleep(for: Self.undoWindow)
                guard !Task.isCancelled else { return }
                await self?.purge(batch)
            }
        }
        batches[batch] = kept
    }

    /// Takes a batch out of the keeper for Undo; `nil` when it is purged or being restored already.
    func takeForUndo(_ batch: UUID) -> Batch? {
        guard var kept = batches[batch], !kept.isBusy else { return nil }
        kept.timer?.cancel()
        kept.timer = nil
        batches[batch] = nil
        return kept
    }

    /// Ends Undo for everything in the trash now and purges it, without waiting for the window to close.
    func purgeWaiting() async {
        for batch in Array(batches.keys) {
            await purge(batch)
        }
    }

    /// Purges a batch whose Undo window closed.
    private func purge(_ batch: UUID) async {
        guard var kept = batches[batch], !kept.isBusy else { return }
        kept.isBusy = true
        batches[batch] = kept
        let result = await services.worktrees.purge(kept.records, teardown: .run)
        batches[batch] = nil
        note(result)
    }

    /// Purges the trash left from earlier runs now and every ``sweepInterval``.
    ///
    /// - Parameter scope: Returns the settings and the open projects whose trash is checked.
    func startSweeping(scope: @escaping () -> (Settings, [URL])) {
        sweeper?.cancel()
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                let (settings, projects) = scope()
                await self?.sweep(settings: settings, projects: projects, now: Date())
                try? await Task.sleep(for: Self.sweepInterval)
            }
        }
    }

    func stop() {
        sweeper?.cancel()
        for batch in batches.values {
            batch.timer?.cancel()
        }
    }

    /// Purges the entries no Undo is waiting for and whose teardown did not fail
    /// (``TrashedWorktree/isSweepable(now:launched:undo:maxAge:)``).
    func sweep(settings: Settings, projects: [URL], now: Date) async {
        let records = await services.worktrees.trashedWorktrees(settings: settings, projects: projects)
        // Re-check after await: a Delete may have started an Undo window meanwhile.
        let undo = TimeInterval(Self.undoWindow.components.seconds)
        let due = records.filter { record in
            batches[record.batch] == nil && !retrying.contains(record.recordFile)
                && record.isSweepable(now: now, launched: launched, undo: undo, maxAge: Self.maxAge)
        }
        guard !due.isEmpty else { return }
        note(await services.worktrees.purge(due, teardown: .run))
    }

    /// Returns the entries whose teardown failed at the purge, still in the trash.
    func failedTeardowns(settings: Settings, projects: [URL]) async -> [TrashedWorktree] {
        await services.worktrees.trashedWorktrees(settings: settings, projects: projects)
            .filter { $0.failedTeardown != nil }
            .sorted { $0.deletedAt > $1.deletedAt }
    }

    /// Purges one entry whose teardown failed: runs the teardown again first with `.run`, or erases it
    /// without one with `.skip`.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    func retry(_ record: TrashedWorktree, teardown: TeardownAtPurge) async -> PurgeResult? {
        guard batches[record.batch] == nil, retrying.insert(record.recordFile).inserted else { return nil }
        defer { retrying.remove(record.recordFile) }
        let result = await services.worktrees.purge([record], teardown: teardown)
        note(result)
        return result
    }

    /// Keeps the purge's teardown runs as the projects' last teardown of a deleted workspace and logs what
    /// stayed.
    private func note(_ result: PurgeResult) {
        for done in result.teardowns {
            let project = URL(filePath: done.record.projectRoot, directoryHint: .isDirectory)
            services.workspaceRuns.recordRemoved(
                RemovedWorkspaceRun(workspace: done.record.teardown?.workspace ?? done.record.name, run: done.run),
                in: PathKey.normalized(project)
            )
        }
        for failure in result.failures {
            Self.log.error(
                "Purging \(failure.record.name, privacy: .private) left something: \(failure.reason, privacy: .private)"
            )
        }
    }
}

extension AppStore {
    /// Brings back everything one Delete put in the trash and links a linked workspace's members again.
    ///
    /// Closed tabs do not open again: the user picks up the workspace from the sidebar. Agents kept with
    /// their last screens belong to it again, stopped.
    ///
    /// - Returns: The worktrees that stayed in the trash, with why; `nil` when the batch is purged or
    ///   being restored already.
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]? {
        guard let kept = trash.takeForUndo(batch) else { return nil }
        let failures = await services.worktrees.restore(kept.records)
        if let link = kept.link, failures.isEmpty { await relinkIfWhole(link) }
        for root in Set(kept.records.map(\.projectRoot)) {
            await project(at: URL(filePath: root, directoryHint: .isDirectory))?.refreshGit()
        }
        restoreRetiredTabs(
            batch: batch,
            in: kept.records.map { URL(filePath: $0.originalPath, directoryHint: .isDirectory) }
        )
        return failures
    }

    /// The trashed worktrees whose teardown failed at the purge, newest first: they stay in the trash until
    /// ``runTeardownAgain(_:)`` passes or ``eraseWithoutTeardown(_:)`` erases them.
    package func failedTeardowns() async -> [TrashedWorktree] {
        await trash.failedTeardowns(settings: settings, projects: projects.map(\.project.root))
    }

    /// Runs the teardown of a trashed worktree again and erases the worktree when it passes; when it fails
    /// again, the entry stays, marked with the new run.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    package func runTeardownAgain(_ record: TrashedWorktree) async -> PurgeResult? {
        await trash.retry(record, teardown: .run)
    }

    /// Erases a trashed worktree whose teardown failed without running it: what it cleans up stays.
    ///
    /// - Returns: What the purge did; `nil` when the entry is being purged or restored already.
    package func eraseWithoutTeardown(_ record: TrashedWorktree) async -> PurgeResult? {
        await trash.retry(record, teardown: .skip)
    }
}
