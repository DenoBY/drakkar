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
    /// The step the setup card was closed at before its end, by its name (`install`, `signIn`…), where Continue
    /// setup… picks it up; `nil` once the card was ended on its last step, or while not known.
    package var setupStep: String?
    /// Whether the user ended the setup card on its last step: the optional steps it left undone were their choice,
    /// and the panel no longer asks for them; `nil` until then.
    package var setupCardDone: Bool?
    /// When its host last answered.
    package var lastSeen: Date?
    /// What its host last told of the server: its panel shows it while the server does not answer, also on a launch
    /// that has not reached it yet.
    package var known: ServerFacts?
    /// The proxy of its agents; `nil` is Same as This Mac.
    package var proxy: ServerProxySetting?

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

/// What a server's host told of it while it answered, as its panel shows it.
package struct ServerFacts: Codable, Hashable, Sendable {
    /// The system, such as `Ubuntu 24.04`.
    package var system: String?
    /// `x86_64` or `aarch64`.
    package var architecture: String?
    /// The host's build, such as `0.1.0 (1842)`.
    package var hostBuild: String?
    /// The version of its Claude Code, such as `2.1.96`.
    package var claudeVersion: String?
    /// The Claude account its agents are signed in with.
    package var account: String?
    /// Whether its git has its key; `nil` before it was read.
    package var hasGitKey: Bool?
    /// `name · email` of the commits made there.
    package var commits: String?

    package init(
        system: String? = nil,
        architecture: String? = nil,
        hostBuild: String? = nil,
        claudeVersion: String? = nil,
        account: String? = nil,
        hasGitKey: Bool? = nil,
        commits: String? = nil
    ) {
        self.system = system
        self.architecture = architecture
        self.hostBuild = hostBuild
        self.claudeVersion = claudeVersion
        self.account = account
        self.hasGitKey = hasGitKey
        self.commits = commits
    }

    /// These facts with what `newer` tells in place of theirs: a fact `newer` does not have yet stays.
    package func overlaid(with newer: ServerFacts) -> ServerFacts {
        ServerFacts(
            system: newer.system ?? system,
            architecture: newer.architecture ?? architecture,
            hostBuild: newer.hostBuild ?? hostBuild,
            claudeVersion: newer.claudeVersion ?? claudeVersion,
            account: newer.account ?? account,
            hasGitKey: newer.hasGitKey ?? hasGitKey,
            commits: newer.commits ?? commits
        )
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
