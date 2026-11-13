import DrakkarHost
import DrakkarModel
import Foundation

@testable import DrakkarServices

/// A test's receiver that reads hooks with async methods of its own, queued in the host's ``HookOrder`` as this
/// Mac's host queues them.
protocol QueuedHookReceiver: HookReceiver {
    /// The order its reads run in.
    var order: HookOrder { get }
    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading?
    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async
    func forget(session: String) async
}

extension QueuedHookReceiver {
    func queueHook(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> AgentHookReading? {
        let read = order.enqueue { await self.receiveHook(body, of: agent, agentID: agentID) }
        return { await read.value(or: AgentHookReading(events: [])) }
    }

    func queueStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> Void {
        let read = order.enqueue { await self.receiveStatusLine(body, of: agent, agentID: agentID) }
        return { await read.value(or: ()) }
    }

    func queueForget(session: String) {
        _ = order.enqueue { await self.forget(session: session) }
    }
}
