import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent of a kind as a server's host keeps it for its agents, by the parts every such agent has: its versions,
/// the user's instructions, its sign-in and the server's proxy.
package protocol AgentSetupParts: HostAgentSetup {
    var kind: AgentKind { get }
    var folders: AgentSetupFolders { get }
    var installer: AgentInstaller { get }
    var instructions: AgentInstructionsSync { get }
    var signIn: any HostAgentSignIn { get }
    var agentProxy: HostAgentProxy { get }
    var proxyProbe: AgentProxyProbe { get }
    var processes: any ProcessRunner { get }

    /// Takes what of the Mac's settings a server takes into the host's agent; returns what stayed.
    func syncSettings(_ mac: JSONValue) async throws(AgentSetupFailure) -> AgentSettingsSyncResult
}

/// How a server's agents of a kind sign in, by the agent's own commands and with the agents' environment, so what it
/// says is what the agents get.
package protocol HostAgentSignIn: Sendable {
    func status() async throws(AgentSetupFailure) -> AgentAuthStatus

    /// Signs in with an account; ending the stream's read stops it.
    func login(_ id: UUID) async -> AsyncStream<AgentLoginLine>

    func submit(_ code: String, to id: UUID) async throws(AgentSetupFailure)

    func setToken(_ kind: AgentTokenKind, _ value: String) async throws(AgentSetupFailure)

    func logout() async throws(AgentSetupFailure)
}

extension AgentSetupParts {
    package func syncSettings(_ mac: JSONValue) async throws(AgentSetupFailure) -> AgentSettingsSyncResult {
        AgentSettingsSyncResult(skipped: [])
    }

    package var scratch: URL { folders.scratch }

    package func program() -> URL? { installer.current() }

    package func isSignedIn() async -> Bool? { try? await signIn.status().signedIn }

    package func proxy() -> [String: String] { agentProxy.ofPrograms() }

    package func givenProxy() -> AgentProxy? { agentProxy.kept() }

    package func agentSettingsEnvironment() -> [String: String] { agentProxy.ofAgentFiles() }

    package func keepCurrent(every interval: Duration) async { await installer.keepCurrent(every: interval) }

    package func stopInstalls() async { await installer.stop() }

    package func service() -> AgentSetupService {
        AgentSetupService(calls: AgentSetupAnswers(setup: self, watches: Watches()))
    }
}
