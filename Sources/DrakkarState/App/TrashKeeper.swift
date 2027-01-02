import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What the app does as the trash's purges end.
@MainActor
protocol TrashKeeperDelegate: AnyObject {
    /// Takes what a purge Drakkar started by itself did, after the Undo window or at a sweep.
    func notePurge(_ result: PurgeResult)
    /// Takes a Delete whose Undo is over: its batch was purged.
    func batchGone(_ batch: UUID)
    /// Takes the folders of the Deletes a purge ended: nothing kept by their paths belongs to them any more.
    func foldersPurged(_ folders: [URL])
}

struct TrashedGroup {
    let record: WorkspaceGroup
    let rootProjects: [URL]
    let rootPreferences: ProjectPreferences
}

package struct UndoneDelete: Sendable {
    package let failures: [RestoreFailure]
    package let isWhole: Bool

    package var reason: String {
        failures.isEmpty
            ? DeleteWords.projectMissing : failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
    }

    package var isNotReached: Bool { !failures.isEmpty && failures.allSatisfy(\.notReached) }
}

/// Knows what Deletes put in the trash of this Mac while Undo is offered, as its host keeps it: the host's keeper of
/// the trash purges each Delete once its Undo is over and sweeps what earlier runs left (`EngineTrash`); the window
/// mirrors it for its notices, its Undo and its checks, and hands the host each Delete it runs itself.
///
/// Undo lasts ``undo`` and ends when the app quits. An entry whose teardown failed stays until the user runs it again
/// or erases the entry.
final class TrashKeeper {
    /// How long a Delete can be undone.
    static let undoWindow: Duration = .seconds(120)
    /// How often the host is asked to sweep the open projects' trash.
    static let sweepInterval: Duration = .seconds(300)
    /// How long a teardown at the purge may run before it is stopped and kept as failed: one that never
    /// ends would hold every purge after it.
    static let teardownLimit: Duration = .seconds(600)

    /// What one Delete put in the trash.
    struct Batch {
        var records: [TrashedWorktree]
        /// The workspace of several repositories Delete removed; Undo brings its record back.
        var group: TrashedGroup?
        /// Its Undo is over or under way: the host purges it, or it is coming back.
        var isBusy = false
        /// Ends its Undo as the host's purge starts.
        var timer: Task<Void, Never>?
        /// When its Undo ends.
        var undoEnds: ContinuousClock.Instant?
        /// The host of the server whose Delete it is, which keeps it there; `nil` for this Mac's.
        var server: HostWorkspaceDeletes?
        var order = 0

        /// The folders Undo brings back: the trashed worktrees and the folder of a workspace of several repositories.
        var folders: [URL] {
            records.map(\.original) + (group.map { [$0.record.folder] } ?? [])
        }

        func keepsWorkspace(at path: String) -> Bool {
            group.map { PathKey.normalized($0.record.folder) == path } == true
                || records.contains { PathKey.normalized($0.originalPath) == path }
        }
    }

    static let log = DrakkarLog(.workspaces)

    /// How long a Delete of this run can be undone: ``undoWindow``, shorter in a scenario.
    var undo = TrashKeeper.undoWindow
    /// Gets what each purge Drakkar starts by itself did, and each Delete whose Undo is over.
    weak var delegate: (any TrashKeeperDelegate)?
    private let services: StoreServices
    /// The host whose keeper of the trash keeps and purges what this Mac's Deletes trashed.
    private let host: HostWorkspaceDeletes
    private var batches: [UUID: Batch] = [:]
    private var batchesKnown = 0
    /// The record files of entries whose failed teardown runs again or which are erased anyway.
    private var retrying: Set<URL> = []
    private var sweeper: Task<Void, Never>?
    /// The last hand-over of a Delete to the host: an Undo, a purge or a sweep goes after it, or the host would keep
    /// entries already back or gone.
    private var handedOver: Task<Void, Never>?

    init(services: StoreServices, host: HostWorkspaceDeletes) {
        self.services = services
        self.host = host
    }

    /// Remembers what a removal of the window trashed and hands it to the host, which purges it once the Undo window
    /// closes.
    ///
    /// Several removals of one Delete, such as the projects of a workspace of several repositories, share
    /// `batch`.
    func keep(_ records: [TrashedWorktree], batch: UUID, group: TrashedGroup? = nil) {
        guard !records.isEmpty else { return }
        let undo = undo
        know(records, batch: batch, group: group, undo: undo)
        let host = host
        let previous = handedOver
        handedOver = Task {
            await previous?.value
            do {
                try await host.keep(records, batch: batch, undo: undo)
            } catch {
                // Not kept there: the host's sweep purges the entries later.
                Self.log.error("The host did not keep a Delete's trash", error: error)
            }
        }
    }

    /// Returns once every Delete handed over so far reached the host.
    private func handOver() async {
        await handedOver?.value
    }

    /// Knows what a Delete a host ran put in the trash, its Undo offered for `undo`, until the host purges it.
    ///
    /// The host tells the purge (``took(_:)``); Undo brings back the record of the workspace of several repositories
    /// `group`. A Delete a server ran is kept in the trash of `server`, whose Undo brings it back; `nil` stands for
    /// this Mac's.
    func keepElsewhere(
        _ records: [TrashedWorktree],
        batch: UUID,
        undo: Duration = TrashKeeper.undoWindow,
        group: TrashedGroup? = nil,
        on server: HostWorkspaceDeletes? = nil
    ) {
        know(records, batch: batch, group: group, undo: undo, server: server)
    }

    /// Mirrors what `batch` trashed, its Undo offered for `undo`.
    private func know(
        _ records: [TrashedWorktree],
        batch: UUID,
        group: TrashedGroup?,
        undo: Duration,
        server: HostWorkspaceDeletes? = nil
    ) {
        guard !records.isEmpty else { return }
        var kept = batches[batch] ?? newBatch()
        kept.records += records
        kept.group = kept.group ?? group
        kept.server = kept.server ?? server
        if kept.timer == nil, !kept.isBusy {
            kept.timer = undoTimer(batch, after: undo)
            kept.undoEnds = .now + undo
        }
        batches[batch] = kept
    }

    private func newBatch() -> Batch {
        defer { batchesKnown += 1 }
        return Batch(records: [], order: batchesKnown)
    }

    /// Ends the Undo of `batch` once `wait` is over, as the host starts its purge.
    private func undoTimer(_ batch: UUID, after wait: Duration) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.batches[batch]?.isBusy = true
            self?.batches[batch]?.timer = nil
        }
    }

    /// Returns true while what `batch` put in the trash can be undone.
    func holds(_ batch: UUID) -> Bool {
        batches[batch].map { !$0.isBusy } ?? false
    }

    /// Returns true while what `batch` put in the trash is kept, its Undo running or not.
    func keeps(_ batch: UUID) -> Bool {
        batches[batch] != nil
    }

    /// Returns true while Undo of `batch` would bring back `folder`: it is, or lies in, a folder the batch trashed.
    func bringsBack(_ folder: URL, of batch: UUID) -> Bool {
        guard let kept = batches[batch], !kept.isBusy else { return false }
        let key = PathKey.normalized(folder)
        return kept.folders.contains { PathKey.isWithin(key, PathKey.normalized($0)) }
    }

    /// Returns true while a Delete of the workspace at the normalized `path` is kept here, its Undo running or not.
    func keepsWorkspace(at path: String) -> Bool {
        batches.values.contains { $0.keepsWorkspace(at: path) }
    }

    /// Returns true while a Delete kept here after `batch` holds the workspace at the normalized `path`; false when
    /// `batch` is not kept here.
    func keepsWorkspace(at path: String, after batch: UUID) -> Bool {
        guard let order = batches[batch]?.order else { return false }
        return batches.values.contains { $0.order > order && $0.keepsWorkspace(at: path) }
    }

    /// A worktree a Delete kept here put in the trash that still holds a branch.
    struct HeldBranch {
        var record: TrashedWorktree
        /// The workspace of several repositories the worktree was a project of.
        var group: WorkspaceGroup?
        /// How long Undo is offered still; `nil` once it is over and the purge is under way.
        var undoLeft: Duration?
    }

    /// Returns the worktree of the project at `projectRoot` in the trash that holds `branch`, `nil` when none does.
    func holding(branch: String, in projectRoot: URL) -> HeldBranch? {
        let key = PathKey.normalized(projectRoot)
        for kept in batches.values {
            let held = kept.records.first { record in
                record.branch == branch
                    && PathKey.normalized(record.projectRoot) == key
            }
            guard let held else { continue }
            let undoLeft = kept.isBusy ? nil : kept.undoEnds.map { max(.zero, $0 - .now) }
            return HeldBranch(record: held, group: kept.group?.record, undoLeft: undoLeft)
        }
        return nil
    }

    /// Returns true when the worktree that was at `path` is in the trash with Undo still offered.
    func offersUndo(of path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return batches.values.flatMap(\.records).contains {
            PathKey.normalized($0.originalPath) == key
        }
    }

    /// Takes what a purge the host started by itself did: its Deletes are gone.
    func took(_ purge: TrashPurge) {
        var folders: [URL] = []
        for batch in purge.batches {
            batches[batch]?.timer?.cancel()
            folders += batches[batch]?.folders ?? []
            batches[batch] = nil
        }
        note(purge.result)
        delegate?.notePurge(purge.result)
        for batch in purge.batches { delegate?.batchGone(batch) }
        delegate?.foldersPurged(folders)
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
        kept.timer = undoTimer(batch, after: undo)
        kept.undoEnds = .now + undo
        batches[batch] = kept
    }

    /// Ends the Undo of a batch once its folders are back and listed.
    func finishUndo(_ batch: UUID) {
        batches[batch] = nil
    }

    /// Brings back what `batch` trashed through the host's keeper of the trash.
    ///
    /// - Returns: The worktrees that did not come back, with why.
    func restore(_ batch: Batch) async -> [RestoreFailure] {
        await handOver()
        return await (batch.server ?? host).restore(batch.records)
    }

    /// Ends Undo for everything in the trash now and has the host purge it, without waiting for the window to close.
    func purgeWaiting() async {
        for batch in Array(batches.keys) {
            guard var kept = batches[batch], !kept.isBusy else { continue }
            kept.timer?.cancel()
            kept.isBusy = true
            batches[batch] = kept
            await handOver()
            let result = await (kept.server ?? host).purge(kept.records, teardown: .run(limit: Self.teardownLimit))
            batches[batch] = nil
            note(result)
            delegate?.notePurge(result)
            delegate?.batchGone(batch)
            delegate?.foldersPurged(kept.folders)
        }
    }

    /// Asks the host to sweep the trash of the open projects now and every ``sweepInterval``.
    ///
    /// - Parameter scope: Returns the open projects whose trash is checked, each with the root of its workspaces.
    func startSweeping(scope: @escaping () -> [(project: URL, root: URL?)]) {
        sweeper?.cancel()
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                let projects = scope()
                for root in Set(projects.map(\.root)) {
                    await self?.sweep(root: root, projects: projects.filter { $0.root == root }.map(\.project))
                }
                try? await Task.sleep(for: Self.sweepInterval)
            }
        }
    }

    func stop() {
        sweeper?.cancel()
        for batch in batches.values {
            batch.timer?.cancel()
        }
        handedOver?.cancel()
    }

    /// Has the host purge the entries no Undo is waiting for and whose teardown did not fail, as its keeper of the
    /// trash finds them; what it purges comes as a purge the host started by itself (``took(_:)``).
    func sweep(root: URL?, projects: [URL]) async {
        await handOver()
        do {
            try await host.sweep(root: root, projects: projects)
        } catch {
            // The next sweep asks again.
            Self.log.error("The host did not sweep the trash", error: error)
        }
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
        let result = await host.purge([record], teardown: teardown)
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
                "Purging a trashed item left something",
                detail: "\(failure.record.name): \(failure.reason)"
            )
        }
    }
}

extension AppStore {
    /// How long a Delete can be undone before the purge; a scenario shortens it to reach the purge.
    package var trashUndoWindow: Duration {
        get { workspaceTrash.trash.undo }
        set { workspaceTrash.trash.undo = newValue }
    }

    /// Brings back everything one Delete put in the trash, and the record of a workspace of several
    /// repositories it removed.
    ///
    /// Tabs the user closed do not open again: the user picks up the workspace from the sidebar. The agents' tabs
    /// the Delete closed open again, their agents stopped.
    ///
    /// - Returns: The worktrees that stayed in the trash, with why; `nil` when the batch is purged or
    ///   being restored already. An Undo that did not reach the machine keeps the batch, Undo offered again.
    func undoDelete(_ batch: UUID) async -> UndoneDelete? {
        guard let kept = workspaceTrash.trash.takeForUndo(batch) else { return nil }
        let group = kept.group?.record
        if let group { workspaceGroups.startRestoring(group.id) }
        let failures = await workspaceTrash.trash.restore(kept)
        if !failures.isEmpty, failures.allSatisfy(\.notReached) {
            if let group { workspaceGroups.endRestoring(group.id) }
            workspaceTrash.trash.giveBack(batch)
            return UndoneDelete(failures: failures, isWhole: false)
        }
        var isWhole = failures.isEmpty
        if let trashed = kept.group, await workspaceGroups.restoreGroup(trashed) == false { isWhole = false }
        // A project of a folder of several repositories is read by a member store, which no window shows.
        let readers = Set(kept.records.map(\.projectRoot)).flatMap { root in
            appWindows.stores(at: URL(filePath: root, directoryHint: .isDirectory))
        }
        await showRestored(batch, in: readers, folders: kept.folders, isWhole: isWhole) {
            guard let group else { return }
            workspaceGroups.endRestoring(group.id)
            let folder = appWindows.project(at: group.root)
            // The row of a root that is a repository stayed out of its list until now.
            await folder?.refreshGit()
            await folder?.groups.syncGroupModels()
        }
        return UndoneDelete(failures: failures, isWhole: isWhole)
    }

    /// Shows what a device brought back of a Delete on this Mac or on `server`, as this window's own Undo shows it.
    func takeRestored(_ restored: TrashRestored, on server: HostID?) async {
        _ = workspaceTrash.trash.takeForUndo(restored.batch)
        if server == nil { await workspaceGroups.reload() }
        let keys = Set(restored.projects.map(PathKey.normalized))
        let stores = server == nil ? allStores : placeStores.filter { $0.services.server?.id == server }
        let readers = stores.filter { keys.contains(PathKey.normalized($0.project.root)) }
        await showRestored(restored.batch, in: readers, folders: restored.folders, isWhole: restored.isWhole) {
            for store in readers { await store.groups.syncGroupModels() }
        }
    }

    private func showRestored(
        _ batch: UUID,
        in readers: [ProjectStore],
        folders: [URL],
        isWhole: Bool,
        syncingGroup: () async -> Void = {}
    ) async {
        defer { workspaceTrash.trash.finishUndo(batch) }
        // A workspace that stayed in the trash, such as when another took its folder, takes no task back.
        if isWhole {
            backlogs.noteDeletionUndone(batch)
            inbox.record(.deletionUndone(batch: batch))
        }
        // A list read before Undo was over names the workspace in the markers a partial Undo cleared since.
        for store in readers { store.watch.noteWorkspacesChanged() }
        // The members go first, as the folder's own store reads its workspaces from them.
        for store in readers.sorted(by: { $0.owner != nil && $1.owner == nil }) { await store.refreshGit() }
        await syncingGroup()
        await deletes.restoreRetiredTabs(batch: batch, in: folders)
    }
}
