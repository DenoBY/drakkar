import DrakkarHost
import DrakkarModel
import Foundation

@testable import DrakkarServices

/// A test's receiver that reads hooks with async methods of its own, queued in the host's ``HookOrder`` as this
/// Mac's host queues them.
protocol QueuedHookReceiver: HookReceiver {
    /// The order its reads run in.
    var order: HookOrder { get }
    func receiveHook(_ request: HookRequest) async -> HookAnswer
    func receiveStatusLine(_ request: HookRequest) async -> HookAnswer
    /// Answers a request that waits on no hook.
    func answer(_ request: HookRequest) async -> HookAnswer
    func forget(session: String) async
}

extension QueuedHookReceiver {
    var routes: Set<HookRoute> { HookRoute.withShim }
    var agents: Set<AgentKind> { Set(AgentKind.agents) }

    func queueHook(_ request: HookRequest) -> HookOrder.Pending<HookAnswer> {
        switch request.route {
        case .hook: order.enqueue { await self.receiveHook(request) }
        case .statusLine: order.enqueue { await self.receiveStatusLine(request) }
        case .mcp, .flow, .copy, .reports, .ask, .env: .now { await self.answer(request) }
        }
    }

    func queueForget(session: String) {
        _ = order.enqueue { await self.forget(session: session) }
    }
}
