import DrakkarModel

package protocol HookReceiver: Sendable {
    var routes: Set<HookRoute> { get }
    var agents: Set<AgentKind> { get }

    func queueHook(_ request: HookRequest) -> HookOrder.Pending<HookAnswer>

    func queueForget(session: String)

    func provideMCPTools(_ handler: any MCPToolHandler)

    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider)
}
