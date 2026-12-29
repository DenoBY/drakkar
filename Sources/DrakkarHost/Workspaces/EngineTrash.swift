import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The one keeper of the machine's trash: keeps what each Delete put there while Undo is offered, then purges it, its
/// teardowns first; sweeps what an earlier run left once its Undo is over; brings a Delete back for an Undo.
///
/// Every Delete on the machine is kept here, those a client runs too (`workspace.trash.keep`), and a client's purge or
/// Undo goes through here (``purging(_:_:)``, ``restoring(_:_:)``): a timer, a sweep and a client never work on one
/// entry at once. A client only mirrors what is kept, for its notices.
actor EngineTrash {
    /// How long a Delete can be undone before the purge.
    static let undoWindow = Duration.seconds(120)

    /// The Undo window a client asks for in `seconds`, held to the keeper's own whatever number it sends.
    static func clientUndo(seconds: Double) -> Duration {
        let longest = Double(undoWindow.components.seconds)
        return .milliseconds(Int64((min(max(seconds, 0), longest) * 1000).rounded()))
    }
    /// How long a teardown at the purge may run before it is stopped and kept as failed.
    static let teardownLimit = Duration.seconds(600)
    /// How long an entry this run trashed may stay in the trash at most, should its own purge not come.
    static let maxAge: TimeInterval = 600
    /// How often laying a project out sweeps its trash again.
    static let sweepInterval: TimeInterval = 300

    /// Erases trashed worktrees for good, their teardowns run as parts of a job a stop reaches.
    typealias Purge =
        @Sendable (_ records: [TrashedWorktree], _ teardown: TeardownAtPurge, _ runs: TeardownRuns) async -> PurgeResult

    /// What one Delete put in the trash, kept while its Undo is offered.
    private struct Kept {
        var records: [TrashedWorktree]
        var timer: Task<Void, Never>?
        /// When its Undo ends and its purge starts.
        var undoEnds: ContinuousClock.Instant?
    }

    /// A worktree a Delete kept here put in the trash, which still holds its branch.
    struct HeldBranch: Sendable {
        var record: TrashedWorktree
        /// How long Undo is offered still; `nil` once it is over and the purge is under way.
        var undoLeft: Duration?
    }

    private let remover: any WorkspaceRemover
    private let erase: Purge
    private let undo: Duration
    /// Gets each purge the keeper starts by itself: what it did and the Deletes whose Undo is over.
    private let told: @Sendable (TrashPurge) async -> Void
    private var batches: [UUID: Kept] = [:]
    /// When this run started, to the second: an entry trashed before it has no purge waiting.
    private let launched: Date
    /// The record files a purge or an Undo works on now.
    private var busy: Set<URL> = []
    /// When each project laid out, with its root, was last swept.
    private var laidOut: [String: Date] = [:]
    /// The original folders an Undo is bringing back: they are not gone for good meanwhile.
    private var restoring: [String: Int] = [:]

    /// - Parameters:
    ///   - remover: Brings trashed worktrees back and reads the trash.
    ///   - purge: Erases them, `nil` to erase with `remover` in the caller's task.
    ///   - undo: How long Undo lasts at most.
    ///   - launched: When this run started.
    ///   - told: Gets each purge the keeper starts by itself.
    init(
        remover: any WorkspaceRemover,
        purge: Purge? = nil,
        undo: Duration = EngineTrash.undoWindow,
        launched: Date = Date(),
        told: @escaping @Sendable (TrashPurge) async -> Void
    ) {
        self.remover = remover
        erase = purge ?? { records, teardown, _ in await remover.purge(records, teardown: teardown) }
        self.undo = undo
        self.launched = Date(timeIntervalSince1970: launched.timeIntervalSince1970.rounded(.down))
        self.told = told
    }

    /// Purges what an earlier run left in the trash of the projects once its Undo window is over, and what this run
    /// left past ``maxAge``: an entry whose teardown failed stays for the user.
    ///
    /// A trash that cannot be read purges nothing: the next sweep reads it again.
    ///
    /// - Parameters:
    ///   - root: The workspace root of the projects.
    ///   - projects: Roots of their main checkouts.
    ///   - now: The current time.
    func sweep(root: URL?, projects: [URL], now: Date = Date()) async {
        let records = await remover.trashedWorktrees(root: root, projects: projects)
        // Re-check after await: a Delete may have started an Undo window, or a purge or an Undo begun, meanwhile.
        let undo = TimeInterval(undo.components.seconds)
        let kept = Set(batches.values.flatMap(\.records).map(\.recordFile))
        let due = records.filter { record in
            !kept.contains(record.recordFile) && !busy.contains(record.recordFile)
                && record.isSweepable(now: now, launched: launched, undo: undo, maxAge: Self.maxAge)
        }
        guard !due.isEmpty else { return }
        let result = await purging(due) { await erase($0, .run(limit: Self.teardownLimit), .inline) }
        await told(TrashPurge(batches: Array(Set(due.map(\.batch))), result: result))
    }

    /// Sweeps the trash of a project as it is laid out: the first time this run lays it out, as what an earlier run
    /// left there waits for no one, then at most once per ``sweepInterval``, as a project is laid out again on each look
    /// at its list.
    func sweepOnLayout(root: URL?, project: URL, now: Date = Date()) async {
        let key = PathKey.normalized(project) + "|" + (root.map(PathKey.normalized) ?? "")
        if let last = laidOut[key], now.timeIntervalSince(last) < Self.sweepInterval { return }
        laidOut[key] = now
        await sweep(root: root, projects: [project], now: now)
    }

    /// Keeps what one Delete trashed and purges it once its Undo window closes.
    ///
    /// Several removals of one Delete, such as the projects of a workspace of several repositories, share `batch`; an
    /// entry kept already is not kept twice.
    ///
    /// - Parameters:
    ///   - records: What the Delete trashed.
    ///   - batch: The Delete.
    ///   - undo: How long its Undo lasts, no longer than this keeper's own; `nil` for its own.
    func keep(_ records: [TrashedWorktree], batch: UUID, undo: Duration? = nil) {
        var kept = batches[batch] ?? Kept(records: [])
        let known = Set(kept.records.map(\.recordFile))
        kept.records += records.filter { !known.contains($0.recordFile) }
        guard !kept.records.isEmpty else { return }
        if kept.timer == nil {
            let wait = min(undo ?? self.undo, self.undo)
            kept.timer = purgeTimer(batch, after: wait)
            kept.undoEnds = .now + wait
        }
        batches[batch] = kept
    }

    /// Returns the worktrees of the projects at the normalized `roots` that Deletes kept here hold in the trash with
    /// their branches.
    func heldBranches(in roots: Set<String>) -> [HeldBranch] {
        batches.values.flatMap { kept in
            let undoLeft = kept.timer == nil ? nil : kept.undoEnds.map { max(.zero, $0 - .now) }
            return kept.records.filter { record in
                let project = URL(filePath: record.projectRoot, directoryHint: .isDirectory)
                return record.branch != nil && roots.contains(PathKey.normalized(project))
            }
            .map { HeldBranch(record: $0, undoLeft: undoLeft) }
        }
    }

    /// True while what `batch` trashed waits for its purge.
    func keeps(_ batch: UUID) -> Bool {
        batches[batch] != nil
    }

    /// True while the worktree that was at `folder` may come back: its Delete is kept with Undo offered, or being
    /// purged or undone.
    func offersUndo(of folder: URL) -> Bool {
        let key = PathKey.normalized(folder)
        return restoring[key] != nil
            || batches.values.contains { kept in
                kept.records.contains { PathKey.normalized($0.originalPath) == key }
            }
    }

    /// Brings trashed worktrees back with `body`, for an Undo: their Deletes stop waiting for the purge first.
    ///
    /// An entry a purge works on now is not brought back; an Undo that reached no machine keeps its Deletes, with Undo
    /// offered for a new window.
    func restoring(
        _ records: [TrashedWorktree],
        _ body: @Sendable ([TrashedWorktree]) async -> [RestoreFailure]
    ) async -> [RestoreFailure] {
        let erasing = records.filter { busy.contains($0.recordFile) }
        let free = records.filter { !busy.contains($0.recordFile) }
        let taken = take(free)
        let keys = free.map { PathKey.normalized($0.originalPath) }
        busy.formUnion(free.map(\.recordFile))
        for key in keys { restoring[key, default: 0] += 1 }
        let failures = free.isEmpty ? [] : await body(free)
        busy.subtract(free.map(\.recordFile))
        for key in keys {
            restoring[key, default: 1] -= 1
            if restoring[key] == 0 { restoring[key] = nil }
        }
        if !failures.isEmpty, failures.allSatisfy(\.notReached) {
            for (batch, records) in taken { keep(records, batch: batch) }
        }
        return failures + erasing.map { RestoreFailure(record: $0, reason: "it is being erased for good") }
    }

    /// Erases trashed worktrees for good with `body`, for a client's purge: their Deletes stop waiting for it.
    ///
    /// An entry another purge or an Undo works on now is left to it.
    func purging(
        _ records: [TrashedWorktree],
        _ body: @Sendable ([TrashedWorktree]) async -> PurgeResult
    ) async -> PurgeResult {
        let taken = records.filter { busy.contains($0.recordFile) }
        let free = records.filter { !busy.contains($0.recordFile) }
        _ = take(free)
        busy.formUnion(free.map(\.recordFile))
        var result = free.isEmpty ? PurgeResult() : await body(free)
        busy.subtract(free.map(\.recordFile))
        result.failures += taken.map { PurgeFailure(record: $0, reason: "another purge is working on it") }
        return result
    }

    /// Brings trashed worktrees back, for a client's Undo.
    func restore(_ records: [TrashedWorktree]) async -> [RestoreFailure] {
        let remover = remover
        return await restoring(records) { await remover.restore($0) }
    }

    /// Brings back all a Delete put here.
    ///
    /// - Returns: What it had put here and what of that stays; `nil` once its Undo is over.
    func undo(_ batch: UUID) async -> (records: [TrashedWorktree], failures: [RestoreFailure])? {
        guard let kept = batches[batch], kept.timer != nil else { return nil }
        return (kept.records, await restore(kept.records))
    }

    /// Erases trashed worktrees as a client's purge does, its teardowns run where `runs` says.
    func purge(_ records: [TrashedWorktree], teardown: TeardownAtPurge, runs: TeardownRuns) async -> PurgeResult {
        let erase = erase
        return await purging(records) { await erase($0, teardown, runs) }
    }

    /// Takes `records` out of the Deletes that wait for their purge, a Delete with none left stopping its timer.
    ///
    /// - Returns: What was taken of each Delete.
    private func take(_ records: [TrashedWorktree]) -> [UUID: [TrashedWorktree]] {
        let files = Set(records.map(\.recordFile))
        var taken: [UUID: [TrashedWorktree]] = [:]
        for (batch, var kept) in batches {
            let mine = kept.records.filter { files.contains($0.recordFile) }
            guard !mine.isEmpty else { continue }
            taken[batch] = mine
            kept.records.removeAll { files.contains($0.recordFile) }
            if kept.records.isEmpty {
                kept.timer?.cancel()
                batches[batch] = nil
            } else {
                batches[batch] = kept
            }
        }
        return taken
    }

    /// Purges `batch` once `wait` is over.
    private func purgeTimer(_ batch: UUID, after wait: Duration) -> Task<Void, Never> {
        // swiftlint:disable:next unowned_task - its handle is returned
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.purge(batch)
        }
    }

    /// Purges a Delete whose Undo window closed; it stays kept while it goes, as Undo may still be on its way.
    private func purge(_ batch: UUID) async {
        guard let records = batches[batch]?.records else { return }
        // Its timer is this task: an Undo of another entry must not cancel the teardowns under way.
        batches[batch]?.timer = nil
        let free = records.filter { !busy.contains($0.recordFile) }
        busy.formUnion(free.map(\.recordFile))
        let result = await erase(free, .run(limit: Self.teardownLimit), .inline)
        busy.subtract(free.map(\.recordFile))
        // Re-check after await: a removal of the same Delete may have trashed more meanwhile, which waits anew.
        let purged = Set(free.map(\.recordFile))
        let added = (batches[batch]?.records ?? []).filter { !purged.contains($0.recordFile) }
        batches[batch] = nil
        keep(added, batch: batch)
        await told(TrashPurge(batches: [batch], result: result))
    }

    /// Stops waiting: what is kept stays in the trash for the next run's sweep.
    func stop() {
        for kept in batches.values { kept.timer?.cancel() }
        batches = [:]
    }
}
