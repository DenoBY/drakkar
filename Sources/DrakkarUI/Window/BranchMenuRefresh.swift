import DrakkarState
import Observation

/// Keeps an open branch menu in step with the git it shows: once a project's branch, counts, changes or
/// refs move, its rows are made again, the branches read again first when the refs moved.
///
/// A Checkout picked in a project's submenu of the menu of a folder of several repositories leaves the
/// menu open, and its rows name the branch each project is on.
@MainActor
final class BranchMenuRefresh {
    /// Makes the menu's rows from each project's ``ProjectGitState/lastBranchRefs``.
    typealias Rows = @MainActor () -> [MenuEntry]

    /// What the rows show of a project's git; a change makes them again.
    private struct Shown: Equatable {
        var store: ObjectIdentifier
        var branch: String
        var ahead: Int
        var behind: Int
        var uncommitted: Int
        var isUpToDate: Bool
        var holders: [String: String]
        var refsRevision: Int

        @MainActor
        init(_ store: ProjectStore) {
            self.store = ObjectIdentifier(store)
            branch = store.mainName
            ahead = store.gitState.ahead
            behind = store.gitState.behind
            uncommitted = store.gitState.uncommittedCount
            isUpToDate = store.gitState.isUpToDateWithUpstream
            holders = store.branchHolders
            refsRevision = store.gitState.refsRevision
        }
    }

    private weak var menu: PopupMenu?
    private let stores: @MainActor () -> [ProjectStore]
    private let rows: Rows
    private var shown: [Shown] = []
    private var reading: Task<Void, Never>?
    private var isStopped = false

    /// Reads the branches of `stores`.
    static func readRefs(of stores: [ProjectStore]) async {
        for store in stores {
            _ = await store.gitState.branchRefs()
        }
    }

    /// Starts following the projects of `menu`, just made from their branches ``readRefs(of:)`` read.
    ///
    /// - Parameters:
    ///   - menu: The open menu; it is followed until it closes or ``stop()``.
    ///   - stores: The projects whose git the rows show, read again on each change.
    ///   - rows: Makes the rows again.
    init(menu: PopupMenu, stores: @escaping @MainActor () -> [ProjectStore], rows: @escaping Rows) {
        self.menu = menu
        self.stores = stores
        self.rows = rows
        shown = track()
        if !staleStores.isEmpty { readStaleRefs() }
    }

    /// Stops following: the menu closed.
    func stop() {
        isStopped = true
        reading?.cancel()
    }

    private var isFollowing: Bool { !isStopped && menu != nil }

    private func track() -> [Shown] {
        withObservationTracking {
            stores().map(Shown.init)
        } onChange: { [weak self] in
            // onChange runs before the new value is stored; the next turn reads it.
            Task { @MainActor in self?.changed() }
        }
    }

    private func changed() {
        guard isFollowing else { return }
        let now = track()
        guard now != shown else { return }
        shown = now
        if staleStores.isEmpty {
            showRows()
        } else {
            readStaleRefs()
        }
    }

    /// The projects whose refs moved since their branches were read.
    private var staleStores: [ProjectStore] {
        stores().filter(\.gitState.branchRefsAreStale)
    }

    /// Reads the branches of the projects whose refs moved, then makes the rows again; one read at a time,
    /// and again for refs that moved during it.
    private func readStaleRefs() {
        guard reading == nil else { return }
        reading = Task { [weak self] in
            while let self, self.isFollowing, !Task.isCancelled {
                let stale = self.staleStores
                guard !stale.isEmpty else { break }
                await Self.readRefs(of: stale)
            }
            guard let self, !Task.isCancelled else { return }
            self.reading = nil
            self.showRows()
        }
    }

    private func showRows() {
        guard isFollowing, reading == nil else { return }
        menu?.refresh(rows())
    }
}
