import DrakkarServices
import Foundation

/// Tells which file events under the project's watched folders call for a git refresh.
///
/// Agents' copies and other worktrees nested in a watched folder change all the time while an agent
/// works, and none of it shows in the project's own counts. Git's records of worktrees always matter:
/// they change when a copy is made or removed.
nonisolated struct WorktreeEventFilter: Sendable, Hashable {
    /// Folders whose events are ignored, each ending with `/`.
    private var ignored: [String] = []
    /// Folders whose events always count, each ending with `/`.
    private var kept: [String] = []

    /// Creates the filter.
    ///
    /// - Parameters:
    ///   - ignoring: Absolute paths of folders whose events are ignored; give every spelling FSEvents
    ///     may report, such as `/private/var/…` and `/var/…`.
    ///   - keeping: Absolute paths of folders whose events count even inside an ignored one.
    init(ignoring: [String] = [], keeping: [String] = []) {
        ignored = ignoring.map(Self.folderPath)
        kept = keeping.map(Self.folderPath)
    }

    /// Returns whether a change at `path` can change what the project shows.
    func isRelevant(_ path: String) -> Bool {
        let item = Self.folderPath(path)
        if kept.contains(where: item.hasPrefix) {
            return true
        }
        return !ignored.contains(where: item.hasPrefix)
    }

    /// Returns whether a batch of events calls for a refresh: one relevant event or a rescan is enough.
    func needsRefresh(_ events: [FileEvent]) -> Bool {
        refreshScope(for: events) != nil
    }

    /// Returns what a batch of events calls for: the whole pass after a rescan or an empty batch (the
    /// paths are not known), the relevant paths otherwise, `nil` when none is relevant.
    func refreshScope(for events: [FileEvent]) -> GitRefreshScope? {
        if events.isEmpty || events.contains(where: { $0.flags.contains(.mustRescan) }) { return .full }
        let relevant = Set(events.map(\.path).filter(isRelevant))
        return relevant.isEmpty ? nil : .paths(relevant)
    }

    /// The path ending with one `/`, so a prefix matches whole components and the folder itself.
    private static func folderPath(_ path: String) -> String {
        path.hasSuffix("/") ? path : path + "/"
    }

    /// The spellings of a folder's path FSEvents and git may use: the canonical one (`/private/var/…`),
    /// the one with symlinks resolved by Foundation (`/var/…`) and the one given.
    @MainActor static func spellings(of folder: URL) -> [String] {
        var paths = [folder.standardizedFileURL.path(percentEncoded: false), PathKey.normalized(folder)]
        // A folder that is gone has no canonical path; the other spellings still match its events.
        if let canonical = try? folder.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath {
            paths.append(canonical)
        }
        var unique: [String] = []
        for path in paths.map(folderPath) where !unique.contains(path) {
            unique.append(path)
        }
        return unique
    }
}
