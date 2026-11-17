import DrakkarModel
import Foundation

extension Settings {
    /// Returns the status line mode in effect.
    ///
    /// Mine only when chosen and the user has a line of their own, as the proxy does; Off otherwise, the default.
    ///
    /// - Parameters:
    ///   - agent: The agent whose line it is.
    ///   - userHasOwn: Whether the agent's settings name a status line command of the user's.
    /// - Returns: The mode the proxy follows.
    package func statusLineMode(of agent: AgentKind, userHasOwn: Bool) -> StatusLineMode {
        statusLines[agent] == .mine && userHasOwn ? .mine : .off
    }
}
