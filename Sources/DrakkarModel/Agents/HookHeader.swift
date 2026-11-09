/// The headers of a request to the hook server, whatever agent sends it and whatever machine it runs on.
package enum HookHeader {
    /// Header carrying `DRAKKAR_TOKEN`.
    package static let token = "X-Drakkar-Token"
    /// Header carrying the pane id, `DRAKKAR_AGENT_ID`.
    package static let agent = "X-Drakkar-Agent"
    /// Header naming the agent that sends the request, by the raw value of its `AgentKind`.
    ///
    /// Written as is, so it arrives even when the variables in the other headers were left unfilled.
    /// Missing means the default agent.
    package static let agentKind = "X-Drakkar-Agent-Kind"
}
