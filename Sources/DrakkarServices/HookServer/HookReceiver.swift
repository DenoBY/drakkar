import DrakkarModel
import Foundation

/// Where the hook server hands the hooks, status lines and new copies of the agents: this Mac's host, which reads
/// them as a server's host reads its agents' and tells their events to the clients that follow its `agents` topic,
/// and fills the copies.
package protocol HookReceiver: Sendable {
    /// Reads a hook of an agent.
    ///
    /// - Parameters:
    ///   - body: The hook's input as the agent sent it.
    ///   - agent: The agent that sent it.
    ///   - agentID: The pane from ``HookHeader/agent``, `nil` when the request named none.
    /// - Returns: The events it told, in order, and what the reply may hold; `nil` when the body is not a hook of
    ///   the agent.
    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading?

    /// Reads a status line's input of an agent.
    ///
    /// - Parameters:
    ///   - body: The input as the agent's status line passed it.
    ///   - agent: The agent that sent it.
    ///   - agentID: The pane from ``HookHeader/agent``, `nil` when the request named none.
    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling.
    func forget(session: String) async

    /// Gives an agent's copy its agent's `worktree-create` hook made or reused the synced and copied files of the
    /// workspace it was made from; the hook waits until it returns, and cancellation stops the copy.
    ///
    /// - Returns: False when it did nothing for the copy, such as for a folder that is no such copy or links that
    ///   failed: the hook then links the agent's own files itself.
    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool
}
