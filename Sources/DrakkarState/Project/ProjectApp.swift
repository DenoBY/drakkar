import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What a project takes from the app it is open in.
typealias ProjectApp = ProjectPreferencesApp & ProjectGroupsApp & ProjectAgentsApp & ProjectSubagentsApp
    & ProjectNoticesApp & ProjectStoresApp & ProjectMachinesApp & ProjectDeletesApp
    & ProjectWindowApp & ProjectViewApp & WorkspaceCreationApp & WorkspaceSetupsApp

/// The settings and saved preferences a project reads and changes.
@MainActor
protocol ProjectPreferencesApp: AnyObject {
    var settings: Settings { get }
    func saveSettingsSoon(_ updated: Settings)
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
    func scheduleSave()
    func stopAskingBeforeClosingPane()
    func stopAskingBeforeClosingTab()
    var postponedLanguageServers: Set<String> { get set }
    func excludedFolders(of root: URL) -> ExcludedFolders
    func excludedFolderMarks(of root: URL) -> ExcludedFolderMarks
    func setExcludedFolderMarks(_ marks: ExcludedFolderMarks, of root: URL)
    /// The plugin folder of the flows the agents of the project at `root` start with.
    func flowPluginFolder(forProject root: URL) -> URL?
}

extension AppStore: ProjectPreferencesApp {
    func flowPluginFolder(forProject root: URL) -> URL? {
        flows.pluginFolder(forProject: root)
    }
}

/// The app's folders of several repositories and the copies their agents made.
@MainActor
protocol ProjectGroupsApp: AnyObject {
    var workspaceGroups: [WorkspaceGroup] { get }
    func workspaceGroups(of root: URL) -> [WorkspaceGroup]
    func keepGroup(_ group: WorkspaceGroup)
    func clearGroupID(of worktree: URL) async
    func groupCopyParts(in folder: URL, of group: WorkspaceGroup) -> [(store: ProjectStore, copy: WorkspaceModel)]
    func holdsTabs(inside folder: URL, of group: WorkspaceGroup) -> Bool
    var removingGroupCopies: Set<String> { get set }
    func removeGroupCopyIfClean(containing copy: WorkspaceModel, in store: ProjectStore) async
}

extension AppStore: ProjectGroupsApp {}

/// Starting the agents of a project's panes and following what they do.
@MainActor
protocol ProjectAgentsApp: AnyObject {
    func launchAgent(in pane: PaneModel, start: AgentStart?)
    func launchServerAgent(in pane: PaneModel, start: AgentStart?, of store: ProjectStore)
    func reattachServerAgent(
        in pane: PaneModel,
        to session: TerminalSessionID,
        or start: AgentStart?,
        of store: ProjectStore
    )
    func agentsStopped(_ panes: [PaneModel])
    func agentExited(_ pane: PaneModel, code: Int32)
    func statusChanged(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus)
    func commandFinished(in pane: PaneModel, of project: ProjectStore, exitCode: Int?, duration: Duration)
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel)
    func sessionEndedWithMachine(_ pane: PaneModel, of store: ProjectStore, at date: Date)
    func endServerSessions(of panes: [PaneModel])
    /// The tokens the agents of this Drakkar carry: a process outside its tabs that carries one is theirs.
    var agentTokens: Set<String> { get }
}

extension AppStore: ProjectAgentsApp {}

/// The subagents the app's agents run, which keep the copies they work in.
@MainActor
protocol ProjectSubagentsApp: AnyObject {
    var subagentActivity: SubagentActivity { get set }
    var subagentRuns: Int { get }
    var liveAgentSessions: Set<String> { get }
    func isAlive(_ runner: SubagentRunner) -> Bool
    var busyProcessCheckInterval: Duration { get }
    func endSubagentSessions(of panes: [PaneModel])
}

extension AppStore: ProjectSubagentsApp {}

/// The notices, notifications and Inbox records a project leaves.
@MainActor
protocol ProjectNoticesApp: AnyObject {
    /// Posts `content` to the notice center, in the window that shows `project`.
    func postNotice(
        _ content: NoticeContent,
        category: NoticeCategory?,
        from source: NoticeSource,
        of project: ProjectStore
    )
    @discardableResult
    func post(_ notice: MachineNotice, showing tab: TabModel?, of store: ProjectStore?) -> UUID
    func forgetNotifications(of tab: TabModel)
    func notifyCreated(_ names: [String], parent: WorkspaceModel, in project: ProjectStore, asker: TabModel?)
    func tellSetupFailed(_ failure: SetupFailure, at path: URL, in project: ProjectStore)
    var inbox: InboxStore { get }
}

extension AppStore: ProjectNoticesApp {
    func postNotice(
        _ content: NoticeContent,
        category: NoticeCategory?,
        from source: NoticeSource,
        of project: ProjectStore
    ) {
        noticeCenter.post(content, category: category, from: source, in: projectNoticeWindow(of: project))
    }
}

/// The app's other project stores, their windows and their Review and Backlog.
@MainActor
protocol ProjectStoresApp: AnyObject {
    var projects: [ProjectStore] { get }
    var allStores: [ProjectStore] { get }
    func project(at root: URL) -> ProjectStore?
    func machineStores(of project: ProjectStore) -> (all: [ProjectStore], tabbed: [ProjectStore])
    func isOpen(_ store: ProjectStore) -> Bool
    func showWaitingPlace(of project: ProjectStore)
    func backlog(for store: ProjectStore) -> BacklogStore?
    var reviews: ReviewCenter? { get }
}

extension AppStore: ProjectStoresApp {}

/// The machines a project's places are on, what follows them and what their files share.
@MainActor
protocol ProjectMachinesApp: AnyObject {
    var machines: MachineStore { get }
    func followServerDeletes(of host: HostID, client: HostClient)
    func followAgentSettings(of host: HostID, client: HostClient)
    func followServerStarts(of host: HostID, client: HostClient)
    func keepCacheSoon(of id: HostID)
    func keepHeldNotes(of places: [ProjectStore])
    /// Looks at the open projects and their places again, so one that came on a machine catches up there.
    func refreshReplicas()
    var sharedFiles: SharedFilesRunner { get }
    func serverSetup(at folder: URL, on host: HostID) -> HostRunningSetup?
    func stopServerSetup(at folder: URL, on host: HostID) async
}

extension AppStore: ProjectMachinesApp {
    func refreshReplicas() {
        replicas.refresh()
    }
}

/// The trash a project's removals keep their folders in, and the deletes on a server.
@MainActor
protocol ProjectDeletesApp: AnyObject {
    var trash: TrashKeeper { get }
    func undoDelete(_ batch: UUID) async -> [RestoreFailure]?
    func hostDeletes(of store: ProjectStore?) -> HostWorkspaceDeletes
    func unsavedCount(at keys: Set<String>, agreed: Set<UUID>) -> Int
}

extension AppStore: ProjectDeletesApp {}
