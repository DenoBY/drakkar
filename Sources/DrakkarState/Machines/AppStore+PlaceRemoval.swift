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
    /// - Returns: The removal, for ``undoPlaceRemoval(_:client:)``.
    /// - Throws: What the host refused, such as `place(.hasWorktrees)` while workspaces are made from it.
    package func removePlace(
        _ place: ProjectPlace,
        on client: HostClient,
        fromProjectAt root: URL
    ) async throws(HostError) -> RemovedPlace {
        let removal = try await HostPlaces(client: client).remove(place.path.path(percentEncoded: false))
        removePlace(on: place.hostId, fromProjectAt: root)
        let removed = RemovedPlace(id: removal.id, place: place, root: root)
        let undo = placeRemovalUndo
        placePurges[removal.id] = Task {
            try? await Task.sleep(for: undo)
            guard !Task.isCancelled else { return }
            do {
                try await HostPlaces(client: client).purge(removal.id)
            } catch {
                placeRemovalLog.error("A removed place was not purged: \(String(describing: error))")
            }
            self.placePurges[removal.id] = nil
        }
        return removed
    }

    /// Puts back a place ``removePlace(_:on:fromProjectAt:)`` took, while its Undo lasts.
    ///
    /// - Throws: What the host answered, such as `place(.unknown)` once the place was purged.
    package func undoPlaceRemoval(_ removed: RemovedPlace, client: HostClient) async throws(HostError) {
        guard placePurges[removed.id] != nil else { throw .place(.unknown) }
        // A restore the host refuses, such as over a folder made there meanwhile, leaves the purge waiting.
        let restored = try await HostPlaces(client: client).restore(removed.id)
        placePurges.removeValue(forKey: removed.id)?.cancel()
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
