import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What a project takes from the app it is open in: what its store calls itself, and what it hands its window and
/// its parts, each only its own.
typealias ProjectApp = ProjectStoreApp & ProjectWindowApp & ProjectViewApp & WorkspaceCreationApp & WorkspaceSetupsApp
    & AgentCopiesApp & WorkspaceSettingsApp & WorkspaceGroupsApp & ProjectTabsApp & PaneProgramsApp
    & ProjectWorktreesApp & WorkspaceRemovalsApp & TabPlacesApp

/// What a project's store itself calls on the app it is open in.
typealias ProjectStoreApp = ProjectPreferencesApp & ProjectAgentsApp & ProjectStoresApp

/// The settings and saved preferences a project reads and changes.
@MainActor
protocol ProjectPreferencesApp: AnyObject {
    var settings: Settings { get }
    /// The saves of the settings.
    var settingsApp: any ProjectSettingsApp { get }
    /// What is kept about each project.
    var preferencesApp: any SavedPreferencesApp { get }
    /// See ``SavedPreferencesApp/preferences(for:)``: Review reads it here.
    func preferences(for root: URL) -> ProjectPreferences
    func scheduleSave()
}

extension AppStore: ProjectPreferencesApp {
    var settingsApp: any ProjectSettingsApp { appSettings }
    var preferencesApp: any SavedPreferencesApp { preferences }

    /// See ``Preferences/preferences(for:)``.
    func preferences(for root: URL) -> ProjectPreferences {
        preferences.preferences(for: root)
    }

    /// See ``Preferences/flushPreferences(of:)``.
    func flushPreferences(of store: ProjectStore) async {
        await preferences.flushPreferences(of: store)
    }
}

/// What is kept about each project, which the project and its parts read and change.
@MainActor
protocol SavedPreferencesApp: AnyObject {
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
    var postponedLanguageServers: Set<String> { get set }
    func excludedFolders(of root: URL) -> ExcludedFolders
    func excludedFolderMarks(of root: URL) -> ExcludedFolderMarks
    func setExcludedFolderMarks(_ marks: ExcludedFolderMarks, of root: URL)
}

/// The saves of the settings a project changes.
@MainActor
protocol ProjectSettingsApp: AnyObject {
    func saveSoon(_ updated: Settings)
    func stopAskingBeforeClosingPane()
    func stopAskingBeforeClosingTab()
}

/// The app's workspaces of several repositories, the copies their agents made and the names creations hold in every
/// project.
@MainActor
protocol ProjectGroupsApp: AnyObject {
    var all: [WorkspaceGroup] { get }
    func workspaceGroups(of root: URL) -> [WorkspaceGroup]
    func keepGroup(_ group: WorkspaceGroup)
    func clearGroupID(of worktree: URL) async
    func removeGroupCopyIfClean(containing copy: WorkspaceModel, in store: ProjectStore) async
    func groupCopyParts(
        in folder: URL,
        of group: WorkspaceGroup
    ) -> [(store: any GroupCopyLister, copy: WorkspaceModel)]
    func holdsTabs(inside folder: URL, of group: WorkspaceGroup) -> Bool
    var removingGroupCopies: Set<String> { get set }
    var reservedWorkspaceNames: Set<String> { get set }
    var releasedWorkspaceNames: Int { get set }
}

extension AppStore {
    var groupsApp: any ProjectGroupsApp { workspaceGroups }

    /// See ``AppWorkspaceGroups/removingGroupCopies``: Review reads it here.
    var removingGroupCopies: Set<String> {
        get { workspaceGroups.removingGroupCopies }
        set { workspaceGroups.removingGroupCopies = newValue }
    }

    /// See ``AppWorkspaceGroups/reload()``: Review calls it here.
    func reloadGroups() async {
        await workspaceGroups.reload()
    }
}

/// Starting the agents of a project's panes and following what they do.
@MainActor
protocol ProjectAgentsApp: AnyObject {
    /// The agents of the places on servers.
    var serverAgentsApp: any ProjectServerAgentsApp { get }
    /// The agents of this Mac's panes.
    var agentRunsApp: any ProjectAgentRunsApp { get }
    /// The subagents of the app's agents.
    var subagentsApp: any ProjectSubagentsApp { get }
    /// The tokens the agents of this Drakkar carry: a process outside its tabs that carries one is theirs.
    var agentTokens: Set<String> { get }
}

extension AppStore: ProjectAgentsApp {
    var serverAgentsApp: any ProjectServerAgentsApp { serverAgents }
    var agentRunsApp: any ProjectAgentRunsApp { agentRuns }
    var subagentsApp: any ProjectSubagentsApp { agentRuns }

    /// See ``HookListening/agentTokens``: Review reads it here.
    var agentTokens: Set<String> { hookListening.agentTokens }
}

/// Starting this Mac's agents of a project's panes and following what they do.
@MainActor
protocol ProjectAgentRunsApp: AnyObject {
    func launchAgent(in pane: PaneModel, start: AgentStart?)
    func agentExited(_ pane: PaneModel, code: Int32)
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel)
    func endSubagentSessions(of panes: [PaneModel])
    func agentsStopped(_ panes: [PaneModel])
    func statusChanged(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus)
}

extension AgentRuns: ProjectAgentRunsApp {}

/// The agents and setups the servers' hosts run in the places of a project.
@MainActor
protocol ProjectServerAgentsApp: AnyObject {
    func launchServerAgent(in pane: PaneModel, start: AgentStart?, of store: ProjectStore)
    func reattachServerAgent(
        in pane: PaneModel,
        to session: TerminalSessionID,
        or start: AgentStart?,
        of store: ProjectStore
    )
    func endServerSessions(of panes: [PaneModel])
    func followAgentSettings(of host: HostID, client: HostClient)
    func followServerStarts(of host: HostID, client: HostClient)
    func serverSetup(at folder: URL, on host: HostID) -> HostRunningSetup?
    func stopServerSetup(at folder: URL, on host: HostID) async
}

extension ServerAgents: ProjectServerAgentsApp {}

/// The subagents the app's agents run, which keep the copies they work in.
@MainActor
protocol ProjectSubagentsApp: AnyObject {
    var subagentActivity: SubagentActivity { get set }
    func isAlive(_ runner: SubagentRunner) -> Bool
    var subagentRuns: Int { get }
    var liveAgentSessions: Set<String> { get }
    var busyProcessCheckInterval: Duration { get }
}

extension AgentRuns: ProjectSubagentsApp {}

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
    func commandFinished(in pane: PaneModel, of project: ProjectStore, exitCode: Int?, duration: Duration)
    func sessionEndedWithMachine(_ pane: PaneModel, of store: ProjectStore, at date: Date)
    var inbox: InboxStore { get }
}

extension AppNotices: ProjectNoticesApp {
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
    func project(at root: URL) -> ProjectStore?
    func isOpen(_ store: ProjectStore) -> Bool
    func visibilityChanged()
    /// The places of the projects on servers and the machines they are on.
    var machinesApp: any ProjectMachinesApp { get }
    /// The backlogs of the projects.
    var backlogsApp: any ProjectBacklogsApp { get }
    /// The workspaces of several repositories and the copies their agents made.
    var groupsApp: any ProjectGroupsApp { get }
    /// The hosts a project's Merges and Deletes are asked of.
    var deletesApp: any ProjectDeletesApp { get }
    /// The notices, notifications and Inbox records a project leaves.
    var noticesApp: any ProjectNoticesApp { get }
    var reviews: ReviewCenter? { get }
    /// Makes the hidden store of the repository at `folder` of `owner`, a folder of several, open in this app.
    func memberStore(at folder: URL, of owner: ProjectStore) -> ProjectStore
}

extension AppStore: ProjectStoresApp {
    var machinesApp: any ProjectMachinesApp { serverPlaces }
    var backlogsApp: any ProjectBacklogsApp { backlogs }
    var noticesApp: any ProjectNoticesApp { appNotices }

    func memberStore(at folder: URL, of owner: ProjectStore) -> ProjectStore {
        ProjectStore(project: Project(root: folder), services: owner.services, app: self, owner: owner)
    }
}

/// The backlogs of the projects, one per root.
@MainActor
protocol ProjectBacklogsApp: AnyObject {
    func backlog(for store: ProjectStore) -> BacklogStore?
}

/// The machines a project's places are on, the stores of those places, what this Mac keeps of them and what their
/// files share.
@MainActor
protocol ProjectMachinesApp: AnyObject {
    var machines: MachineStore { get }
    func showWaitingPlace(of project: ProjectStore)
    func keepHeldNotes(of places: [ProjectStore])
    func keepCacheSoon(of id: HostID)
    /// Looks at the open projects and their places again, so one that came on a machine catches up there.
    func refreshReplicas()
    var sharedFiles: SharedFilesRunner { get }
}

/// The host a project's Merges and Deletes are asked of, the stores they touch and the edits they would lose.
@MainActor
protocol ProjectDeletesApp: AnyObject {
    func hostDeletes(of store: ProjectStore?) -> HostWorkspaceDeletes
    func machineStores(of project: ProjectStore) -> (all: [ProjectStore], tabbed: [ProjectStore])
    func unsavedCount(at keys: Set<String>, agreed: Set<UUID>) -> Int
    func followServerDeletes(of host: HostID, client: HostClient)
}

extension AppStore {
    var deletesApp: any ProjectDeletesApp { deletes }
}
