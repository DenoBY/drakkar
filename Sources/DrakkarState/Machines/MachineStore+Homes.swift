import DrakkarModel
import DrakkarProtocol
import Foundation

/// The machines' home folders, the paths as people read them there, and the clients the servers' links keep now.
extension MachineStore {
    /// The client the link of the server `host` keeps now; `nil` for this Mac and a server not in the list.
    func currentClient(of host: HostID) -> HostClient? {
        serverName(of: host).flatMap { link(of: $0) }?.client
    }

    /// The server's home folder, as its host told it or this Mac last kept it; `nil` when not known.
    package func serverHome(of host: HostID) -> String? {
        if let name = serverName(of: host), let reach = reached[name], reach.hostId == host {
            return reach.home.path(percentEncoded: false)
        }
        return caches[host]?.places.first?.home
    }

    /// The home folder of the machine `host` names, this Mac for `nil`; `nil` when a server's is not known.
    package func home(of host: HostID?) -> URL? {
        guard let host, host != thisMac.id else { return .homeDirectory }
        return serverHome(of: host).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// `path` as people read it on the machine `host` names, this Mac for `nil`: `~` for that machine's home, in full
    /// when its home is not known.
    package func shownPath(_ path: URL, on host: HostID?) -> String {
        PathKey.tilde(path, home: home(of: host))
    }
}
