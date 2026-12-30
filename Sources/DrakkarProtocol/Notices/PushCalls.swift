/// A host that never got them sends the device no notifications.
package struct PushSettings: Codable, Hashable, Sendable {
    package var needsMe: Bool
    package var done: Bool
    package var automation: Bool
    /// Only while the user is away from every Mac connected to the machine.
    package var onlyAway: Bool

    package init(needsMe: Bool, done: Bool, automation: Bool, onlyAway: Bool) {
        self.needsMe = needsMe
        self.done = done
        self.automation = automation
        self.onlyAway = onlyAway
    }
}

package struct UserSeenParams: Codable, Hashable, Sendable {
    /// How long ago the user last touched the Mac: its clock and the host's need not agree.
    package var msAgo: Int64

    package init(_ ago: Duration) {
        msAgo = Int64(max(ago, .zero) / .milliseconds(1))
    }

    package var ago: Duration { .milliseconds(max(msAgo, 0)) }
}

extension RPCMethod where Params == PushSettings, Result == Empty {
    /// A device sends all of them each time it connects: the host keeps a copy, the device the truth.
    package static var pushSettings: Self { Self("push.settings", changesState: true) }
}

extension RPCMethod where Params == UserSeenParams, Result == Empty {
    package static var pushUserSeen: Self { Self("push.userSeen", changesState: false) }
}
