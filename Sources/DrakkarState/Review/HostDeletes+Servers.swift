import DrakkarModel
import DrakkarProtocol
import Foundation

extension HostDeletes {
    /// Follows what the server `host` tells of its Deletes and its trash through `client`, once per client: the places
    /// of one server share it, and each ask before folders go is answered once, by the place it is about.
    ///
    /// A client that follows the lists is asked by the server's Deletes: one that never answered would hold each of
    /// them for the server's whole wait.
    func followServerDeletes(of host: HostID, client: HostClient) {
        if let following = serverDeleteFollowing[host], following.client === client { return }
        serverDeleteFollowing[host]?.task.cancel()
        let deletes = HostWorkspaceDeletes(client: client)
        let news = deletes.news()
        let task = Task { [weak self] in
            for await told in news {
                if let self {
                    await self.take(told, from: deletes, on: host)
                } else if case .delete(.retiring(let retiring)) = told {
                    // The app is gone: the server waits all the same.
                    await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
                }
            }
        }
        serverDeleteFollowing[host] = (client, task)
    }

    /// Takes what the server `host` tells of its Deletes and its trash.
    private func take(_ told: HostWorkspaceDeletes.News, from deletes: HostWorkspaceDeletes, on host: HostID) async {
        switch told {
        case .purged(let purge):
            // A purge the server ran by itself ends the Undo of its Deletes here too.
            workspaceTrash.trash.took(purge)
        case .restored(let restored):
            await delegate?.takeRestored(restored, on: host)
        case .delete(.ended(let ended)):
            // Only the place whose Review asked takes it.
            for place in placeStores where place.services.server?.id == host {
                await takePlace(ended, of: place)
            }
        case .delete(.retiring(let retiring)):
            // Answered at once, in its own task: the server waits for it while the end of an earlier Delete is shown.
            Task { await self.answerServer(retiring, from: deletes, on: host) }
        }
    }

    /// Answers the server `host` before the folders of a Delete there go, once: the place's own Delete as the window's
    /// own, kept for what only the window knows; any other by retiring the tabs of the place it is about.
    private func answerServer(_ retiring: DeleteRetiring, from deletes: HostWorkspaceDeletes, on host: HostID) async {
        let places = placeStores.filter { $0.services.server?.id == host && !$0.isClosed }
        for place in places where place.review?.finish.askedInHost.contains(retiring.delete ?? UUID()) == true {
            if await answerPlace(retiring, of: place) { return }
        }
        let key = PathKey.normalized(retiring.project)
        // Re-check after await: the place may have closed meanwhile; the server waits all the same.
        if let place = places.first(where: { PathKey.normalized($0.project.root) == key }), !place.isClosed {
            retire(Set(retiring.folders.map(PathKey.normalized)), batch: retiring.batch, in: place)
        }
        await deletes.retired(DeleteRetiredParams(id: retiring.id, kept: nil))
    }
}
