import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

@MainActor
protocol ToolCallersApp: AnyObject {
    func toolCaller(ofAgent agentID: String) -> AgentToolCaller?
}

extension AppStore: ToolCallersApp {}

@MainActor
protocol HostToolsApp: AnyObject {
    func runInHost(
        _ tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        context: ToolContext
    ) async -> Result<AgentToolAnswer, HostError>
}

extension AppStore: HostToolsApp {}

@MainActor
protocol DrakkarToolsApp: ToolCallersApp {
    func toolList(forAgent agentID: String) async -> AgentToolList
    func listedTools(forAgent agentID: String) async throws -> AgentToolList
    func answerConnectionTool(_ tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult
}

extension AppStore: DrakkarToolsApp {}

@MainActor
protocol AgentToolsApp: HostToolsApp {
    func place(ofAgent agentID: String) -> AppStore.AgentPlace?
    func reportApplied(
        _ applied: WorkspaceToolApplied,
        of tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        check: String
    ) async -> MCPToolResult
    func reportAppliedAnswer(
        _ applied: WorkspaceToolApplied,
        of tool: String,
        arguments: [String: JSONValue],
        agentID: String,
        rows: WorkspaceRowsFacts?
    ) async -> Result<AgentToolAnswer, HostError>
    func workspaceRowsFacts(of project: ProjectStore) -> WorkspaceRowsFacts
    var services: StoreServices { get }
    var groupRecords: HostWorkspaceGroups { get }
    var reviews: ReviewCenter? { get }
}

extension AppStore: AgentToolsApp {
    var groupRecords: HostWorkspaceGroups { workspaceGroups.records }
}

@MainActor
protocol AgentWorkspaceApp: AgentToolsApp {
    var settings: Settings { get }
    var allStores: [ProjectStore] { get }
    var toolNotices: any AgentWorkspaceNotices { get }

    func unavailable(_ kind: AgentKind) async -> AgentUnavailable?
}

extension AppStore: AgentWorkspaceApp {
    var allStores: [ProjectStore] { appWindows.allStores }
    var toolNotices: any AgentWorkspaceNotices { appNotices }

    func unavailable(_ kind: AgentKind) async -> AgentUnavailable? {
        switch await agentPrograms.check(kind, .full) {
        case .ready: nil
        case .unready(.notFound): .notInstalled
        case .unready(.tooOld): .tooOld
        case .unready(.signedOut): .notSignedIn
        }
    }
}

@MainActor
protocol AgentWorkspaceNotices: AnyObject {
    func showNotSetUp(
        _ project: ProjectStore,
        in shown: ProjectStore?,
        agent: AgentKind,
        made: [String],
        notCopied: [NotCopiedEntry]
    )
}

extension AppNotices: AgentWorkspaceNotices {}

@MainActor
protocol WorkspaceSettingsToolApp: AgentToolsApp, AgentRequestOriginApp {
    var preferencesApp: any SavedPreferencesApp { get }
    var sharedFilesOfTools: any WorkspaceSettingsToolSharedFiles { get }
    var settingsToolNotices: any WorkspaceSettingsToolNotices { get }
}

extension AppStore: WorkspaceSettingsToolApp {
    var sharedFilesOfTools: any WorkspaceSettingsToolSharedFiles { sharedFiles }
    var settingsToolNotices: any WorkspaceSettingsToolNotices { appNotices }
}

@MainActor
protocol WorkspaceSettingsToolSharedFiles: AnyObject {
    func machines(holding store: ProjectStore) -> [SharedFilesMachine]
}

extension SharedFilesRunner: WorkspaceSettingsToolSharedFiles {}

@MainActor
protocol WorkspaceSettingsToolNotices: AnyObject {
    func rememberWorkspaceSettings(_ undo: WorkspaceSettingsUndo, in root: URL) -> UUID
    func showWorkspaceNotice(_ notice: WorkspaceNotice, from source: NoticeSource)
    func show(_ notice: AgentRequestNotice, from source: NoticeSource, in window: NoticeWindow?)
}

extension AppNotices: WorkspaceSettingsToolNotices {}
