import DrakkarCore
import DrakkarServices
import Foundation

/// An agent notification drawn inside a Drakkar window while Drakkar is in front.
package struct AgentNotice: Identifiable, Sendable, Hashable {
    package let id = UUID()
    package let kind: AgentNotification.Kind
    /// The tab the agent runs in; Go to tab opens it.
    package let tabID: UUID
    /// The window that shows the notice: the key window when it was raised.
    package let windowID: UUID
    /// First line: project and tab.
    package let title: String
    /// Second line, the body of the macOS notification.
    package let body: String
    /// What the agent asks, which the second line tells, for a notice of an agent that needs the user.
    package var ask: AgentAsk?
}
