import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `agentSetup.*` group: the agent a server's host installs, signs in and sets up for its agents.
///
/// Only a server's host answers it: on a Mac the agents run the user's own. The method is `agentSetup.<name>`; its
/// params are the call itself with the agent it is for (``AgentSetupParams``). Values of secrets go only from the
/// client to the host.
package enum AgentSetupCall: Codable, Hashable, Sendable {
    /// What is installed, ``ClaudeSetupStatus``.
    case status
    /// Installs `version`, the newest one released when `nil`, beside those installed: a live stream of
    /// ``ClaudeInstallLine``s until it is in or failed, or `stop` with `id`. A version already in ends it at once.
    case install(version: ClaudeVersion?, id: UUID)
    /// The files of the user's instructions the host has from the client, ``ClaudeInstructionsList``.
    case instructionsList
    /// Makes the host's instructions the client's `files`, the whole set: a file of the host not among them goes,
    /// one without content keeps the host's bytes when they have its hash. ``ClaudeInstructionsSyncResult``.
    case instructionsSync(files: [ClaudeInstructionFile])
    /// Takes what of the Mac's `settings.json` a server takes (``ClaudeSettingsTransfer``) into the host's
    /// agent; ``ClaudeSettingsSyncResult`` lists what stayed.
    case settingsSync(settings: JSONValue)
    /// How the host's agent is signed in, ``ClaudeAuthStatus``.
    case authStatus
    /// Signs in with an account: a live stream of ``ClaudeLoginLine``s, ended by the sign-in, a failure or `stop`
    /// with `id`. The code the browser shows goes back with `authSubmitCode`.
    case authLogin(id: UUID)
    /// The code of the sign-in `id`.
    case authSubmitCode(id: UUID, code: String)
    /// Signs in with a token or an API key, kept in the host's secrets.
    case authSetToken(kind: ClaudeTokenKind, value: String)
    /// Signs out, the account's and a kept token alike.
    case authLogout
    /// Ends the live stream the client named `id`.
    case stop(id: UUID)
    /// Makes `proxy` the one the host's agents and downloads of the agent go through, kept in its secrets; `nil`
    /// leaves them the host's own environment. Agents at work keep the proxy they started with.
    case proxySet(proxy: AgentProxy?)
    /// Asks the agent's API through the proxy the host's agents get, ``AgentProxyCheck``.
    case proxyCheck

    /// The group of the calls.
    package static let group = "agentSetup"
    /// Another name of the group, `claude.<name>`, which a host answers as `agentSetup.<name>`: the protocol changes
    /// only additively, so the old name stays answered.
    package static let claudeGroup = "claude"
    /// The names a host answers the calls under.
    package static let groups = [group, claudeGroup]

    /// The method's name.
    package var method: String { Self.group + "." + name }

    /// The method's name after its group, such as `auth.status`.
    package var name: String {
        switch self {
        case .status: "status"
        case .install: "install"
        case .instructionsList: "instructions.list"
        case .instructionsSync: "instructions.sync"
        case .settingsSync: "settings.sync"
        case .authStatus: "auth.status"
        case .authLogin: "auth.login"
        case .authSubmitCode: "auth.submitCode"
        case .authSetToken: "auth.setToken"
        case .authLogout: "auth.logout"
        case .stop: "stop"
        case .proxySet: "proxy.set"
        case .proxyCheck: "proxy.check"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .instructionsSync, .settingsSync, .authSetToken, .authLogout, .proxySet: true
        case .status, .install, .instructionsList, .authStatus, .authLogin, .authSubmitCode, .stop, .proxyCheck: false
        }
    }
}

/// The params of an `agentSetup.*` call: the call's own keys, as ``AgentSetupCall`` codes them, and `agent`.
package struct AgentSetupParams: Codable, Hashable, Sendable {
    package var call: AgentSetupCall
    /// The agent the call is for; a client that names none means ``AgentKind/defaultAgent``.
    package var agent: AgentKind

    package init(_ call: AgentSetupCall, agent: AgentKind) {
        self.call = call
        self.agent = agent
    }

    private enum CodingKeys: String, CodingKey {
        case agent
    }

    package init(from decoder: any Decoder) throws {
        call = try AgentSetupCall(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // swiftlint:disable:next default_agent_fallback - an older peer names no agent
        agent = try container.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .defaultAgent
    }

    package func encode(to encoder: any Encoder) throws {
        try call.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agent, forKey: .agent)
    }
}
