import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The places of a project on servers in its one tab: their stores, the one on show, their saved tabs and the panels
/// of the tab; for the store of a server's place, how it follows its machine and what the last run kept of it.
@MainActor
@Observable
package final class TabPlaces {
    /// Stores of the project's places on servers whose host answered this run, in the order of its places; only
    /// the store of a project's tab has them (``AppStore/syncPlaces(of:)``).
    package internal(set) var stores: [ProjectStore] = []
    /// The store of the project's tab, which shows this store of a server's place; `nil` for that store itself.
    @ObservationIgnored package private(set) weak var home: ProjectStore?
    /// The store of a server's place the project's tab shows: the one of the row or tab last picked;
    /// `nil` while the tab shows its own.
    package internal(set) var shown: ProjectStore?
    /// The server whose place the project's tab showed when Drakkar quit: shown again once its store is made, unless
    /// the user picked another place first.
    @ObservationIgnored var toShow: HostID?
    /// The saved tabs of the project's places on servers whose store is not made yet: each comes back once its
    /// server answers.
    @ObservationIgnored var pendingLayouts: [PlaceLayout] = []
    /// The panels of the project's tab when this is its store; a store of a server's place reads its tab's
    /// (``ProjectStore/panels``).
    var panels = TabPanels()
    /// True while this store of a server's place follows its machine: its host answers and it read the place since.
    @ObservationIgnored var isLive = false
    /// Review notes the last run held for this place's server, until its Review takes them; observed, as the panes
    /// show the notes waiting in them from here until then.
    package var cachedHeldNotes: HeldReviewNotes?
    /// The sessions of this place on its server as the Sessions list last read them, or as the last run kept them:
    /// what the list shows while the server does not answer; `nil` before either.
    package internal(set) var listedSessions: [SessionSummary]?
    /// True once the Sessions list read this place's sessions from its server, since the server last stopped answering:
    /// until then, while it answers, the list says they load.
    package internal(set) var sessionsListed = false
    /// Follows the server's word on the place's list of workspaces, such as one its agent made, through the client
    /// it was started with.
    @ObservationIgnored private(set) var listFollowing: (client: HostClient, task: Task<Void, Never>)?
    /// The place's main checkout.
    private let root: URL
    /// The watch whose refresh a change of the place's list schedules.
    private let watch: ProjectWatch

    init(root: URL, home: ProjectStore?, watch: ProjectWatch) {
        self.root = root
        self.home = home
        self.watch = watch
    }

    /// Reads the place's workspaces again whenever its server tells through `client` that their list changed.
    func followList(through client: HostClient) {
        let changes = HostWorkspaceLists(client: client).changes()
        let key = PathKey.normalized(root)
        listFollowing?.task.cancel()
        let task = Task { [weak self] in
            for await changed in changes {
                guard let self else { return }
                if changed == nil || changed.map(PathKey.normalized) == key { self.watch.scheduleRefresh() }
            }
        }
        listFollowing = (client, task)
    }

    /// Stops following the place's list.
    func stop() {
        listFollowing?.task.cancel()
        listFollowing = nil
    }

    /// Keeps what the Sessions list read of this place on its server, for while the server does not answer.
    func noteListed(_ sessions: [SessionSummary]) {
        if listedSessions != sessions { listedSessions = sessions }
        if !sessionsListed { sessionsListed = true }
    }

    /// Closes the stores of the project's places: the project's tab closes.
    func closeStores() {
        for place in stores { place.close() }
        stores = []
        shown = nil
    }

    // MARK: - Saved tabs

    /// The server whose place is on show, or the one still waiting to be shown again, for the store of the
    /// project's tab; `nil` for a server's place.
    var savedShown: HostID? {
        home == nil ? shown?.place.hostId ?? toShow : nil
    }

    /// The tabs of the project's places on servers: those of their stores, and those still waiting for theirs.
    func savedLayouts() -> [PlaceLayout]? {
        guard home == nil else { return nil }
        let open = stores.map { store in
            let layout = store.layout()
            return PlaceLayout(
                hostId: store.place.hostId.rawValue,
                root: store.project.root,
                workspaces: layout.workspaces,
                commitDiffs: layout.commitDiffs,
                selectedCommitDiff: layout.selectedCommitDiff
            )
        }
        let made = Set(open.map { PathKey.normalized($0.root) + "@" + $0.hostId })
        let waiting = pendingLayouts.filter { !made.contains(PathKey.normalized($0.root) + "@" + $0.hostId) }
        let layouts = (open + waiting).filter { !$0.workspaces.isEmpty || $0.commitDiffs?.isEmpty == false }
        return layouts.isEmpty ? nil : layouts
    }

    /// Takes the saved tabs of the place on `host` at `root`, for its store to open once it reads the place.
    func takeLayout(on host: HostID, at root: URL) -> ProjectLayout? {
        let key = PathKey.normalized(root)
        guard
            let index = pendingLayouts.firstIndex(where: {
                $0.hostId == host.rawValue && PathKey.normalized($0.root) == key
            })
        else { return nil }
        let saved = pendingLayouts.remove(at: index)
        return ProjectLayout(
            root: root,
            workspaces: saved.workspaces,
            commitDiffs: saved.commitDiffs,
            selectedCommitDiff: saved.selectedCommitDiff
        )
    }

    /// Takes what `layout` saved of the project's places, for the store of its tab.
    func restore(_ layout: ProjectLayout) {
        guard home == nil else { return }
        // Unless a server answered while the project loaded, and its place took its tabs already.
        if stores.isEmpty { pendingLayouts = layout.places ?? [] }
        if shown == nil, let saved = layout.shownPlace { toShow = HostID(rawValue: saved) }
    }
}
