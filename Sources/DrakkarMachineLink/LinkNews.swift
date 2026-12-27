import DrakkarModel
import DrakkarRemote
import DrakkarState
import Foundation

/// The news of the servers' links, each told once per change: lost, back online, its host's update failed.
final class LinkNews {
    /// The servers that answered this run, by name: a link lost is told only of one that was there.
    private var answered: Set<String> = []
    private var lostTold: Set<String> = []
    private let post: (MachineNotice) -> Void

    init(post: @escaping (MachineNotice) -> Void) {
        self.post = post
    }

    /// Tells the news of the link of the server named `name` as its status goes from `before` to `status`.
    ///
    /// Lost once its attempts are past reconnecting or wait for the user's sign-in, back online after that. A link
    /// stopped on purpose, as on Remove machine or quit, tells nothing.
    func tell(of name: String, from before: RemoteHostClient.Status?, to status: RemoteHostClient.Status) {
        switch status {
        case .online:
            answered.insert(name)
            if lostTold.remove(name) != nil { post(.backOnline(machine: name)) }
        case .offline, .needsAttention(.ssh):
            guard answered.contains(name), lostTold.insert(name).inserted else { return }
            let reconnecting = if case .offline = status { true } else { false }
            post(.linkLost(machine: name, reconnecting: reconnecting))
        case .needsAttention(.install(.serverIsNewer)):
            break
        case .needsAttention(.install(let failure)):
            if case .needsAttention(.install) = before { return }
            post(.updateFailed(machine: name, reason: ErrorText.of(failure)))
        case .stopped:
            lostTold.remove(name)
        case .connecting, .reconnecting, .updating, .needsAttention:
            break
        }
    }

    func forget(_ name: String) {
        answered.remove(name)
        lostTold.remove(name)
    }

    func renamed(_ name: String, to new: String) {
        if answered.remove(name) != nil { answered.insert(new) }
        if lostTold.remove(name) != nil { lostTold.insert(new) }
    }
}
