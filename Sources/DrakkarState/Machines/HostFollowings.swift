import DrakkarModel
import DrakkarProtocol

final class HostFollowings {
    private struct Followed {
        let client: HostClient
        let task: Task<Void, Never>
    }

    private var following: [HostID: Followed] = [:]

    var hosts: Set<HostID> { Set(following.keys) }

    func client(of host: HostID) -> HostClient? { following[host]?.client }

    func follow(
        _ clients: [HostID: HostClient],
        gone: (HostID) -> Void,
        start: (HostID, HostClient) -> Task<Void, Never>
    ) {
        for (host, followed) in following where clients[host] !== followed.client {
            followed.task.cancel()
            following[host] = nil
            gone(host)
        }
        for (host, client) in clients where following[host] == nil {
            following[host] = Followed(client: client, task: start(host, client))
        }
    }

    func stop() {
        following.values.forEach { $0.task.cancel() }
        following = [:]
    }
}
