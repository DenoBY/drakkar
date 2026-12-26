import DrakkarModel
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
    /// The agents the setup put there and how each signs in; a server set up when there was one agent names none, and
    /// has it (``subscript(_:)``).
    private var otherAgents: [String: SavedServerAgent]?
    /// Whether the setup left out the agent whose sign-in lies in the fields below.
    private var withoutImpliedAgent: Bool?
    /// The sign-in of ``AgentKind/impliedAgent``, where the versions of Drakkar with one agent keep it.
    private var signInMethod: String?
    private var tokenSince: Date?
    private var syncInstructions: Bool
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

    package var agents: [AgentKind] { AgentKind.agents.filter { self[$0] != nil } }

    /// What the user decided of an agent there; `nil` for one the server was not given.
    package subscript(agent: AgentKind) -> SavedServerAgent? {
        get {
            guard agent == .impliedAgent else { return otherAgents?[agent.rawValue] }
            guard withoutImpliedAgent != true else { return nil }
            return SavedServerAgent(
                signInMethod: signInMethod.flatMap(AgentSignInMethod.init(rawValue:)),
                tokenSince: tokenSince,
                syncsInstructions: syncInstructions
            )
        }
        set {
            guard agent == .impliedAgent else {
                var agents = otherAgents ?? [:]
                agents[agent.rawValue] = newValue
                otherAgents = agents.isEmpty ? nil : agents
                return
            }
            withoutImpliedAgent = newValue == nil ? true : nil
            signInMethod = newValue?.signInMethod?.rawValue
            tokenSince = newValue?.tokenSince
            if let newValue { syncInstructions = newValue.syncsInstructions }
        }
    }

    /// The agents that can start there, as far as it told: installed, and signed in. All of them until it told.
    package var startableAgents: [AgentKind] {
        let known = agents.filter { known?[$0]?.version != nil }
        let there = known.isEmpty ? agents : known
        let signedIn = there.filter { self[$0]?.signInMethod != nil }
        return signedIn.isEmpty ? there : signedIn
    }

    package var syncsInstructions: Bool { agents.contains { self[$0]?.syncsInstructions == true } }
}

package struct SavedServerAgent: Codable, Hashable, Sendable {
    package var signInMethod: AgentSignInMethod?
    /// When a token was given: it lasts a year.
    package var tokenSince: Date?
    package var syncsInstructions: Bool

    package init(signInMethod: AgentSignInMethod? = nil, tokenSince: Date? = nil, syncsInstructions: Bool = true) {
        self.signInMethod = signInMethod
        self.tokenSince = tokenSince
        self.syncsInstructions = syncsInstructions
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
    /// What it told of its agents, but the one of the two fields below.
    private var otherAgents: [String: ServerAgentFacts]?
    /// Of ``AgentKind/impliedAgent``, where the versions of Drakkar with one agent keep them.
    private var agentVersion: String?
    private var account: String?
    /// Whether its git has its key; `nil` before it was read.
    package var hasGitKey: Bool?
    /// `name · email` of the commits made there.
    package var commits: String?

    private enum CodingKeys: String, CodingKey {
        case system, architecture, hostBuild, account, hasGitKey, commits, otherAgents
        case agentVersion = "claudeVersion"
    }

    package init(
        system: String? = nil,
        architecture: String? = nil,
        hostBuild: String? = nil,
        agents: [AgentKind: ServerAgentFacts] = [:],
        hasGitKey: Bool? = nil,
        commits: String? = nil
    ) {
        self.system = system
        self.architecture = architecture
        self.hostBuild = hostBuild
        self.hasGitKey = hasGitKey
        self.commits = commits
        for (agent, facts) in agents { self[agent] = facts }
    }

    package subscript(agent: AgentKind) -> ServerAgentFacts? {
        get {
            guard agent == .impliedAgent else { return otherAgents?[agent.rawValue] }
            guard agentVersion != nil || account != nil else { return nil }
            return ServerAgentFacts(version: agentVersion, account: account)
        }
        set {
            guard agent == .impliedAgent else {
                var agents = otherAgents ?? [:]
                agents[agent.rawValue] = newValue
                otherAgents = agents.isEmpty ? nil : agents
                return
            }
            agentVersion = newValue?.version
            account = newValue?.account
        }
    }

    /// These facts with what `newer` tells in place of theirs: a fact `newer` does not have yet stays.
    package func overlaid(with newer: ServerFacts) -> ServerFacts {
        var facts = ServerFacts(
            system: newer.system ?? system,
            architecture: newer.architecture ?? architecture,
            hostBuild: newer.hostBuild ?? hostBuild,
            hasGitKey: newer.hasGitKey ?? hasGitKey,
            commits: newer.commits ?? commits
        )
        for agent in AgentKind.agents where self[agent] != nil || newer[agent] != nil {
            facts[agent] = ServerAgentFacts(
                version: newer[agent]?.version ?? self[agent]?.version,
                account: newer[agent]?.account ?? self[agent]?.account
            )
        }
        return facts
    }
}

package struct ServerAgentFacts: Codable, Hashable, Sendable {
    package var version: String?
    package var account: String?

    package init(version: String? = nil, account: String? = nil) {
        self.version = version
        self.account = account
    }
}

/// This Mac's machine list: its servers and the id it goes by on their hosts.
package struct MachineList: Codable, Hashable, Sendable {
    /// The id of this Mac as a client of the servers' hosts: the same on every launch.
    package var client: String
    package var servers: [SavedServer]

    package init(client: String = UUID().uuidString, servers: [SavedServer] = []) {
        self.client = client
        self.servers = servers
    }
}
