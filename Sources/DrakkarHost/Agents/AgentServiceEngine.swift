import DrakkarModel
import DrakkarProtocol

protocol AgentServiceEngine: AreaEngine {
    nonisolated var adapters: HostAgentAdapters { get }
    func agentTerminal(for params: AgentRunParams) async throws(HostError) -> AgentTerminal
    func followLiveSource(leftInPane agentID: String)
    func followLiveSource(at address: String?, ofPane agentID: String, kind: AgentKind)
    func answerClientTool(_ params: AgentToolParams, origin: String) async -> AgentToolAnswer
    func toolList(_ params: AgentToolListParams) async -> AgentToolList
    func keepMacSettings(_ settings: MacAgentSettings)
    func settingsSaved(_ saved: AgentSettingsSaved, by origin: String)
    func hand(_ text: String, to agentID: String) async -> Bool
    func say(_ text: String, to agentID: String, from device: HostEngine.DeviceID?, isStarting: Bool)
        async throws(HostError) -> Bool
    func setModel(_ model: String, ofAgent agentID: String, from device: HostEngine.DeviceID?) async throws(HostError)
    func sendNow(toAgent agentID: String, from device: HostEngine.DeviceID?) async throws(HostError) -> Bool
    func interrupt(_ agentID: String) throws(HostError) -> Bool
    func close(_ agentID: String, stopsWork: Bool) async throws(HostError)
    func stopSetup(at key: String)
    func countWorkNow() async
    nonisolated func queueView(_ view: AgentViewParams, from origin: String)
    nonisolated func queueTerminal(_ launch: TerminalLaunch, ofAgent agentID: String)
    func hasEndedIdle(_ agentID: String) -> Bool
    func wholeAsk(_ id: PendingAsk.ID, for origin: String, as peer: HostEngine.Peer) throws(HostError) -> PendingAsk
    func answerAsk(_ params: PendingAskAnswerParams, by origin: String, as peer: HostEngine.Peer)
        async throws(HostError) -> PendingAskOutcome
    func windowApplied(_ applied: WorkspaceToolApplied, by origin: String)
    func returnAsk(_ id: PendingAsk.ID)
}

extension HostEngine: AgentServiceEngine {}
