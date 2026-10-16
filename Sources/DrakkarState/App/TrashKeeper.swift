import DrakkarCore
import DrakkarServices
import Foundation
import os

/// Keeps deleted worktrees in the trash while Undo is offered, then purges them.
///
/// Undo lasts ``undoWindow`` and ends when the app quits. Entries left from an earlier run, or that
/// outlived a failed purge, go once they are older than ``maxAge``.
final class TrashKeeper {
    /// How long a Delete can be undone.
    static let undoWindow: Duration = .seconds(120)
    /// How old a trash entry no Undo is waiting for may get before it is purged.
    static let maxAge: TimeInterval = 600
    /// How often the trash is checked for entries past ``maxAge``.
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
    private var batches: [UUID: Batch] = [:]
    private var sweeper: Task<Void, Never>?

    init(services: StoreServices) {
        self.services = services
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
        let failures = await services.worktrees.purge(kept.records)
        batches[batch] = nil
        Self.logFailures(failures)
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

    /// Purges the entries older than ``maxAge`` that no Undo is waiting for.
    func sweep(settings: Settings, projects: [URL], now: Date) async {
        let records = await services.worktrees.trashedWorktrees(settings: settings, projects: projects)
        // Re-check after await: a Delete may have started an Undo window meanwhile.
        let expired = records.filter { record in
            batches[record.batch] == nil && record.isExpired(now: now, maxAge: Self.maxAge)
        }
        guard !expired.isEmpty else { return }
        Self.logFailures(await services.worktrees.purge(expired))
    }

    private static func logFailures(_ failures: [PurgeFailure]) {
        for failure in failures {
            log.error(
                "Purging \(failure.record.name, privacy: .private) left something: \(failure.reason, privacy: .private)"
            )
        }
    }
}

extension AppStore {
    /// Brings back everything one Delete put in the trash and links a linked workspace's members again.
    ///
    /// No tabs open: the user picks up the workspace from the sidebar.
    ///
    /// - Returns: The worktrees that stayed in the trash, with why; `nil` when the batch is purged or
    ///   being restored already.
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]? {
        guard let kept = trash.takeForUndo(batch) else { return nil }
        let failures = await services.worktrees.restore(kept.records)
        // A link missing a member would only show as broken; its members stay ordinary workspaces then.
        // A member erased instead of trashed, such as one on another volume, is as missing as one that
        // failed to come back.
        let restored = Set(kept.records.map { PathKey.normalized($0.original) })
        if let link = kept.link, failures.isEmpty,
            link.members.allSatisfy({ restored.contains(PathKey.normalized($0.worktree)) })
        {
            addLink(link)
            for member in link.members {
                do {
                    try await services.worktrees.setLinkID(link.id, of: member.worktree)
                } catch {
                    TrashKeeper.log.error("Restoring a link id failed: \(String(describing: error), privacy: .private)")
                }
            }
        }
        for root in Set(kept.records.map(\.projectRoot)) {
            await project(at: URL(filePath: root, directoryHint: .isDirectory))?.refreshGit()
        }
        return failures
    }
}
