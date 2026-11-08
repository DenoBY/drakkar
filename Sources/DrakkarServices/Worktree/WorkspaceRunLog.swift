import DrakkarModel
import Foundation
import Synchronization
import os

/// Keeps the last setup, teardown and full setup run of each workspace, and the last teardown of a
/// workspace each project deleted.
///
/// Workspaces and projects are named by their normalized path. Calls are synchronous and take effect at
/// once, so a workspace forgotten before a new one records at its path never loses the new one's run.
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
}

/// ``WorkspaceRunRecording`` kept across restarts in Drakkar's data folder (`workspace-runs.json`, 0600:
/// the output may hold keys), never in the repository; without a file, in memory only.
///
/// The file is read off the main actor once, right after the log is made; what is recorded or forgotten
/// before that wins over it. It is written after each change, the latest state last. The file is a cache:
/// one that cannot be read starts empty, and at most ``keptWorkspaces`` workspaces and as many projects
/// stay in it, each run's output already capped (``WorkspaceCommandRun``). Entries whose folder is gone
/// are dropped when it is read.
package final class WorkspaceRunLog: WorkspaceRunRecording {
    package static let fileName = "workspace-runs.json"
    /// Workspaces, and projects, kept at most; those whose last run is oldest go first.
    package static let keptWorkspaces = 50

    /// What the file holds.
    private struct Runs: Codable {
        var version = 1
        var workspaces: [String: WorkspaceLastRuns] = [:]
        /// The last teardown of a deleted workspace, by project.
        var removed: [String: RemovedWorkspaceRun] = [:]
    }

    private struct Kept {
        var runs = Runs()
        /// False until the file is read; until then nothing is written over it.
        var isLoaded = false
        /// Workspaces forgotten before the file was read, whose runs in it are not taken.
        var forgotten: Set<String> = []
        var changedBeforeLoad = false
        var loading: Task<Void, Never>?
        var revision = 0
        var lastWrite: Task<Void, Never>?
    }

    private let file: URL?
    private let kept = Mutex(Kept())
    private let writer = Writer()

    /// Creates a log kept in `file`, which it starts reading; `nil` keeps it in memory only.
    package init(file: URL?) {
        self.file = file
        guard let file else {
            kept.withLock { $0.isLoaded = true }
            return
        }
        // Unstructured: the file is read off the caller's actor while the app goes on starting.
        let loading = Task { [weak self] in
            let runs = Self.read(file)
            self?.adopt(runs)
        }
        kept.withLock { $0.loading = loading }
    }

    /// Creates the log of Drakkar's data folder `folder`.
    package convenience init(folder: AppSupportFolder) {
        self.init(file: folder.file(Self.fileName))
    }

    package func record(_ run: WorkspaceCommandRun, as command: PendingWorkspaceCommands.Command, in workspace: String)
    {
        change { runs in
            var entry = runs.workspaces[workspace] ?? WorkspaceLastRuns()
            switch command {
            case .setup: entry.setup = run
            case .teardown: entry.teardown = run
            case .fullSetup: entry.fullSetup = run
            }
            runs.workspaces[workspace] = entry
            Self.trim(&runs.workspaces, by: \.latest)
        }
    }

    package func recordRemoved(_ run: RemovedWorkspaceRun, in project: String) {
        change { runs in
            runs.removed[project] = run
            Self.trim(&runs.removed, by: \.run.started)
        }
    }

    package func forget(_ workspace: String) {
        let known = kept.withLock { kept in
            if !kept.isLoaded { kept.forgotten.insert(workspace) }
            return kept.runs.workspaces[workspace] != nil
        }
        guard known else { return }
        change { $0.workspaces[workspace] = nil }
    }

    package func lastRuns(in workspace: String) -> WorkspaceLastRuns? {
        kept.withLock { $0.runs.workspaces[workspace] }
    }

    package func lastRemoved(in project: String) -> RemovedWorkspaceRun? {
        kept.withLock { $0.runs.removed[project] }
    }

    /// Returns once the file is read and the latest change is in it.
    package func saved() async {
        await kept.withLock { $0.loading }?.value
        await kept.withLock { $0.lastWrite }?.value
    }

    private func change(_ body: (inout Runs) -> Void) {
        kept.withLock { kept in
            body(&kept.runs)
            guard kept.isLoaded else {
                kept.changedBeforeLoad = true
                return
            }
            write(&kept)
        }
    }

    /// Takes what the file held beneath what was recorded and forgotten meanwhile.
    private func adopt(_ stored: Runs) {
        kept.withLock { kept in
            var runs = stored
            for workspace in kept.forgotten { runs.workspaces[workspace] = nil }
            runs.workspaces.merge(kept.runs.workspaces) { _, recorded in recorded }
            runs.removed.merge(kept.runs.removed) { _, recorded in recorded }
            Self.trim(&runs.workspaces, by: \.latest)
            Self.trim(&runs.removed, by: \.run.started)
            kept.runs = runs
            kept.isLoaded = true
            kept.forgotten = []
            if kept.changedBeforeLoad { write(&kept) }
        }
    }

    private func write(_ kept: inout Kept) {
        guard let file else { return }
        kept.revision += 1
        let (runs, revision, writer) = (kept.runs, kept.revision, writer)
        kept.lastWrite = Task { await writer.write(runs, revision: revision, to: file) }
    }

    /// Drops the entries whose `date` is oldest beyond ``keptWorkspaces``.
    private static func trim<Entry>(_ entries: inout [String: Entry], by date: KeyPath<Entry, Date>) {
        guard entries.count > keptWorkspaces else { return }
        let oldest = entries.sorted { $0.value[keyPath: date] < $1.value[keyPath: date] }
        for (key, _) in oldest.prefix(entries.count - keptWorkspaces) { entries[key] = nil }
    }

    private static func read(_ file: URL) -> Runs {
        let data: Data?
        do {
            data = try JSONFile.read(file)
        } catch {
            log.error("Workspace runs not read: \(String(describing: error), privacy: .private)")
            return Runs()
        }
        guard let data else { return Runs() }
        guard var runs = try? JSONDecoder().decode(Runs.self, from: data), runs.version == 1 else {
            log.error("Workspace runs file is not readable; starting empty")
            return Runs()
        }
        let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
        runs.workspaces = runs.workspaces.filter { exists($0.key) }
        runs.removed = runs.removed.filter { exists($0.key) }
        return runs
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Writes the file, one change at a time, never an older state over a newer one.
    private actor Writer {
        private var written = 0

        func write(_ runs: Runs, revision: Int, to file: URL) {
            guard revision > written else { return }
            written = revision
            do {
                try JSONFile.write(try JSONFile.encode(runs, for: file), to: file)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: file.path(percentEncoded: false)
                )
            } catch {
                WorkspaceRunLog.log.error("Workspace runs not saved: \(String(describing: error), privacy: .private)")
            }
        }
    }
}

extension WorkspaceCommandRun {
    /// The run a setup or teardown came to.
    ///
    /// - Parameters:
    ///   - outcome: How the command ended.
    ///   - command: The command, as it was to run.
    ///   - started: When it started.
    ///   - duration: How long it took; kept only for a command that ran.
    package init(_ outcome: SetupOutcome, command: String, started: Date, duration: Duration) {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        switch outcome {
        case .finished(let result):
            let output = [result.stdoutText, result.stderrText]
                .map { $0.trimmingCharacters(in: .newlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            self.init(
                command: command,
                started: started,
                duration: seconds,
                result: result.succeeded ? .succeeded : .failed(status: result.status),
                output: output
            )
        // Stopped before it ended either way: "Did not finish".
        case .cancelled(let output):
            let output = output.trimmingCharacters(in: .newlines)
            self.init(command: command, started: started, duration: seconds, result: .cancelled, output: output)
        case .timedOut:
            self.init(command: command, started: started, duration: seconds, result: .cancelled, output: "")
        case .couldNotStart(let reason):
            self.init(
                command: command,
                started: started,
                duration: nil,
                result: .couldNotStart(reason: reason),
                output: ""
            )
        case .keptChanges(let path):
            self.init(command: command, started: started, duration: nil, result: .keptChanges(path: path), output: "")
        case .needsApproval(let waiting, _, _):
            self.init(command: waiting, started: started, duration: nil, result: .notApproved, output: "")
        }
    }
}
