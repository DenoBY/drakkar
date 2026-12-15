import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Keeps the last setup, teardown and full setup run of each workspace, and the last teardown of a workspace each
/// project deleted.
///
/// Workspaces and projects are named by their normalized path. Calls are synchronous and take effect at once, so a
/// workspace forgotten before a new one records at its path never loses the new one's run.
package protocol WorkspaceRunRecording: Sendable {
    /// Keeps `run` as the last setup, teardown or full setup of the workspace at `workspace`.
    func record(_ run: WorkspaceCommandRun, as command: PendingWorkspaceCommands.Command, in workspace: String)
    /// Keeps `run`, the teardown of a workspace that was then deleted, as the last one of `project`.
    func recordRemoved(_ run: RemovedWorkspaceRun, in project: String)
    /// Drops what is kept for the workspace at `workspace`, which is gone or about to be made anew.
    func forget(_ workspace: String)
    /// The last runs of the workspace at `workspace`, `nil` when none is known.
    func lastRuns(in workspace: String) -> WorkspaceLastRuns?
    /// The last teardown of a workspace `project` deleted, `nil` when none is known.
    func lastRemoved(in project: String) -> RemovedWorkspaceRun?
    /// Returns once every change made before reached where the log is kept.
    func saved() async
}

extension WorkspaceRunRecording {
    /// A log kept where it is recorded has nothing to wait for.
    package func saved() async {}
}

/// A change of the workspace run log.
package enum WorkspaceRunChange: Sendable, Hashable, Codable {
    case record(WorkspaceCommandRun, as: PendingWorkspaceCommands.Command, workspace: String)
    case recordRemoved(RemovedWorkspaceRun, project: String)
    case forget(workspace: String)
}

/// What the workspace run log holds, as its file `workspace-runs.json` keeps it.
package struct WorkspaceRuns: Sendable, Hashable, Codable {
    /// Workspaces, and projects, kept at most; those whose last run is oldest go first.
    package static let keptWorkspaces = 50

    package var version = 1
    package var workspaces: [String: WorkspaceLastRuns] = [:]
    /// The last teardown of a deleted workspace, by project.
    package var removed: [String: RemovedWorkspaceRun] = [:]

    package init() {}

    /// Makes the change.
    package mutating func apply(_ change: WorkspaceRunChange) {
        switch change {
        case .record(let run, let command, let workspace):
            var entry = workspaces[workspace] ?? WorkspaceLastRuns()
            switch command {
            case .setup: entry.setup = run
            case .teardown: entry.teardown = run
            case .fullSetup: entry.fullSetup = run
            }
            workspaces[workspace] = entry
        case .recordRemoved(let run, let project):
            removed[project] = run
        case .forget(let workspace):
            workspaces[workspace] = nil
        }
        trim()
    }

    /// Drops the workspaces and the projects beyond ``keptWorkspaces`` whose last run is oldest.
    package mutating func trim() {
        Self.trim(&workspaces, by: \.latest)
        Self.trim(&removed, by: \.run.started)
    }

    private static func trim<Entry>(_ entries: inout [String: Entry], by date: KeyPath<Entry, Date>) {
        guard entries.count > keptWorkspaces else { return }
        let oldest = entries.sorted { $0.value[keyPath: date] < $1.value[keyPath: date] }
        for (key, _) in oldest.prefix(entries.count - keptWorkspaces) { entries[key] = nil }
    }
}

/// ``WorkspaceRunRecording`` read at once from memory, the log itself kept elsewhere: each change goes to `send` in
/// the order it was made, and what the log held comes in through ``adopt(_:)``; without `send`, in memory only.
///
/// A change made before ``adopt(_:)`` wins over what comes in: it is made again on top of it.
package final class WorkspaceRunCache: WorkspaceRunRecording {
    private struct Kept {
        var runs = WorkspaceRuns()
        /// The changes made before the log came in, `nil` once it did.
        var early: [WorkspaceRunChange]? = []
    }

    private let kept = Mutex(Kept())
    private let send: (@Sendable (WorkspaceRunChange) -> Void)?

    /// Creates a cache whose changes go to `send`, called with the lock held so they go in order; `nil` keeps the log
    /// in memory only, as if it came in empty.
    package init(send: (@Sendable (WorkspaceRunChange) -> Void)?) {
        self.send = send
        if send == nil { kept.withLock { $0.early = nil } }
    }

    /// Takes what the log held beneath the changes made meanwhile.
    package func adopt(_ stored: WorkspaceRuns) {
        kept.withLock { kept in
            var runs = stored
            for change in kept.early ?? [] { runs.apply(change) }
            kept.runs = runs
            kept.early = nil
        }
    }

    package func record(_ run: WorkspaceCommandRun, as command: PendingWorkspaceCommands.Command, in workspace: String)
    {
        change(.record(run, as: command, workspace: workspace))
    }

    package func recordRemoved(_ run: RemovedWorkspaceRun, in project: String) {
        change(.recordRemoved(run, project: project))
    }

    package func forget(_ workspace: String) {
        change(.forget(workspace: workspace))
    }

    package func lastRuns(in workspace: String) -> WorkspaceLastRuns? {
        kept.withLock { $0.runs.workspaces[workspace] }
    }

    package func lastRemoved(in project: String) -> RemovedWorkspaceRun? {
        kept.withLock { $0.runs.removed[project] }
    }

    private func change(_ change: WorkspaceRunChange) {
        kept.withLock { kept in
            kept.runs.apply(change)
            kept.early?.append(change)
            send?(change)
        }
    }
}
