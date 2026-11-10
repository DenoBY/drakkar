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
actor EngineTrash {
    /// How long a Delete can be undone before the purge.
    static let undoWindow = Duration.seconds(120)
    /// How long a teardown at the purge may run before it is stopped and kept as failed.
    static let teardownLimit = Duration.seconds(600)

    private let remover: any WorkspaceRemover
    private let undo: Duration
    /// Gets each purge: what it did and the Deletes whose Undo is over.
    private let told: @Sendable (TrashPurge) async -> Void
    private var batches: [UUID: Task<Void, Never>] = [:]

    init(
        remover: any WorkspaceRemover,
        undo: Duration = EngineTrash.undoWindow,
        told: @escaping @Sendable (TrashPurge) async -> Void
    ) {
        self.remover = remover
        self.undo = undo
        self.told = told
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
