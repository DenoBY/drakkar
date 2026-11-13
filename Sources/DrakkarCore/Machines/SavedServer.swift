import Foundation

/// A server of the machine list as this Mac keeps it: how ssh reaches it and what the user decided for it.
package struct SavedServer: Codable, Hashable, Sendable, Identifiable {
    /// The name the user knows it by, such as `dev-1`: unique in the list.
    package var name: String
    /// `user@host`.
    package var address: String
    package var port: Int
    /// The `Host` of `~/.ssh/config` it is, whose settings ssh takes; `nil` for an address typed.
    package var configHost: String?
    /// The key file chosen with Use another key file…; `nil` for ssh's own choice.
    package var keyFile: String?
    /// The id its host gave on the first connect; another host at the address is never taken for it.
    package var hostId: String?
    /// How its Claude Code was signed in during the setup, by the screens' name of the way: `account`, `token`,
    /// `apiKey`.
    package var signInMethod: String?
    /// When the setup-token was given: it lasts a year.
    package var tokenSince: Date?
    package var syncInstructions: Bool
    /// Whether the user agreed to sync this Mac's connections to it: off until the setup asks, as they carry secrets.
    package var syncConnections: Bool
    /// Whether the setup went past the sign-in: an unfinished one shows on the machine.
    package var setupFinished: Bool
    /// The step the setup was closed at before its end, by its name (`install`, `signIn`…), where Continue setup…
    /// picks it up; `nil` once it finished.
    package var setupStep: String?
    /// When its host last answered.
    package var lastSeen: Date?

    package var id: String { name }

    package init(
        name: String,
        address: String,
        port: Int = 22,
        configHost: String? = nil,
        keyFile: String? = nil,
        hostId: String? = nil,
        syncInstructions: Bool = true,
        syncConnections: Bool = false,
        setupFinished: Bool = false
    ) {
        self.name = name
        self.address = address
        self.port = port
        self.configHost = configHost
        self.keyFile = keyFile
        self.hostId = hostId
        self.syncInstructions = syncInstructions
        self.syncConnections = syncConnections
        self.setupFinished = setupFinished
    }
}

/// This Mac's machine list: its servers and the id it goes by on their hosts.
package struct MachineList: Codable, Hashable, Sendable {
    /// The layout this Drakkar writes and reads: 2 keeps each server's consent to sync connections as the user gave it.
    package static let currentVersion = 2

    package var version: Int
    /// The id of this Mac as a client of the servers' hosts: the same on every launch.
    package var client: String
    package var servers: [SavedServer]

    package init(client: String = UUID().uuidString, servers: [SavedServer] = []) {
        version = Self.currentVersion
        self.client = client
        self.servers = servers
    }
}
