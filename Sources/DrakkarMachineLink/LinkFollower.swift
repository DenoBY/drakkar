import DrakkarRemote
import Foundation

protocol LinkFollowerDelegate: AnyObject {
    func linkChanged(_ remote: RemoteHostClient, to status: RemoteHostClient.Status) async
    func linkChanged(_ remote: RemoteHostClient, to tries: RemoteHostClient.Tries)
    func linkMeasured(_ roundTrip: Duration, by remote: RemoteHostClient)
}

/// Reads what each server's client tells of its link: its status, how its attempts go, its round trips.
final class LinkFollower {
    private struct Watch {
        var status: Task<Void, Never>
        var tries: Task<Void, Never>
        var roundTrips: Task<Void, Never>

        func cancel() {
            status.cancel()
            tries.cancel()
            roundTrips.cancel()
        }
    }

    private var watches: [String: Watch] = [:]
    weak var delegate: (any LinkFollowerDelegate)?

    func follow(_ name: String, _ remote: RemoteHostClient) {
        watches[name]?.cancel()
        let changes = remote.statusChanges
        let triesChanges = remote.triesChanges
        let roundTrips = remote.client.roundTrips
        watches[name] = Watch(
            status: Task { [weak self] in
                for await status in changes {
                    await self?.delegate?.linkChanged(remote, to: status)
                }
            },
            tries: Task { [weak self] in
                for await tries in triesChanges {
                    self?.delegate?.linkChanged(remote, to: tries)
                }
            },
            roundTrips: Task { [weak self] in
                for await roundTrip in roundTrips {
                    self?.delegate?.linkMeasured(roundTrip, by: remote)
                }
            }
        )
    }

    func forget(_ name: String) {
        watches.removeValue(forKey: name)?.cancel()
    }

    func renamed(_ name: String, to new: String) {
        if let watch = watches.removeValue(forKey: name) { watches[new] = watch }
    }
}
