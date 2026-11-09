import DrakkarModel
import Foundation

/// Where the hook server hands the hooks and status lines of the agents: this Mac's host, which reads them as a
/// server's host reads its agents' and tells their events to the clients that follow its `agents` topic.
package protocol HookReceiver: Sendable {
    /// Reads a hook of an agent.
    ///
    /// - Parameters:
    ///   - body: The hook's input as the agent sent it.
    ///   - agent: The agent that sent it.
    ///   - agentID: The pane from ``HookHeader/agent``, `nil` when the request named none.
    /// - Returns: The events it told, in order; `nil` when the body is not a hook of the agent.
    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> [AgentEvent]?

    /// Reads a status line's input of an agent.
    ///
    /// - Parameters:
    ///   - body: The input as the agent's status line passed it.
    ///   - agent: The agent that sent it.
    ///   - agentID: The pane from ``HookHeader/agent``, `nil` when the request named none.
    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling.
    func forget(session: String) async
}
