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
    /// First line: project and tab; for a backlog notice, what the agent did.
    package let title: String
    /// Second line, the body of the macOS notification; for a backlog notice, where and which tasks.
    package let body: String
    /// What the agent asks, which the second line tells, for a notice of an agent that needs the user.
    package var ask: AgentAsk?
    /// The agent's changes to the backlog a notice of kind `backlog` tells of.
    package var backlog: BacklogNotice?
    /// How long the notice stays before it fades; `nil` for as long as every notice.
    package var lifetime: Duration?
}
