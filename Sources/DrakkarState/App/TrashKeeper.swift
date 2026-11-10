import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import os

/// Keeps deleted worktrees in the trash while Undo is offered, then purges them, their teardowns first.
///
/// Undo lasts ``undo`` and ends when the app quits. Entries an earlier run left go at the first sweep
/// once their Undo is over; entries of this run that outlived a failed purge go once they are older than
/// ``maxAge``. An entry whose teardown failed stays until the user runs it again or erases the entry.
final class TrashKeeper {
    /// How long a Delete can be undone.
    static let undoWindow: Duration = .seconds(120)
    /// How old a trash entry of this run no Undo is waiting for may get before it is purged.
    static let maxAge: TimeInterval = 600
    /// How often the trash is checked for entries to purge.
    static let sweepInterval: Duration = .seconds(300)
    /// How long a teardown at the purge may run before it is stopped and kept as failed: one that never
    /// ends would hold every purge after it.
    static let teardownLimit: Duration = .seconds(600)

    /// What one Delete put in the trash.
    struct Batch {
        var records: [TrashedWorktree]
        /// The workspace of several repositories Delete removed; Undo brings its record back.
        var group: WorkspaceGroup?
        var isBusy = false
        var timer: Task<Void, Never>?
    }

    static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// How long a Delete of this run can be undone: ``undoWindow``, shorter in a scenario.
    var undo = TrashKeeper.undoWindow
    /// Gets what each purge Drakkar starts by itself did, after the Undo window or at a sweep.
    var onPurge: ((PurgeResult) -> Void)?
    /// Gets each Delete whose Undo is over: its batch was purged.
    var onBatchGone: ((UUID) -> Void)?
    private let services: StoreServices
    /// When this run started: the sweep purges entries left from before at once.
    private let launched: Date
    private var batches: [UUID: Batch] = [:]
    /// What Deletes this Mac's host ran put in the trash, which the host purges: kept here only to be known.
    private var elsewhere: [UUID: [TrashedWorktree]] = [:]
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
    /// Several removals of one Delete, such as the projects of a workspace of several repositories, share
    /// `batch`.
    func keep(_ records: [TrashedWorktree], batch: UUID, group: WorkspaceGroup? = nil) {
        guard !records.isEmpty else { return }
        var kept = batches[batch] ?? Batch(records: [])
        kept.records += records
        kept.group = kept.group ?? group
        if kept.timer == nil { kept.timer = purgeTimer(batch) }
        batches[batch] = kept
    }

    /// Purges `batch` once the Undo window closes.
    private func purgeTimer(_ batch: UUID) -> Task<Void, Never> {
        let wait = undo
        return Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.purge(batch)
        }
    }

    /// Returns true while what `batch` put in the trash can be undone.
    func holds(_ batch: UUID) -> Bool {
        batches[batch].map { !$0.isBusy } ?? false
    }

    /// Returns true while what `batch` put in the trash is kept, its Undo running or not.
    func keeps(_ batch: UUID) -> Bool {
        batches[batch] != nil || elsewhere[batch] != nil
    }

    /// Returns true while a Delete of the workspace at the normalized `path` is kept here, its Undo running or not.
    func keepsWorkspace(at path: String) -> Bool {
        let held = { (record: TrashedWorktree) in
            PathKey.normalized(URL(filePath: record.originalPath, directoryHint: .isDirectory)) == path
        }
        return batches.values.contains { kept in
            kept.group.map { PathKey.normalized($0.folder) == path } == true || kept.records.contains(where: held)
        } || elsewhere.values.joined().contains(where: held)
    }

    /// Returns true when the worktree that was at `path` is in the trash with Undo still offered.
    func offersUndo(of path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return (batches.values.flatMap(\.records) + elsewhere.values.joined()).contains {
            PathKey.normalized(URL(filePath: $0.originalPath)) == key
        }
    }

    /// Knows what a Delete this Mac's host ran put in the trash, until the host tells it purged it (``took(_:)``).
    func keepElsewhere(_ records: [TrashedWorktree], batch: UUID) {
        guard !records.isEmpty else { return }
        elsewhere[batch, default: []] += records
    }

    /// Takes what a purge of this Mac's host's trash did, as a purge of its own.
    func took(_ purge: TrashPurge) {
        for batch in purge.batches { elsewhere[batch] = nil }
        note(purge.result)
        onPurge?(purge.result)
        for batch in purge.batches { onBatchGone?(batch) }
    }

    /// Starts the Undo of a batch: returns it, kept busy until ``finishUndo(_:)``; `nil` when it is purged or
    /// being restored already.
    ///
    /// While it is restored ``offersUndo(of:)`` stays true: a check that runs meanwhile must not take its
    /// folders for gone for good.
    func takeForUndo(_ batch: UUID) -> Batch? {
        guard var kept = batches[batch], !kept.isBusy else { return nil }
        kept.timer?.cancel()
        kept.timer = nil
        kept.isBusy = true
        batches[batch] = kept
        return kept
    }

    /// Gives back a batch whose Undo did not reach its machine: nothing moved, so Undo is offered again for a new
    /// window.
    func giveBack(_ batch: UUID) {
        guard var kept = batches[batch] else { return }
        kept.isBusy = false
        kept.timer = purgeTimer(batch)
        batches[batch] = kept
    }

    /// Ends the Undo of a batch once its folders are back and listed.
    func finishUndo(_ batch: UUID) {
        batches[batch] = nil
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
        let result = await services.worktrees.purge(kept.records, teardown: .run(limit: Self.teardownLimit))
        batches[batch] = nil
        note(result)
        onPurge?(result)
        onBatchGone?(batch)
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
            batches[record.batch] == nil && elsewhere[record.batch] == nil && !retrying.contains(record.recordFile)
                && record.isSweepable(now: now, launched: launched, undo: undo, maxAge: Self.maxAge)
        }
        guard !due.isEmpty else { return }
        let result = await services.worktrees.purge(due, teardown: .run(limit: Self.teardownLimit))
        note(result)
        onPurge?(result)
        for batch in Set(due.map(\.batch)) { onBatchGone?(batch) }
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
    /// How long a Delete can be undone before the purge; a scenario shortens it to reach the purge.
    package var trashUndoWindow: Duration {
        get { trash.undo }
        set { trash.undo = newValue }
    }

    /// Brings back everything one Delete put in the trash, and the record of a workspace of several
    /// repositories it removed.
    ///
    /// Closed tabs do not open again: the user picks up the workspace from the sidebar. Agents kept with
    /// their last screens belong to it again, stopped.
    ///
    /// - Returns: The worktrees that stayed in the trash, with why; `nil` when the batch is purged or
    ///   being restored already. An Undo that did not reach the machine keeps the batch, Undo offered again.
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]? {
        guard let kept = trash.takeForUndo(batch) else { return nil }
        let failures = await services.worktrees.restore(kept.records)
        if !failures.isEmpty, failures.allSatisfy(\.notReached) {
            trash.giveBack(batch)
            return failures
        }
        defer { trash.finishUndo(batch) }
        if let group = kept.group { await restoreGroup(group) }
        // A workspace that stayed in the trash, such as when another took its folder, takes no task back.
        if failures.isEmpty {
            noteDeletionUndoneInBacklogs(batch)
            inbox.record(.deletionUndone(batch: batch))
        }
        // A project of a folder of several repositories is read by a member store, which no window shows;
        // the members go first, as the folder's own store reads its workspaces from them.
        let readers = Set(kept.records.map(\.projectRoot)).flatMap { root in
            stores(at: URL(filePath: root, directoryHint: .isDirectory))
        }
        for store in readers.sorted(by: { $0.owner != nil && $1.owner == nil }) { await store.refreshGit() }
        if let group = kept.group { await project(at: group.root)?.syncGroupModels() }
        await restoreRetiredTabs(
            batch: batch,
            in: kept.records.map { URL(filePath: $0.originalPath, directoryHint: .isDirectory) }
                + (kept.group.map { [$0.folder] } ?? [])
        )
        return failures
    }
}
