import DrakkarModel
import DrakkarProtocol
import Foundation
import os

/// A project's place taken from a server: its folder waits in that server's Trash, which Undo puts back until it is
/// purged.
package struct RemovedPlace: Hashable, Sendable {
    /// The removal, as the server's host keeps it.
    package var id: UUID
    package var place: ProjectPlace
    /// The project's root on this Mac, whose place it was.
    package var root: URL
}

/// A project's place on a server, the client of its host and what its folder holds, as Remove from asks.
package struct PlaceToRemove: Sendable {
    package var place: ProjectPlace
    package var client: HostClient
    package var facts: PlaceFacts
}

private nonisolated let placeRemovalLog = Logger(subsystem: "dev.drakkar", category: "machines")

/// Remove <project> from <machine>: the server's host takes the place to its Trash (`places.remove`), the project
/// forgets it at once, Undo (`places.restore`) brings it back within ``TrashKeeper/undoWindow``, and the place is
/// purged after that (`places.purge`).
extension AppStore {
    /// Takes the place of the project at `root` on the server `client` reaches.
    ///
    /// - Parameters:
    ///   - place: The place, on that server.
    ///   - client: The client of its host.
    ///   - root: The project's root on this Mac.
    ///   - shown: What the folder held when the user agreed, `nil` for no check.
    /// - Returns: The removal, for ``undoPlaceRemoval(_:client:)``.
    /// - Throws: `busy(.agentRunning)` while a pane of the place runs there; `conflict` when the folder holds other
    ///   work than `shown` now, such as a commit an agent made; what the host refused, such as `place(.hasWorktrees)`
    ///   while workspaces are made from it.
    package func removePlace(
        _ place: ProjectPlace,
        on client: HostClient,
        fromProjectAt root: URL,
        shown: PlaceFacts? = nil
    ) async throws(HostError) -> RemovedPlace {
        let path = place.path.path(percentEncoded: false)
        // Its agents and shells work in the folder: it goes only once they are closed.
        let open = placeStores.first { $0.place == place }?.tabs.flatMap(\.orderedPanes) ?? []
        guard !open.contains(where: { $0.serverSession != nil }) else { throw .busy(.agentRunning) }
        if let shown {
            let now = try await HostPlaces(client: client).info(path)
            guard now.repository == shown.repository else { throw .conflict }
        }
        let removal = try await HostPlaces(client: client).remove(path)
        removePlace(on: place.hostId, fromProjectAt: root)
        let removed = RemovedPlace(id: removal.id, place: place, root: root)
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
    func purgeRemovedPlaces() async {
        let waiting = placePurges
        placePurges = [:]
        for (id, removal) in waiting {
            removal.purge.cancel()
            await Self.purge(id, on: removal.client)
        }
    }

    private static func purge(_ id: UUID, on client: HostClient) async {
        do {
            try await HostPlaces(client: client).purge(id)
        } catch {
            placeRemovalLog.error("A removed place was not purged: \(String(describing: error))")
        }
    }

    /// Puts back a place ``removePlace(_:on:fromProjectAt:)`` took, while its Undo lasts.
    ///
    /// - Throws: What the host answered, such as `place(.unknown)` once the place was purged.
    package func undoPlaceRemoval(_ removed: RemovedPlace, client: HostClient) async throws(HostError) {
        guard placePurges[removed.id] != nil else { throw .place(.unknown) }
        // A restore the host refuses, such as over a folder made there meanwhile, leaves the purge waiting.
        let restored = try await HostPlaces(client: client).restore(removed.id)
        placePurges.removeValue(forKey: removed.id)?.purge.cancel()
        // The place as the project knew it, unless the host put it back elsewhere.
        let same = PathKey.normalized(restored.path) == PathKey.normalized(removed.place.path)
        let place = same ? removed.place : ProjectPlace(hostId: removed.place.hostId, path: restored.path)
        addPlace(place, toProjectAt: removed.root)
    }

    /// Reads what removing the place of the project at `root` on `server` would lose.
    ///
    /// - Returns: The place and what its folder holds; `nil` when the server has not answered or keeps no place of
    ///   the project.
    package func placeRemovalFacts(ofProjectAt root: URL, on server: String) async -> PlaceToRemove? {
        guard let link = machines.link(of: server), let hostId = machines.server(named: server)?.hostId,
            let place = places(ofProjectAt: root).first(where: { $0.hostId.rawValue == hostId })
        else { return nil }
        do {
            let facts = try await HostPlaces(client: link.client).info(place.path.path(percentEncoded: false))
            return PlaceToRemove(place: place, client: link.client, facts: facts)
        } catch {
            placeRemovalLog.error("The server did not tell what its place holds: \(String(describing: error))")
            return nil
        }
    }
}
