import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent a server's host installs, signs in and sets up for its agents itself, apart from the user's own, and
/// launches (`agent.run`).
package protocol HostAgentSetup: Sendable {
    /// Where the Scratch agent starts its new sessions: the name its folder has in the Mac's data folder.
    var scratch: URL { get }

    /// The program new agents start: the newest installed, `nil` before one is.
    func program() -> URL?

    /// The proxy Drakkar's own programs reach the network by: the one the client gave, else the host's own.
    func proxy() -> [String: String]

    /// The environment of an agent the host starts, built from nothing: its config folder and sign-in among it.
    func agentEnvironment() -> [String: String]

    /// The variables the agents' settings files carry over the project's and the user's: the proxy the client gave,
    /// else the host's own exceptions with loopback.
    func agentSettingsEnvironment() -> [String: String]

    /// Installs the newest release now and every `interval`, and removes the versions nothing runs.
    func keepCurrent(every interval: Duration) async

    /// Returns the runner of the agent's runs without a terminal, automations' and questions' about code, as the host
    /// keeps the agent.
    func headlessRunner(processes: any ProcessRunner) -> any AgentHeadlessRunning & AgentAskRunning

    /// Tells whether the session `session` lies only in the folder of its sessions named after the workspace `id`,
    /// where a move put it.
    func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool

    /// Returns the call group a client sets the agent up through.
    func service() -> AgentSetupService
}

/// The call group a client sets up a server's agent through, such as `claude.*`.
package struct AgentSetupService: Sendable {
    let calls: any CallService
}

/// An agent a server's host installs and launches itself: its adapter, and the setup the adapter holds.
package struct ServerAgent: Sendable {
    package let adapter: any HostAgentAdapter
    package let setup: any HostAgentSetup
}
