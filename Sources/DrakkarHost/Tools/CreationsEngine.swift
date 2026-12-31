import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol CreationsEngine: ToolProjectEngine {
    var creations: WorkspaceCreations { get }
    var maker: DiskWorkspaceMaker { get }
    var runLog: WorkspaceRunFile { get }
    nonisolated var places: AgentPlaces { get }
    nonisolated var adapters: HostAgentAdapters { get }
    nonisolated var terminals: any HostTerminals { get }

    func publish(_ body: HostEventBody, key: String)
    func isRemoved(_ device: HostEngine.DeviceID?) -> Bool
    func toolPlace(of agentID: String) -> AgentWorkspace?
    func sessionID(ofPane agentID: String) -> String?
    func followedAgent(of agentID: String) -> AgentKind
    func followLiveSource(at address: String?, ofPane agentID: String, kind: AgentKind)
    func inboxSession(ofItem id: UUID) throws(HostError) -> AgentSession
    func agentTerminal(for params: AgentRunParams) async throws(HostError) -> AgentTerminal
    nonisolated func queueTold(_ told: ToldTurnFact)
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String)
    nonisolated func queueForget(agent agentID: String)
    nonisolated func queueWork(_ told: ToldWork)
    nonisolated func queueTerminal(_ launch: TerminalLaunch, ofAgent agentID: String)

    func mainBranch(of root: URL) async -> String
    func memberLayout(of root: URL, folder: WorktreeLayout) async throws -> WorktreeLayout
    func keepGroup(_ group: WorkspaceGroup) async

    var macSettings: MacAgentSettings? { get }
    func keepSettings(_ settings: MacAgentSettings) -> Bool

    var foldersBeingRemoved: Set<String> { get }

    var runningSetupRuns: [String: RunningSetup] { get }
    func runningSetups() -> [String: RunningSetup]
    func markRunning(_ key: String, _ setup: RunningSetup?)
    func isSetupStopped(_ key: String) -> Bool
    func stopSetup(at key: String)
    func setupsChanged()
    func runStoppable(as keys: [String], _ body: @escaping @Sendable () async -> RanScript?) async -> RanScript?

    var pendingApplies: [UUID: PendingApply] { get }
    func applying(_ apply: WorkspaceToolApply, words: ApplyWords, for window: WindowCall) -> AgentToolAnswer

    var backlogFiles: ProjectFileStore<BacklogFile> { get }
    func record(_ event: BacklogEvent, inBacklogOf project: String, listed: @escaping @Sendable (String) -> Bool) async
}

extension HostEngine: CreationsEngine {
    nonisolated var terminals: any HostTerminals { platform.terminals }

    var macSettings: MacAgentSettings? { flows.macSettings }

    func keepSettings(_ settings: MacAgentSettings) -> Bool { flows.keep(settings) }

    var foldersBeingRemoved: Set<String> { removals.removing }

    var runningSetupRuns: [String: RunningSetup] { tools.settings.runs.running }

    func runningSetups() -> [String: RunningSetup] { tools.settings.runningSetups() }

    func markRunning(_ key: String, _ setup: RunningSetup?) { tools.settings.markRunning(key, setup, on: self) }

    func isSetupStopped(_ key: String) -> Bool { tools.settings.isStopped(key) }

    func runStoppable(as keys: [String], _ body: @escaping @Sendable () async -> RanScript?) async -> RanScript? {
        await tools.settings.runStoppable(as: keys, on: self, body)
    }

    var pendingApplies: [UUID: PendingApply] { tools.applies.pending }

    func applying(_ apply: WorkspaceToolApply, words: ApplyWords, for window: WindowCall) -> AgentToolAnswer {
        tools.applies.applying(apply, words: words, for: window)
    }

    var backlogFiles: ProjectFileStore<BacklogFile> { tools.backlog.files }
}
