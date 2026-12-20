import DrakkarModel
import DrakkarProtocol
import Foundation

/// A project's place taken from a server: its folder waits in that server's Trash, which Undo puts back until it is
/// purged.
package struct RemovedPlace: Hashable, Sendable {
    /// The removal, as the server's host keeps it.
    package var id: UUID
    package var place: ProjectPlace
    /// The project's root on this Mac, whose place it was.
    package var root: URL
    /// The project's name, as its notice says it.
    package var project = ""
    /// The server's name.
    package var machine = ""

    package init(id: UUID, place: ProjectPlace, root: URL, project: String = "", machine: String = "") {
        self.id = id
        self.place = place
        self.root = root
        self.project = project
        self.machine = machine
    }

    /// `sundial removed from dev-1`.
    package var title: String {
        "\(project) removed from \(machine)"
    }
}

/// A project's place on a server, the client of its host and what its folder holds, as Remove from asks.
package struct PlaceToRemove: Sendable {
    package var place: ProjectPlace
    package var client: HostClient
    package var facts: PlaceFacts
}

private nonisolated let placeRemovalLog = DrakkarLog(.machines)

/// What taking places from servers needs from the app: the stores of the places and the windows of its notices.
@MainActor
protocol PlaceRemovalsDelegate: AnyObject {
    var placeStores: [ProjectStore] { get }
    var appNoticeWindow: NoticeWindow? { get }
    func projectNoticeWindow(of project: ProjectStore) -> NoticeWindow?
}

/// The places taken from servers whose Undo still runs, and their purges.
package final class PlaceRemovals {
    /// The places taken from servers whose Undo still runs, by removal: the client of their host and their purge.
    var placePurges: [UUID: (client: HostClient, purge: Task<Void, Never>)] = [:]
    /// How long a place taken from a server can be put back.
    var placeRemovalUndo = TrashKeeper.undoWindow
    let machines: MachineStore
    let noticeCenter: NoticeCenter
    /// The projects whose places are taken and put back.
    let knownProjects: KnownProjects
    /// The open projects, whose tabs a removed place leaves.
    let appWindows: AppWindows
    /// The app, which knows the stores of the places.
    weak var delegate: (any PlaceRemovalsDelegate)?

    init(machines: MachineStore, noticeCenter: NoticeCenter, knownProjects: KnownProjects, appWindows: AppWindows) {
        self.machines = machines
        self.noticeCenter = noticeCenter
        self.knownProjects = knownProjects
        self.appWindows = appWindows
    }
}

/// Remove <project> from <machine>: the server's host takes the place to its Trash (`places.remove`), the project
/// forgets it at once, Undo (`places.restore`) brings it back within ``TrashKeeper/undoWindow``, and the place is
/// purged after that (`places.purge`).
extension PlaceRemovals {
    /// Takes the place of the project at `root` on the server `client` reaches.
    ///
    /// - Parameters:
    ///   - place: The place, on that server.
    ///   - client: The client of its host.
    ///   - root: The project's root on this Mac.
    ///   - shown: What the folder held when the user agreed, `nil` for no check.
    ///   - window: Where its notice with Undo shows: the project's window when `nil`, else the front one.
    /// - Returns: The removal, for ``undoPlaceRemoval(_:)``.
    /// - Throws: `busy(.agentRunning)` while the window has tabs open on the place; `conflict` when the folder holds
    ///   other work than `shown` now, such as a commit an agent made; what the host refused, such as
    ///   `place(.hasWorktrees)` while workspaces are made from it.
    package func removePlace(
        _ place: ProjectPlace,
        on client: HostClient,
        fromProjectAt root: URL,
        shown: PlaceFacts? = nil,
        noticeIn window: NoticeWindow? = nil
    ) async throws(HostError) -> RemovedPlace {
        let path = place.path.path(percentEncoded: false)
        // Its agents and shells work in the folder: it goes only once the user closed their tabs.
        guard !hasTabsOpen(on: place) else { throw .busy(.agentRunning) }
        if let shown {
            let now = try await HostPlaces(client: client).info(path)
            guard now.repository == shown.repository else { throw .conflict }
        }
        // Re-check after await: a tab may have opened there meanwhile.
        guard !hasTabsOpen(on: place) else { throw .busy(.agentRunning) }
        let removal = try await HostPlaces(client: client).remove(path)
        let tab = appWindows.projects.first { PathKey.normalized($0.project.root) == PathKey.normalized(root) }
        knownProjects.removePlace(on: place.hostId, fromProjectAt: root)
        var removed = RemovedPlace(id: removal.id, place: place, root: root)
        removed.project = knownProjects.knownProject(at: root)?.name ?? root.lastPathComponent
        removed.machine = machines.serverName(of: place.hostId) ?? ""
        noticeCenter.post(
            .placeRemoved(removed),
            category: nil,
            in: window ?? tab.flatMap { delegate?.projectNoticeWindow(of: $0) } ?? delegate?.appNoticeWindow,
            actionsLastUntil: noticeCenter.clock.now() + placeRemovalUndo
        )
        let undo = placeRemovalUndo
        let purge = Task {
            try? await Task.sleep(for: undo)
            guard !Task.isCancelled else { return }
            await Self.purge(removal.id, on: client)
            self.placePurges[removal.id] = nil
        }
        placePurges[removal.id] = (client, purge)
        return removed
    }

    /// Ends the Undo of every place taken from a server now and has its server purge it, before the app quits: no
    /// later run would.
    ///
    /// A server known offline keeps its place aside, as when its purge fails.
    func purgeRemovedPlaces() async {
        let waiting = placePurges
        placePurges = [:]
        for (id, removal) in waiting {
            removal.purge.cancel()
            guard machines.isReached(through: removal.client) else { continue }
            await Self.purge(id, on: removal.client)
        }
    }

    private static func purge(_ id: UUID, on client: HostClient) async {
        do {
            try await HostPlaces(client: client).purge(id)
        } catch {
            placeRemovalLog.error("A removed place was not purged", error: error)
        }
    }

    /// Whether the window has tabs open on `place`: the user closes them before Remove from takes its folder.
    package func hasTabsOpen(on place: ProjectPlace) -> Bool {
        (delegate?.placeStores ?? []).contains { $0.place == place && !$0.tabs.isEmpty }
    }

    /// Puts back a place ``removePlace(_:on:fromProjectAt:shown:noticeIn:)`` took, while its Undo lasts.
    ///
    /// - Throws: What the host answered, such as `place(.unknown)` once the place was purged.
    package func undoPlaceRemoval(_ removed: RemovedPlace) async throws(HostError) {
        guard let client = placePurges[removed.id]?.client else { throw .place(.unknown) }
        // A restore the host refuses, such as over a folder made there meanwhile, leaves the purge waiting.
        let restored = try await HostPlaces(client: client).restore(removed.id)
        placePurges.removeValue(forKey: removed.id)?.purge.cancel()
        // The place as the project knew it, unless the host put it back elsewhere.
        let same = PathKey.normalized(restored.path) == PathKey.normalized(removed.place.path)
        let place = same ? removed.place : ProjectPlace(hostId: removed.place.hostId, path: restored.path)
        knownProjects.addPlace(place, toProjectAt: removed.root)
    }

    /// Undo of the notice of `removed`: puts the place back, or says why it did not come back.
    package func undoPlaceRemovalTellingFailure(_ removed: RemovedPlace) async {
        do {
            try await undoPlaceRemoval(removed)
        } catch {
            placeRemovalLog.error("A removed place was not put back", error: error)
            let why =
                error == .place(.unknown)
                ? "Undo lasts 2 minutes; the folder is erased for good." : "\(removed.machine): \(ErrorText.of(error))"
            noticeCenter.post(
                .message(
                    NoticeMessage(.error, title: "\(removed.project) not restored on \(removed.machine)", detail: why)
                ),
                category: nil,
                in: delegate?.appNoticeWindow
            )
        }
    }

    /// Reads what removing the place of the project at `root` on `server` would lose.
    ///
    /// - Returns: The place and what its folder holds; `nil` when the server has not answered or keeps no place of
    ///   the project.
    package func placeRemovalFacts(ofProjectAt root: URL, on server: String) async -> PlaceToRemove? {
        guard let link = machines.link(of: server), let hostId = machines.server(named: server)?.hostId,
            let place = knownProjects.places(ofProjectAt: root).first(where: { $0.hostId.rawValue == hostId })
        else { return nil }
        do {
            let facts = try await HostPlaces(client: link.client).info(place.path.path(percentEncoded: false))
            return PlaceToRemove(place: place, client: link.client, facts: facts)
        } catch {
            placeRemovalLog.error("The server did not tell what its place holds", error: error)
            return nil
        }
    }
}
