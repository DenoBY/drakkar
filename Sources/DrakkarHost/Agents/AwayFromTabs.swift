struct AwayFromTabs {
    let pendingAsks: EnginePendingAsks
    let agentTerminals = EngineAgentTerminals()
    let agentActions = EngineAgentActions()
    let deviceDeletes = EngineDeviceDeletes()
    let openTabs = EngineOpenTabs()
    let setups: EngineSetups
    let pushes: EnginePushes
    let windowAsks = EngineWindowAsks()
}
