import DrakkarCore
import Foundation
import Synchronization

/// What ``CLIGitClient`` keeps between reads of a stopped merge or rebase, by working copy: a refresh while
/// nothing stopped costs one file check, and one while a stop waits reads the refs and attributes once.
final class OperationCache: Sendable {
    /// A value kept for one stop or one set of paths of it.
    struct Keyed<Value: Sendable>: Sendable {
        var key: String
        var value: Value
    }

    /// The index and the work tree as they were when Drakkar first read a stop.
    struct Snapshot: Sendable {
        /// Mode, object and stage of each index entry, by path; several stages joined.
        var index: [String: String]
        /// Mode and object of each file of the work tree, ignored ones left out, by path.
        var workTree: [String: String]
        /// The files git stopped on: their resolutions are counted apart.
        var unmerged: Set<String>
    }

    /// Where git keeps `rebase-merge`, `rebase-apply` and `MERGE_HEAD`.
    private let statePaths = Mutex<[String: [String]]>([:])
    /// The name of what comes in, by stop and branch.
    private let incomingNames = Mutex<[String: Keyed<String>]>([:])
    /// The `merge` attribute of the unmerged paths, by stop and paths.
    private let attributes = Mutex<[String: Keyed<[String: String]>]>([:])
    private let snapshots = Mutex<[String: Keyed<Snapshot>]>([:])

    private static func slot(_ repository: URL) -> String {
        repository.path(percentEncoded: false)
    }

    /// The state paths of `repository`, `nil` when unknown or when its git directory is gone, as after the
    /// worktree was removed and made again elsewhere.
    func statePaths(of repository: URL) -> [String]? {
        let slot = Self.slot(repository)
        guard let paths = statePaths.withLock({ $0[slot] }) else { return nil }
        let gitDirectory = (paths[2] as NSString).deletingLastPathComponent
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

    func snapshot(of repository: URL, key: String) -> Snapshot? {
        Self.value(snapshots, repository, key)
    }

    func setSnapshot(_ snapshot: Snapshot, of repository: URL, key: String) {
        snapshots.withLock { $0[Self.slot(repository)] = Keyed(key: key, value: snapshot) }
    }

    private static func value<Value>(_ store: borrowing Mutex<[String: Keyed<Value>]>, _ repository: URL, _ key: String)
        -> Value?
    {
        store.withLock { $0[slot(repository)] }.flatMap { $0.key == key ? $0.value : nil }
    }
}
