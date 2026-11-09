import DrakkarModel
import Foundation

/// Hands the receiver the agents' hooks, status lines and forgotten sessions one at a time, in the order the hook
/// server queued them.
///
/// The server queues a request on its serial queue the moment it has read it whole: a large `PostToolUse` read
/// before a small `PermissionRequest` reaches the host first even when its task starts later, so the agent's status
/// is the later hook's. What the server answers after the read (context, an edit check) runs in parallel.
final class HookOrder: Sendable {
    /// What a queued item gives once the receiver handled it.
    struct Pending<Value: Sendable>: Sendable {
        fileprivate let stream: AsyncStream<Value>

        /// Waits until the receiver handled the item.
        ///
        /// - Returns: What it gave; `fallback` when the order ended before it got there.
        func value(or fallback: Value) async -> Value {
            for await value in stream { return value }
            return fallback
        }
    }

    private enum Item: Sendable {
        case hook(Data, AgentKind, agentID: String?, done: AsyncStream<AgentHookReading?>.Continuation)
        case statusLine(Data, AgentKind, agentID: String?, done: AsyncStream<Void>.Continuation)
        case forget(session: String)
    }

    private let items: AsyncStream<Item>.Continuation

    /// Starts the one task that hands `receiver` the queued items; it ends with the order.
    init(receiver: any HookReceiver) {
        let (stream, items) = AsyncStream.makeStream(of: Item.self)
        self.items = items
        Task {
            for await item in stream {
                switch item {
                case .hook(let body, let agent, let agentID, let done):
                    done.yield(await receiver.receiveHook(body, of: agent, agentID: agentID))
                    done.finish()
                case .statusLine(let body, let agent, let agentID, let done):
                    await receiver.receiveStatusLine(body, of: agent, agentID: agentID)
                    done.yield()
                    done.finish()
                case .forget(let session):
                    await receiver.forget(session: session)
                }
            }
        }
    }

    deinit {
        items.finish()
    }

    /// Queues a hook of `agent` in the pane `agentID` after everything queued before.
    ///
    /// - Returns: What the receiver read from it, `nil` for a body that is not a hook of the agent.
    func hook(_ body: Data, of agent: AgentKind, agentID: String?) -> Pending<AgentHookReading?> {
        let (stream, done) = AsyncStream.makeStream(of: AgentHookReading?.self)
        items.yield(.hook(body, agent, agentID: agentID, done: done))
        return Pending(stream: stream)
    }

    /// Queues a status line's input after everything queued before.
    func statusLine(_ body: Data, of agent: AgentKind, agentID: String?) -> Pending<Void> {
        let (stream, done) = AsyncStream.makeStream(of: Void.self)
        items.yield(.statusLine(body, agent, agentID: agentID, done: done))
        return Pending(stream: stream)
    }

    /// Queues forgetting the session `session` after everything queued before.
    func forget(session: String) {
        items.yield(.forget(session: session))
    }
}
