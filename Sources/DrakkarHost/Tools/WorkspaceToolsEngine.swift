import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol WorkspaceToolsEngine: ToolProjectEngine {
    var maker: DiskWorkspaceMaker { get }
    var runLog: WorkspaceRunFile { get }
    nonisolated var places: AgentPlaces { get }

    func toolPlace(of agentID: String) -> AgentWorkspace?
    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func sessionAddress(among agentIDs: [String], from sender: String) -> AgentSessionAddress?
    func busyStatuses(in folders: Set<String>, besides: String?) -> [AgentStatus]
    func readReport(ofWorkspace path: String, by caller: String) -> WorkspaceReport?
    func creator(ofWorkspace key: String) -> String?
    func countWorkNow() async
    func send(_ text: String, to reader: MessageReader, from sender: String, in workspace: String)
        -> WorkspaceMessageAnswer

    var macSettings: MacAgentSettings? { get }
    var waitingStarts: [String: WaitingChild] { get }
    func isNamedByCreation(_ key: String) -> Bool
    func runningNow() async -> RunningNow
    func runningSetups() -> [String: RunningSetup]

    func addWorkspaceProject(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        window: WindowCall?
    ) async -> AgentToolAnswer
    func createWorkspaces(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer
    func createForWindow(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        window: CreationWindow
    ) async -> AgentToolAnswer

    func openDialog(at key: String) -> String?
    func delete(_ request: WorkspaceDeleteRequest) async -> DeleteAnswer
    func deleteNow(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone
    func groupDelete(_ params: GroupDeleteParams, origin: String) async -> GroupDeleteDone
    func groupDeleteTold(of group: WorkspaceGroup) async -> (group: GroupDeleteTold, folder: DeleteTold)
    func merge(_ params: MergeParams, origin: String) async -> MergeDone
    func groupMerge(_ params: GroupMergeParams, origin: String) async -> GroupMergeDone
}

extension HostEngine: WorkspaceToolsEngine {
    func readReport(ofWorkspace path: String, by caller: String) -> WorkspaceReport? {
        work.readReport(ofWorkspace: path, by: caller, on: self)
    }

    func creator(ofWorkspace key: String) -> String? { work.creator(ofWorkspace: key, on: self) }

    func send(_ text: String, to reader: MessageReader, from sender: String, in workspace: String)
        -> WorkspaceMessageAnswer
    {
        work.send(text, to: reader, from: sender, in: workspace, on: self)
    }

    func addWorkspaceProject(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        window: WindowCall?
    ) async -> AgentToolAnswer {
        await creations.addWorkspaceProject(arguments, from: caller, in: project, window: window, on: self)
    }

    func createWorkspaces(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        agentID: String
    ) async -> AgentToolAnswer {
        await creations.createWorkspaces(arguments, from: caller, in: project, at: place, agentID: agentID, on: self)
    }

    func createForWindow(
        _ arguments: [String: JSONValue],
        from caller: ToolWorkspace,
        in project: ToolProject,
        at place: AgentWorkspace,
        window: CreationWindow
    ) async -> AgentToolAnswer {
        await creations.createForWindow(arguments, from: caller, in: project, at: place, window: window, on: self)
    }

    func openDialog(at key: String) -> String? { removals.dialog(at: key) }

    func groupDeleteTold(of group: WorkspaceGroup) async -> (group: GroupDeleteTold, folder: DeleteTold) {
        await removals.groupDeleteTold(of: group, on: self)
    }
}
