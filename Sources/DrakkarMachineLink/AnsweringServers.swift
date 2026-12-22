import DrakkarProtocol
import DrakkarRemote
import Foundation

protocol AnsweringServersDelegate: AnyObject {
    /// The name of the server whose client is `remote` now; `nil` once the server is gone.
    func currentName(of remote: RemoteHostClient) -> String?
    func workChanged()
}

/// What is known of each server only while it answers: when this Mac connected to it and how many agents work there.
final class AnsweringServers {
    private var connectedAt: [String: Date] = [:]
    private var working: [String: Int] = [:]
    private var watches: [String: Task<Void, Never>] = [:]
    weak var delegate: (any AnsweringServersDelegate)?

    func cameOnline(_ name: String, remote: RemoteHostClient) {
        connectedAt[name] = Date()
        watches[name]?.cancel()
        let statuses = HostPower(client: remote.client).statuses()
        watches[name] = Task { [weak self] in
            for await status in statuses {
                // Re-check after await: the server may have gone, or been renamed.
                guard let self, let name = delegate?.currentName(of: remote) else { return }
                if working[name] != status.agents {
                    working[name] = status.agents
                    delegate?.workChanged()
                }
            }
        }
    }

    func went(_ name: String) {
        connectedAt[name] = nil
        working[name] = nil
        watches.removeValue(forKey: name)?.cancel()
    }

    func connected(_ name: String) -> Date? {
        connectedAt[name]
    }

    func agentsWorking(on name: String) -> Int {
        working[name] ?? 0
    }

    func renamed(_ name: String, to new: String) {
        if let at = connectedAt.removeValue(forKey: name) { connectedAt[new] = at }
        if let agents = working.removeValue(forKey: name) { working[new] = agents }
        if let watch = watches.removeValue(forKey: name) { watches[new] = watch }
    }
}
