import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The Codex of this Mac, as a workspace that moves here needs it.
///
/// The user installs, updates and signs it in.
package nonisolated struct LocalCodex: MoveAgent {
    private let locator: any AgentLocator
    private let configuredPath: String?
    private let processes: any ProcessRunner

    package init(locator: any AgentLocator, configuredPath: String?, processes: any ProcessRunner) {
        self.locator = locator
        self.configuredPath = configuredPath
        self.processes = processes
    }

    package func version() async throws(HostError) -> AgentVersion? {
        await CodexAdapter.installed(configuredPath: configuredPath, by: locator, processes)?.version
    }

    /// Codex that does not tell is taken for signed in, as when a tab starts.
    package func isSignedIn() async throws(HostError) -> Bool {
        guard case .found(let program) = await locator.locate(configuredPath: configuredPath) else { return false }
        do {
            return try await CodexSignIn.ask(program, processes) ?? true
        } catch {
            throw .agentSetup(.codex, .programFailed(ErrorText.of(error)))
        }
    }

    package func update(to version: AgentVersion) async throws(MoveUpdateFailure) {
        throw MoveUpdateFailure(nil, command: CodexAgent().updateCommand)
    }
}
