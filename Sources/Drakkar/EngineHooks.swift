import DrakkarHost
import DrakkarModel
import DrakkarServices

struct EngineHooks: HookReceiver {
    let engine: HostEngine

    var routes: Set<HookRoute> { engine.hookRoutes }
    var agents: Set<AgentKind> { engine.hookAgents }

    func queueHook(_ request: HookRequest) -> HookOrder.Pending<HookAnswer> {
        engine.queueHook(request)
    }

    func queueForget(session: String) {
        engine.queueForget(session: session)
    }

    func provideMCPTools(_ handler: any MCPToolHandler) {
        engine.provideMCPTools(handler)
    }

    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) {
        engine.provideAgentEnvironment(provider)
    }
}
