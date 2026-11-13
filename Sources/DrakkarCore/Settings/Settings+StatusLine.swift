import DrakkarModel
import Foundation

extension Settings {
    /// Returns the status line mode in effect.
    ///
    /// The one chosen, else Mine when the user has a line of their own and Drakkar otherwise.
    /// Mine without one of the user's falls back to Drakkar, as the proxy does.
    ///
    /// - Parameters:
    ///   - agent: The agent whose line it is.
    ///   - userHasOwn: Whether the agent's settings name a status line command of the user's.
    /// - Returns: The mode the proxy follows.
    package func statusLineMode(of agent: AgentKind, userHasOwn: Bool) -> StatusLineMode {
        switch statusLines[agent] {
        case .drakkar: .drakkar
        case .off: .off
        case .mine: userHasOwn ? .mine : .drakkar
        case nil: userHasOwn ? .mine : .drakkar
        }
    }
}
