import DrakkarModel
import DrakkarProtocol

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

    /// Tells whether new agents start signed in; `nil` when it cannot be told.
    func isSignedIn() async -> Bool?

    /// The proxy Drakkar's own programs reach the network by: the one the client gave, else the host's own.
    func proxy() -> [String: String]

    func givenProxy() -> AgentProxy?

    /// The environment of an agent the host starts, built from nothing: its config folder and sign-in among it.
    func agentEnvironment() -> [String: String]

    /// The variables the agents' settings files carry over the project's and the user's: the proxy the client gave,
    /// else the host's own exceptions with loopback.
    func agentSettingsEnvironment() -> [String: String]

    /// Installs the newest release now and every `interval`, and removes the versions nothing runs.
    func keepCurrent(every interval: Duration) async

    /// Ends the installs under way, which fail, starts no more, and returns once their programs are gone.
    func stopInstalls() async

    /// Returns the runner of the agent's runs without a terminal, automations' and questions' about code, as the host
    /// keeps the agent.
    func headlessRunner(processes: any ProcessRunner) -> any AgentHeadlessRunning & AgentAskRunning

    /// Tells whether the session `session` lies only in the folder of its sessions named after the workspace `id`,
    /// where a move put it.
    func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool

    /// Returns what answers the calls a client sets the agent up through.
    func service() -> AgentSetupService
}

extension HostAgentSetup {
    package func liesByWorkspaceID(session: String, workspace id: UUID) -> Bool { false }
}

/// What answers the `agentSetup.*` calls of a server's agent.
package struct AgentSetupService: Sendable {
    let calls: any AgentSetupCalls
}

/// Answers the `agentSetup.*` calls of one agent.
protocol AgentSetupCalls: Sendable {
    /// Runs `call`.
    ///
    /// - Throws: `HostError` or `RPCErrorObject` for the client.
    func answer(_ call: AgentSetupCall) async throws -> CallReply
}

/// The `agentSetup.*` group: each call goes to the setup of the agent it names.
struct AgentSetupGroup: CallService {
    let group: String
    /// What answers the calls of each agent a server's host sets up.
    let setups: [AgentKind: AgentSetupService]

    func answer(_ call: HostCall) async throws -> CallReply {
        let params = try call.params(AgentSetupParams.self)
        guard call.method == group + "." + params.call.name else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        guard let setup = setups[params.agent] else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
        return try await setup.calls.answer(params.call)
    }
}

/// An agent a server's host installs and launches itself: its adapter, and the setup the adapter holds.
package struct ServerAgent: Sendable {
    package let adapter: any HostAgentAdapter
    package let setup: any HostAgentSetup
}

/// The folders of a server's host, beside which the agent it sets up keeps its own.
package struct ServerHostFolders: Sendable {
    /// The host's folder, `~/.drakkar-host`.
    package var root: URL
    /// The host's folder of secrets.
    package var secrets: URL
    /// The user's home on the server, the agents' `HOME`.
    package var home: String
    /// The key of this machine among those sharing the home.
    package var machine: String

    package init(root: URL, secrets: URL, home: String, machine: String) {
        self.root = root
        self.secrets = secrets
        self.home = home
        self.machine = machine
    }
}
