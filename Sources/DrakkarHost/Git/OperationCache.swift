import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What ``CLIGitClient`` keeps between reads of a stopped merge or rebase, by working copy: a refresh while
/// nothing stopped costs one file check, and one while a stop waits reads the refs and attributes once.
final class OperationCache: Sendable {
    /// A value kept for one stop or one set of paths of it.
    struct Keyed<Value: Sendable>: Sendable {
        var key: String
        var value: Value
    }

    /// The files of a stop (what a merge brought, what the commit a rebase replays changes) as the index and
    /// the work tree had them when Drakkar first read the stop: a later edit of one of them is lost by an
    /// abort, an earlier one is the stop's.
    struct Snapshot: Sendable {
        /// Mode, object and stage of each index entry, by path; several stages joined.
        var index: [String: String]
        /// Mode and object of each tracked file of the work tree, by path.
        var workTree: [String: String]
    }

    /// Where git keeps `rebase-merge`, `rebase-apply` and `MERGE_HEAD`.
    private let statePaths = Mutex<[String: [String]]>([:])
    /// The name of what comes in, by stop and branch.
    private let incomingNames = Mutex<[String: Keyed<String>]>([:])
    /// The `merge` attribute of the unmerged paths, by stop and paths.
    private let attributes = Mutex<[String: Keyed<[String: String]>]>([:])
    /// The files of a stop itself, by stop: what a merge brings, or what the commit a rebase replays changes.
    private let stopFiles = Mutex<[String: Keyed<Set<String>>]>([:])
    /// The snapshot of a stop's files, taken once per stop in its own task.
    private let snapshots = Mutex<[String: Keyed<Task<Snapshot?, Never>>]>([:])
    /// The kinds of the conflicts no edit resolves, by stop, paths, their stages and the folders on disk.
    private let kinds = Mutex<[String: Keyed<[String: ConflictKind]>]>([:])
    /// The subject of the commit a rebase replays, by its hash.
    private let subjects = Mutex<[String: Keyed<String>]>([:])

    private static func slot(_ repository: URL) -> String {
        repository.path(percentEncoded: false)
    }

    /// The state paths of `repository`, `nil` when unknown or when its git directory is gone, as after the
    /// worktree was removed and made again elsewhere.
    func statePaths(of repository: URL) -> [String]? {
        let slot = Self.slot(repository)
        guard let paths = statePaths.withLock({ $0[slot] }) else { return nil }
        let gitDirectory = paths[2].lastIndex(of: "/").map { String(paths[2][..<$0]) } ?? paths[2]
        guard FileManager.default.fileExists(atPath: gitDirectory) else {
            statePaths.withLock { $0[slot] = nil }
            return nil
        }
        return paths
    }

    func setStatePaths(_ paths: [String], of repository: URL) {
        statePaths.withLock { $0[Self.slot(repository)] = paths }
    }

    func incomingName(of repository: URL, key: String) -> String? {
        Self.value(incomingNames, repository, key)
    }

    func setIncomingName(_ name: String, of repository: URL, key: String) {
        incomingNames.withLock { $0[Self.slot(repository)] = Keyed(key: key, value: name) }
    }

    func attributes(of repository: URL, key: String) -> [String: String]? {
        Self.value(attributes, repository, key)
    }

    func setAttributes(_ values: [String: String], of repository: URL, key: String) {
        attributes.withLock { $0[Self.slot(repository)] = Keyed(key: key, value: values) }
    }

    func kinds(of repository: URL, key: String) -> [String: ConflictKind]? {
        Self.value(kinds, repository, key)
    }

    func setKinds(_ values: [String: ConflictKind], of repository: URL, key: String) {
        kinds.withLock { $0[Self.slot(repository)] = Keyed(key: key, value: values) }
    }

    func stopFiles(of repository: URL, key: String) -> Set<String>? {
        Self.value(stopFiles, repository, key)
    }

    func setStopFiles(_ paths: Set<String>, of repository: URL, key: String) {
        stopFiles.withLock { $0[Self.slot(repository)] = Keyed(key: key, value: paths) }
    }

    func subject(of repository: URL, commit: String) -> String? {
        Self.value(subjects, repository, commit)
    }

    func setSubject(_ subject: String, of repository: URL, commit: String) {
        subjects.withLock { $0[Self.slot(repository)] = Keyed(key: commit, value: subject) }
    }

    /// Starts the snapshot of a stop with `take` unless one was started for it already.
    func startSnapshot(of repository: URL, key: String, _ take: @escaping @Sendable () async -> Snapshot?) {
        snapshots.withLock { snapshots in
            let slot = Self.slot(repository)
            guard snapshots[slot]?.key != key else { return }
            snapshots[slot] = Keyed(key: key, value: Task { await take() })
        }
    }

    /// The snapshot of a stop, waiting for it while it is being taken; `nil` when none was started.
    func snapshot(of repository: URL, key: String) async -> Snapshot? {
        guard let task = Self.value(snapshots, repository, key) else { return nil }
        return await task.value
    }

    private static func value<Value>(_ store: borrowing Mutex<[String: Keyed<Value>]>, _ repository: URL, _ key: String)
        -> Value?
    {
        store.withLock { $0[slot(repository)] }.flatMap { $0.key == key ? $0.value : nil }
    }
}
