import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Keeps what the engine's own Deletes put in the trash while Undo would be offered, then purges it, its teardowns
/// first, on the host's machine: a server without a Mac purges its own.
///
/// The window keeps what the removals it runs itself trashed (`TrashKeeper` of the app); the timings are the same.
/// A server's engine sweeps what an earlier run left in a project's trash too (``sweep(root:projects:now:)``): no
/// window keeps it there.
actor EngineTrash {
    /// How long a Delete can be undone before the purge.
    static let undoWindow = Duration.seconds(120)
    /// How long a teardown at the purge may run before it is stopped and kept as failed.
    static let teardownLimit = Duration.seconds(600)
    /// How long an entry this run trashed may stay in the trash at most, should its own purge not come.
    static let maxAge: TimeInterval = 600

    private let remover: any WorkspaceRemover
    private let undo: Duration
    /// Gets each purge: what it did and the Deletes whose Undo is over.
    private let told: @Sendable (TrashPurge) async -> Void
    private var batches: [UUID: Task<Void, Never>] = [:]
    /// When this run started, to the second: an entry trashed before it has no purge waiting.
    private let launched: Date
    /// The record files a sweep is purging.
    private var sweeping: Set<URL> = []

    init(
        remover: any WorkspaceRemover,
        undo: Duration = EngineTrash.undoWindow,
        launched: Date = Date(),
        told: @escaping @Sendable (TrashPurge) async -> Void
    ) {
        self.remover = remover
        self.undo = undo
        self.launched = Date(timeIntervalSince1970: launched.timeIntervalSince1970.rounded(.down))
        self.told = told
    }

    /// Purges what an earlier run left in the trash of the projects once its Undo window is over, and what this run
    /// left past ``maxAge``, as the window's sweep does: an entry whose teardown failed stays for the user.
    ///
    /// - Parameters:
    ///   - root: The workspace root of the projects.
    ///   - projects: Roots of their main checkouts.
    ///   - now: The current time.
    func sweep(root: URL?, projects: [URL], now: Date = Date()) async {
        let records = await remover.trashedWorktrees(root: root, projects: projects)
        // Re-check after await: a Delete may have started an Undo window, or another sweep a purge, meanwhile.
        let undo = TimeInterval(undo.components.seconds)
        let due = records.filter { record in
            batches[record.batch] == nil && !sweeping.contains(record.recordFile)
                && record.isSweepable(now: now, launched: launched, undo: undo, maxAge: Self.maxAge)
        }
        guard !due.isEmpty else { return }
        let files = Set(due.map(\.recordFile))
        sweeping.formUnion(files)
        defer { sweeping.subtract(files) }
        let result = await remover.purge(due, teardown: .run(limit: Self.teardownLimit))
        await told(TrashPurge(batches: Array(Set(due.map(\.batch))), result: result))
    }

    /// Keeps what one Delete trashed and purges it once the Undo window closes.
    func keep(_ records: [TrashedWorktree], batch: UUID) {
        guard !records.isEmpty, batches[batch] == nil else { return }
        let wait = undo
        batches[batch] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.purge(records, batch: batch)
        }
    }

    /// True while what `batch` trashed waits for its purge.
    func keeps(_ batch: UUID) -> Bool {
        batches[batch] != nil
    }

    private func purge(_ records: [TrashedWorktree], batch: UUID) async {
        let result = await remover.purge(records, teardown: .run(limit: Self.teardownLimit))
        batches[batch] = nil
        await told(TrashPurge(batches: [batch], result: result))
    }

    /// Stops waiting: what is kept stays in the trash for the window's sweep.
    func stop() {
        for timer in batches.values { timer.cancel() }
        batches = [:]
    }
}
