import DrakkarModel
import DrakkarServices
import Foundation

/// Tells which file events under the project's watched folders call for a git refresh.
///
/// Agents' copies and other worktrees nested in a watched folder change all the time while an agent
/// works, and none of it shows in the project's own counts. Git's records of worktrees always matter:
/// they change when a copy is made or removed.
nonisolated struct WorktreeEventFilter: Sendable, Hashable {
    /// Folders whose events are ignored.
    private var ignored: [String] = []
    /// Folders whose events always count.
    private var kept: [String] = []

    /// Creates the filter.
    ///
    /// - Parameters:
    ///   - ignoring: Absolute paths of folders whose events are ignored; give every spelling FSEvents
    ///     may report, such as `/private/var/…` and `/var/…`.
    ///   - keeping: Absolute paths of folders whose events count even inside an ignored one.
    init(ignoring: [String] = [], keeping: [String] = []) {
        ignored = ignoring.map { PathKey.plain($0) }
        kept = keeping.map { PathKey.plain($0) }
    }

    /// Returns whether a change at `path` can change what the project shows.
    func isRelevant(_ path: String) -> Bool {
        if kept.contains(where: { PathKey.isWithin(path, $0) }) {
            return true
        }
        return !ignored.contains { PathKey.isWithin(path, $0) }
    }

    /// Returns what a batch of events calls for: the whole pass after a rescan or an empty batch (the
    /// paths are not known), the relevant paths otherwise, `nil` when none is relevant.
    func refreshScope(for events: [FileEvent]) -> GitRefreshScope? {
        if events.isEmpty || events.contains(where: { $0.flags.contains(.mustRescan) }) { return .full }
        let relevant = Set(events.map(\.path).filter(isRelevant))
        return relevant.isEmpty ? nil : .paths(relevant)
    }

    /// The spellings of a folder's path FSEvents and git may use: the real one (`/private/var/…`), the key
    /// without `/private` (`/var/…`) and the one given.
    @MainActor static func spellings(of folder: URL) -> [String] {
        let paths = [PathKey.standard(folder), PathKey.normalized(folder), PathKey.real(folder)]
        var unique: [String] = []
        for path in paths where !unique.contains(path) {
            unique.append(path)
        }
        return unique
    }
}
