import DrakkarCore
import DrakkarModel
import Foundation

/// A command of an agent's own that makes it ready to start, which the user watches in a new tab: Drakkar changes no
/// program of this Mac by itself.
package enum AgentRemedy: Sendable, Hashable {
    case update
    case signIn

    private func command(of agent: any AgentDefinition) -> String {
        switch self {
        case .update: agent.updateCommand
        case .signIn: agent.signInCommand
        }
    }

    /// What its button does, for a tooltip: `Runs codex update in a new tab`.
    package func explanation(of kind: AgentKind) -> String? {
        kind.definition.map { "Runs \(command(of: $0)) in a new tab" }
    }

    /// The command for a shell, with the program chosen in Settings in place of the one on `PATH`.
    package func shellCommand(of kind: AgentKind, configuredPath: String?) -> String? {
        guard let command = kind.definition.map(command(of:)) else { return nil }
        guard let configuredPath, !configuredPath.isEmpty else { return command }
        let program = ShellQuote.word(PathKey.expandingTilde(configuredPath, localHome: NSHomeDirectory()))
        return ([program] + command.split(separator: " ").dropFirst().map(String.init)).joined(separator: " ")
    }
}
