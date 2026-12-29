import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport

extension AgentStartParams {
    static func fake(_ placement: AgentPlacement) -> AgentStartParams {
        var params = HostSuites.TerminalConformanceTests.agent(["fake"])
        params.agent = .fake
        params.sessionID = "s1"
        params.placement = placement
        params.withPrompt = false
        return params
    }
}
