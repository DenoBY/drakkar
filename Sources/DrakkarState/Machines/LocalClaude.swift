import DrakkarModel
import DrakkarProtocol
import DrakkarServices

/// This Mac's Claude Code as a move of a workspace reaches it: the claude its agents start (``ClaudeInstallation``),
/// its failures in the move's words.
package nonisolated struct LocalClaude: MoveClaude {
    private let installation: ClaudeInstallation

    package init(_ installation: ClaudeInstallation) {
        self.installation = installation
    }

    package func version() async throws(HostError) -> ClaudeVersion? {
        await installation.version()
    }

    package func isSignedIn() async throws(HostError) -> Bool {
        do {
            return try await installation.isSignedIn()
        } catch {
            throw .agentSetup(.claude, Self.failure(of: error))
        }
    }

    package func update(to version: ClaudeVersion) async throws(MoveUpdateFailure) {
        do {
            try await installation.update(to: version)
        } catch {
            switch error {
            case .updatedByUser(let command): throw MoveUpdateFailure(nil, command: command)
            case .failed(let words, let command): throw MoveUpdateFailure(.claudeFailed(words), command: command)
            case .notInstalled: throw MoveUpdateFailure(.notInstalled)
            }
        }
    }

    private static func failure(of error: ClaudeInstallationError) -> ClaudeSetupFailure {
        switch error {
        case .notInstalled: .notInstalled
        case .failed(let words, _): .claudeFailed(words)
        case .updatedByUser(let command): .claudeFailed(command)
        }
    }
}
