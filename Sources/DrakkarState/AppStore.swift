import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// A window frame in screen points, origin at the bottom left as AppKit has it.
package struct WindowGeometry: Sendable, Hashable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ frame: WindowFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }

    var saved: WindowFrame {
        WindowFrame(x: x, y: y, width: width, height: height)
    }
}

/// A window: project tabs in its title bar, one of them shown.
@Observable
package final class WindowModel: Identifiable {
    package let id = UUID()
    package internal(set) var projects: [ProjectStore] = []
    package internal(set) var selectedProjectID: URL?
    /// True while the Inbox covers the project shown: it holds every project's items, so it stays over them all.
    var isInboxOpen = false
    /// Frame in screen points; the window reports it after moves and resizes.
    package var frame: WindowGeometry?

    init(frame: WindowGeometry? = nil) {
        self.frame = frame
    }

    /// The project shown in the window: the selected one, or the first.
    package var selectedProject: ProjectStore? {
        projects.first { $0.id == selectedProjectID } ?? projects.first
    }

    /// The window that holds the tab `project` shows in, the one with it in front first: a server's place shows in
    /// its project's tab and a hidden repository of a folder of several in the folder's, neither in ``projects``.
    package static func holding(_ project: ProjectStore, among windows: [WindowModel]) -> WindowModel? {
        let shown = project.owner ?? project
        let tab = shown.tabStore
        let holding = windows.filter { window in window.projects.contains { $0 === tab } }
        return holding.first { $0.selectedProject?.shownStore === shown } ?? holding.first
    }
}

/// Root of the app state: settings, windows, open projects, and the agents' hook events.
@Observable
package final class AppStore {
    package internal(set) var settings = Settings() {
        didSet { noticeCenter.settings = settings.notifications }
    }
    @ObservationIgnored private var settingsEchoes = SettingsEchoes()
    @ObservationIgnored private var lastSettingsWrite: Task<Void, Never>?
    package internal(set) var windows: [WindowModel] = [] {
        didSet {
            let open = Set(windows.map(\.id))
            for window in oldValue where !open.contains(window.id) { noticeCenter.windowClosed(.project(window.id)) }
        }
    }
    /// True while a window shows a project: Install in terminal needs one.
    package var hasProjectWindow: Bool {
        windows.contains { !$0.projects.isEmpty }
    }
    /// Projects listed on Welcome, newest first.
    package internal(set) var knownProjects: [Project] = []
    /// Welcome groups in display order, empty ones included.
    package internal(set) var groups: [ProjectGroup] = []
    /// Tabs of projects that are not open, by root: they come back when the project opens again.
    package internal(set) var savedLayouts: [URL: ProjectLayout] = [:]
    /// True once settings and the saved state are loaded.
    package internal(set) var isReady = false
    /// Tabs with a macOS notification, for the Dock badge.
    package internal(set) var pendingNotifications = 0
    /// Whether macOS lets Drakkar show banners, as last read: at launch, when Drakkar becomes active, and when
    /// Settings › Notifications shows.
    package internal(set) var notificationPermission = NotificationPermission.notDetermined
    /// Reads of ``notificationPermission`` started, so one that ends after a later one does not undo it.
    @ObservationIgnored private var permissionReads = 0
    /// A window the UI should bring to the front, such as after a click on a notification.
    package internal(set) var windowToFocus: UUID?
    /// A window whose history of notices the UI should open, as after a click on a macOS notification.
    package internal(set) var historyToOpen: UUID?
    /// The trashed worktrees whose teardown failed at the purge, newest first, as last read or purged.
    package internal(set) var failedTeardownEntries: [TrashedWorktree] = []
    /// Counts the changes of ``failedTeardownEntries`` other than a read of the trash: a read that started
    /// before one is older than the list.
    @ObservationIgnored var failedTeardownChanges = 0
    /// What runs on trash entries whose teardown failed, by record file: the teardown again, or an erase.
    package internal(set) var trashEntryWork: [URL: TrashEntryWork] = [:]
    /// Agents' saves of workspace settings Undo can still revert, oldest first.
    @ObservationIgnored var workspaceSettingsChanges: [AgentWorkspaceSettingsChange] = []
    /// Roots of the projects, normalized, whose "aren't set up" notice was shown since Drakkar started.
    @ObservationIgnored var notSetUpNoticed: Set<String> = []
    /// Tab identifier → the pane that raised its latest notification, focused on a click.
    @ObservationIgnored private var notifiedPanes: [String: UUID] = [:]
    /// True while a host's notice from before the window followed it is taken: it rings no dot.
    @ObservationIgnored var takesEarlierNotice = false
    /// Where each host's earlier notices end: the first following of the host in this run sets it, later clients of
    /// the host keep it.
    @ObservationIgnored var agentNoticesSince: [HostID: AgentNoticesSince] = [:]
    /// Whether Drakkar is the active app; the UI keeps it current.
    package var isActive = true {
        didSet {
            noticeCenter.isAppActive = isActive
            visibilityChanged()
        }
    }
    /// The key window; the UI keeps it current.
    package var keyWindowID: UUID? {
        didSet { visibilityChanged() }
    }
    /// Width the user dragged the sidebar to, the same in every window; `nil` for the default.
    package internal(set) var sidebarWidth: Double?
    /// Width the user dragged the Files panel to, `nil` for the default.
    package internal(set) var filesPanelWidth: Double?
    /// Width the user dragged the Ask panel to, `nil` for the default.
    package internal(set) var askPanelWidth: Double?
    /// Height the user dragged the Git log to, the same in every window; `nil` for the default.
    package internal(set) var gitLogHeight: Double?
    /// Width the user dragged the Git log's branches column to, the same in every window; `nil` for the default.
    package internal(set) var gitTreeWidth: Double?
    /// True while the user keeps the Git log's branches column hidden, the same in every window; showing it again
    /// brings back ``gitTreeWidth``.
    package internal(set) var gitTreeHidden = false
    /// Width the user dragged the Git log's details column to, the same in every window; `nil` for the default.
    package internal(set) var gitDetailsWidth: Double?
    /// Share of the Git log's details height the user dragged the commit's files to, the same in every window;
    /// `nil` for the default.
    package internal(set) var gitCommitFilesShare: Double?
    /// Width the user dragged the Push dialog's commits column to, the same in every project; `nil` for the
    /// default, which grows with the dialog.
    package internal(set) var pushCommitsWidth: Double?
    /// Width the user dragged the Session screen's PROMPTS column to, the same in every window; `nil` for the
    /// default.
    package internal(set) var sessionPromptsWidth: Double?
    /// Sizes the user dragged resizable dialogs to, by dialog, the same in every project; a dialog not
    /// listed opens at its default size.
    package internal(set) var dialogSizes: [String: DialogSize] = [:]
    /// Where the user left the Scratch window; `nil` for its default frame.
    package internal(set) var scratchWindowFrame: ScratchWindowSavedFrame?
    /// Workspaces of folders of several repositories, open or not.
    package internal(set) var workspaceGroups: [WorkspaceGroup] = []
    /// Roots, normalized, of the projects whose language servers the user answered with Not now.
    ///
    /// Not saved: the question comes back after a relaunch, and closing the project does not bring it back.
    package internal(set) var postponedLanguageServers: Set<String> = []
    /// Every notification: the windows' stacks, the history behind the bell, the missed count.
    package let noticeCenter = NoticeCenter()
    /// The long work under way in the background, which the corner of every status bar shows.
    package let activities: ActivityCenter
    /// The activity of each setup under way, by its store, workspace and kind (``followSetupActivities()``).
    @ObservationIgnored var setupActivities: [String: ActivityHandle] = [:]
    /// The notices of every machine's host: its agents' in the window, what a server did while this Mac was away.
    package let hostNotices = HostNoticeRelay()
    /// The flows, which project follows which, and the plugins built from them.
    package let flows: FlowsStore
    /// The agent of the Scratch window, outside every project.
    package let scratch: ScratchStore
    /// True while the Settings window has the keyboard: what is told then goes in its stack.
    package var isSettingsInFront = false
    /// The automations, their runs and when they run.
    package let automations: AutomationsStore
    /// The connections automations use.
    package let connections: ConnectionsStore
    /// The results of runs, and the tasks automations started.
    package let inbox: InboxStore
    /// The sessions of `Continue in terminal`.
    package let inboxPanes: InboxPanes
    /// The hosts' logs of servers no open project has a place on, in windows of their own.
    package let hostLogs = HostLogPanes()
    /// The shells of Open terminal on <server> of a move, for a server no open project has a place on.
    package let hostShells = HostLogPanes(program: .shell)
    /// The machines and the clients of their hosts.
    package let machines: MachineStore
    /// Brings the servers' copies of the connections to what this Mac allowed; `nil` without a source of them.
    package let connectionsSync: ConnectionsSyncRunner?
    /// The proxy each machine's agents start with, Settings › Proxy; `nil` without its services.
    package let agentProxy: AgentProxyStore?
    /// Brings the calls of connections on the servers into this Mac's journal of calls.
    let serverCalls = ServerConnectionCallFeeds()
    /// Brings the open projects' backlogs and shared settings on this Mac and on their servers together.
    package let replicas: ReplicaRunner
    /// Keeps the files every machine of a project shares the same on each.
    package let sharedFiles = SharedFilesRunner()
    /// Ends the moves of workspaces left in the machines' journals.
    package let moveCleanup: MoveCleanupRunner
    /// Tells this Mac's host where the agent of each pane works.
    let agentPlacements: AgentPlacements
    /// Tells each server's host where the agents of its places' panes work, by host.
    @ObservationIgnored var serverPlacements: [HostID: (client: HostClient, placements: AgentPlacements)] = [:]
    /// Follows what each server's host tells of its agents, by host, with the client it follows through.
    @ObservationIgnored var serverAgentFollowing: [HostID: (client: HostClient, task: Task<Void, Never>)] = [:]
    /// Tells each server's host the Mac's settings its agents go by, by host.
    @ObservationIgnored var settingsFollowing: [HostID: FollowedSettingsHost] = [:]
    /// True once a change of the settings servers' agents go by is told to every followed server.
    @ObservationIgnored var observesAgentSettings = false
    /// Follows the agents each server's host starts itself and the setups that wait before it does, by host.
    @ObservationIgnored var startsFollowing: [HostID: FollowedStartsHost] = [:]
    /// The setups each server's host runs itself, by host and the normalized path of their workspace: their rows read
    /// as setting up, with Stop setup.
    package internal(set) var serverRunningSetups: [HostID: [String: HostRunningSetup]] = [:]
    /// Follows what each server's host tells of its Deletes and its trash, by host, with the client it follows through.
    @ObservationIgnored var serverDeleteFollowing: [HostID: (client: HostClient, task: Task<Void, Never>)] = [:]
    /// The writes of servers' caches waiting a moment for the Review notes held for them to stop changing.
    @ObservationIgnored var cacheWrites: [HostID: Task<Void, Never>] = [:]
    /// The places taken from servers whose Undo still runs, by removal: the client of their host and their purge.
    @ObservationIgnored var placePurges: [UUID: (client: HostClient, purge: Task<Void, Never>)] = [:]
    /// How long a place taken from a server can be put back.
    @ObservationIgnored var placeRemovalUndo = TrashKeeper.undoWindow
    /// Projects moved to the Trash or deleted on their server whose purge has not run yet.
    package internal(set) var trashedProjects: [TrashedProjectRecord] = []
    /// The purges of ``trashedProjects`` waiting for their time, or running, by record.
    @ObservationIgnored var projectPurges: [UUID: Task<Void, Never>] = [:]
    /// The records of ``trashedProjects`` whose purge runs now: their Undo is over.
    @ObservationIgnored var purgingProjects: Set<UUID> = []
    /// The corner's activities of the purges that run, by record.
    @ObservationIgnored var purgeActivities: [UUID: ActivityHandle] = [:]
    /// Follows the projects' purges, as tests do.
    @ObservationIgnored package weak var purgeDelegate: (any ProjectPurgeDelegate)?
    private let commandShortcut: CommandShortcut
    /// The shortcuts ``settings`` give the commands a text names.
    package var commandKeys: CommandKeys {
        let (shortcut, keymap) = (commandShortcut, settings.keymap)
        return { shortcut($0, keymap) }
    }
    /// The tabs of projects that live only on a server, waiting at launch for what is known of their servers.
    @ObservationIgnored var serverTabsToRestore: [ServerTabToRestore] = []
    /// True once the servers and what this Mac kept of them are read: the tabs of projects that live only on a server
    /// can open.
    @ObservationIgnored var serverCachesRead = false
    /// The panes whose sessions ended with their server lately, by host, gathered into one notice
    /// (``sessionEndedWithMachine(_:of:at:)``).
    @ObservationIgnored var endedSessions: [HostID: EndedSessions] = [:]
    /// Tells that a server's host started anew under the sessions of panes.
    @ObservationIgnored package weak var machineRestarts: (any MachineRestartDelegate)?
    /// The terminals of this Mac's panes, which tell who may have a pane's secrets.
    @ObservationIgnored package weak var paneTerminals: (any PaneTerminals)?
    /// The workspaces of several repositories this Mac's host keeps: ``workspaceGroups`` is what it last told.
    let groupRecords: HostWorkspaceGroups

    @ObservationIgnored let services: StoreServices
    @ObservationIgnored private(set) var preferences: [ProjectPreferences] = [] {
        didSet { preferencesRevision &+= 1 }
    }
    /// What each server keeps about the projects' places there, by its host id, as last read from it: the settings
    /// the project's machines share and the server's own (``preferences(for:)``).
    @ObservationIgnored var placePreferences: [HostID: [ProjectPreferences]] = [:] {
        didSet { preferencesRevision &+= 1 }
    }
    /// Counts the changes of the projects' preferences: read before ``preferences(for:)`` by what must follow them,
    /// such as the folders a project leaves out, which the preferences themselves do not let observe.
    package private(set) var preferencesRevision = 0
    /// The one way to each server's preferences of its places, by host (``ServerPreferences``).
    @ObservationIgnored var serverPreferences: [HostID: ServerPreferences] = [:]
    /// The launchers of new agents; Restart listening replaces them with ones for the new port.
    @ObservationIgnored var launcher: Task<AgentLaunchers?, Never>?
    /// The tokens of this launch's hook endpoints, Restart listening's new ones too.
    ///
    /// A process carrying one in `DRAKKAR_TOKEN` was started by an agent of this Drakkar. Never logged or shown.
    @ObservationIgnored var agentTokens: Set<String> = []
    /// Counts the Restart listening of this launch: a restart that a newer one overtook leaves it the notices.
    @ObservationIgnored var listeningRestarts = 0
    /// True from an outage of the hook server until Restart listening brings it back: an unsolved problem.
    package internal(set) var isHookServerDown = false
    /// The agent the outage of the hook server speaks of; `nil` when agents of several kinds run.
    @ObservationIgnored var hookServerLostAgent: AgentKind?
    /// True once "… can’t use Drakkar’s tools" was raised in this launch, shown or not.
    @ObservationIgnored var toolsNoticeShown = false
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The last write of the state; the next one waits for it, so the newest state lands last.
    @ObservationIgnored private(set) var stateWrite: Task<Void, Never>?
    @ObservationIgnored var restoring = false
    /// Processes of agents whose panes Drakkar closed, with the session each ran, while the registry still lists
    /// them: a pid that comes back on another session is another process.
    @ObservationIgnored var stoppedAgents: [Int32: String] = [:]
    /// How a resume waits for the processes of ``stoppedAgents`` on its session to be gone.
    @ObservationIgnored var stoppedAgentWait = StoppedAgentWait()
    /// This Mac's host keeping the Mac awake while its own agents and automation runs work.
    @ObservationIgnored package let thisMacAwake: ThisMacAwake
    /// Deleted worktrees waiting for Undo or the purge.
    @ObservationIgnored let trash: TrashKeeper
    /// What the hooks told about subagents and sessions this run, so Drakkar never removes the copy
    /// of a subagent that may still work in it.
    @ObservationIgnored var subagentActivity: SubagentActivity
    /// The folders of subagents' copies of workspaces of several repositories being checked for removal, by
    /// normalized path: each project's store asks for its own copy, and one check takes them all.
    @ObservationIgnored var removingGroupCopies: Set<String> = []
    /// Review of every open project, for an agent's `merge_workspace` while Review may be closed.
    ///
    /// The composition root sets it.
    @ObservationIgnored package weak var reviews: ReviewCenter?
    /// The app's updates, for the links of their notices.
    ///
    /// The composition root sets it.
    @ObservationIgnored package weak var updates: AppUpdates?
    /// The backlogs of the project roots, by normalized root (``backlog(for:)``).
    @ObservationIgnored var backlogs: [String: BacklogStore] = [:]
    /// The latest macOS banner of each run of an agent's backlog changes, by its replacement key: a change
    /// soon after joins it, so one banner tells them all.
    @ObservationIgnored var backlogBanners: [String: BacklogBanner] = [:]
    /// Counts the changes of ``subagentActivity``: the copies' rows read it with this, so a subagent's
    /// start, stop or ended session shows.
    var subagentRuns = 0
    /// The windows opened before the host's lists of workspaces were followed: the start of the following reads
    /// every list again.
    @ObservationIgnored private var listsMissedFollowing = false
    /// `ws-N` names promised to workspaces being created in any project, before their folders exist.
    ///
    /// One set for all projects: a workspace of a folder of several repositories takes its name in each of
    /// its projects, so two projects creating at once could otherwise pick the same name.
    @ObservationIgnored var reservedWorkspaceNames: Set<String> = []
    /// How many names of ``reservedWorkspaceNames`` were given back.
    @ObservationIgnored var releasedWorkspaceNames = 0
    /// How often the processes that keep agents' copies and external worktrees busy are checked for
    /// having exited (``ProjectStore/refreshBusy(workRead:)``).
    @ObservationIgnored var busyProcessCheckInterval = Duration.seconds(5)
    /// The current time an agent's turn ends at, when the usage limit of an event starts over and when a project
    /// opens; tests move it on instead of waiting.
    @ObservationIgnored package var now: () -> Date = { Date() }
    /// The last status-line update of any agent that told of subscription limits: the limits are the account's,
    /// and an agent without updates of its own, such as the Scratch one, goes by it.
    @ObservationIgnored var lastLimits: AgentUsage?

    private static let log = DrakkarLog(.app)
    private static let saveDelay = Duration.seconds(1)

    /// Creates the store; nothing runs until ``start(launchDirectory:)``.
    ///
    /// - Parameters:
    ///   - services: The services the stores call.
    ///   - thisMac: This Mac's host, which only ``machines`` connects to.
    ///   - commandShortcut: The shortcut a keymap gives a command a text names.
    package init(services: StoreServices, thisMac: LocalHost, commandShortcut: @escaping CommandShortcut) {
        self.commandShortcut = commandShortcut
        var services = services
        services.thisMacId = thisMac.hostId
        self.services = services
        let machines = MachineStore(thisMac: thisMac)
        self.machines = machines
        let activities = ActivityCenter()
        self.activities = activities
        agentPlacements = AgentPlacements(client: machines.thisMac.client)
        let groupLog = DrakkarLog(.storage)
        groupRecords = HostWorkspaceGroups(client: machines.thisMac.client) { method, error in
            groupLog.error("A call of the workspace groups failed", error: error, context: method)
        }
        subagentActivity = SubagentActivity(copyNames: services.agents.subagentCopyNames)
        thisMacAwake = ThisMacAwake(client: machines.thisMac.client)
        trash = TrashKeeper(services: services, host: HostWorkspaceDeletes(client: machines.thisMac.client))
        flows = FlowsStore(
            store: services.flowStore,
            plugins: services.flowPlugins,
            imports: services.flowImports,
            dialect: services.adapters.flowDialect,
            reservedNames: services.adapters.agents.reservedFlowNames,
            loading: services.adapters.agents.flowLoadCommands
        )
        scratch = ScratchStore(services: services)
        automations = AutomationsStore(
            services: services.automations,
            watcher: services.fileWatcher,
            createFolder: services.createFolder
        )
        connections = ConnectionsStore(
            services: services.automations,
            adapters: services.adapters,
            environment: services.environment
        )
        inbox = InboxStore(
            services: services.automations,
            watcher: services.fileWatcher,
            createFolder: services.createFolder
        )
        inboxPanes = InboxPanes(services: services.automations, adapters: services.adapters)
        connectionsSync = services.connectionsSource.map { source in
            ConnectionsSyncRunner(
                machines: machines,
                source: source,
                renameQueue: services.automations?.renameQueue,
                activities: activities
            )
        }
        agentProxy = services.agentProxy.map {
            AgentProxyStore(machines: machines, services: $0, watcher: services.fileWatcher)
        }
        replicas = ReplicaRunner(machines: machines)
        moveCleanup = MoveCleanupRunner(machines: machines)
        inbox.sessions = inboxPanes
        flows.app = self
        scratch.app = self
        automations.app = self
        connections.app = self
        connectionsSync?.delegate = self
        replicas.delegate = self
        sharedFiles.app = self
        inbox.app = self
        inboxPanes.app = self
        hostLogs.app = self
        hostShells.app = self
        hostNotices.app = self
        agentProxy?.delegate = self
        serverCalls.app = self
        moveCleanup.delegate = self
        trash.delegate = self
        connectNoticeCenter()
    }

    /// All open projects, window by window.
    package var projects: [ProjectStore] {
        windows.flatMap(\.projects)
    }

    /// Every project store: the open projects, each followed by the hidden members of a folder of several
    /// repositories.
    ///
    /// Work that follows git, copies, the trash or ports goes over these; what a window shows, over
    /// ``projects``.
    package var allStores: [ProjectStore] {
        projects.flatMap { [$0] + $0.members }
    }

    /// The stores of the repository at `root` among ``allStores``: a member and the project of its own
    /// window may both read it.
    func stores(at root: URL) -> [ProjectStore] {
        let key = PathKey.normalized(root)
        return allStores.filter { PathKey.normalized($0.project.root) == key }
    }

    /// True while `store` is open: in a window, or a member of a project that is.
    func isOpen(_ store: ProjectStore) -> Bool {
        window(of: store.owner ?? store) != nil
    }

    // MARK: - Start

    /// Connects to this Mac's host, loads settings, starts the hook server, restores the saved windows.
    ///
    /// - Parameters:
    ///   - launchDirectory: The working directory the app was started in; on a first launch a
    ///     repository there opens as the first project.
    ///   - settingsLoaded: Runs as soon as ``settings`` holds the saved ones, before any window is
    ///     restored, e.g. so restored terminals start with them.
    package func start(launchDirectory: URL?, settingsLoaded: () -> Void = {}) async {
        followPlaces()
        machines.start()
        settings = await services.settings.load()
        settingsLoaded()
        followAwake()
        // Before the launchers: the agent files carry This Mac's proxy.
        await startAgentProxy()
        launcher = Task { [weak self, services, flows] in
            let made = await Self.makeLauncher(services, flows: flows) { self?.agentProxy?.macProxy }
            if let made { self?.agentTokens.insert(made.token) }
            return made
        }
        await flows.start()
        // The context of a starting session, the checks of the flows and the waits for the reports of workspaces are
        // this Mac's host's.
        await services.hookServer.provideMCPTools(DrakkarTools(app: self))
        await services.hookServer.provideAgentEnvironment(
            AgentEnvironmentProvider(
                paneSession: { [weak self] agentID in await self?.shellPaneSession(ofPane: agentID) },
                secrets: { [weak self] agentID in await self?.shellAgentEnvironment(ofPane: agentID) ?? [:] }
            )
        )
        listenForHooks()
        hostNotices.start()
        listenForHookOutages()
        listenForUnexpandedHeaders()
        listenForSettings()
        listenForNotifications()
        listenForStorageChanges()
        listenForHostDeletes()
        // The projects open, and read their lists, once the host's word on them is followed.
        for await _ in listenForWorkspaceLists() {}
        await restore()
        syncAllPlaces()
        replicas.start()
        if windows.isEmpty, let launchDirectory, launchDirectory.path(percentEncoded: false) != "/" {
            await openFirstRepository(at: launchDirectory)
        }
        // The projects' flows are known once their preferences are restored.
        flows.scheduleSync()
        restartFetch()
        tellWorkspaceWork()
        followSetupActivities()
        trash.startSweeping { [weak self] in
            self?.allStores.map { ($0.project.root, $0.watch.worktreeLayout?.root) } ?? []
        }
        // Teardowns that failed in earlier runs wait in the trash: unsolved problems from the start.
        tasks.append(Task { [weak self] in await self?.failedTeardowns() })
        schedulePurges()
        isReady = true
        // Changes made while the windows were restored were not saved yet.
        scheduleSave()
        // After the windows and settings: a task an automation asked for opens in them.
        inboxPanes.removeLeftovers()
        // The connections first take their folders into their names and the automations follow: what was missed runs
        // after that, by the new names.
        await automations.start(startsProgram: false)
        await connections.start()
        // After the connections took their folders into their names: the servers get the names that stay.
        connectionsSync?.start()
        serverCalls.start()
        await automations.startProgram()
        await inbox.start()
    }

    /// Stops the app's background work in one turn of the main actor, first of what quitting stops.
    func stopBackgroundWork() {
        tasks.forEach { $0.cancel() }
        fetchTask?.cancel()
        saveTask?.cancel()
        hostNotices.stop()
        thisMacAwake.stop()
        trash.stop()
        // A project's purge goes on at the next launch: its record is saved.
        projectPurges.values.forEach { $0.cancel() }
        flows.stop()
        automations.stop()
        connections.stop()
        connectionsSync?.stop()
        agentProxy?.stop()
        serverCalls.stop()
        replicas.stop()
        inbox.stop()
        inboxPanes.endAll()
    }

    /// Starts the hook server, or takes its endpoint, and writes the hook files and flow plugins for it.
    ///
    /// - Parameters:
    ///   - services: The hook server and where the hook files go.
    ///   - flows: Rebuilds the flow plugins for the endpoint.
    ///   - listeningAgain: Restart listening: a new port and a new token.
    ///   - proxy: The proxy Drakkar sets for this Mac's agents, read as the files are written.
    /// - Returns: The launchers of new agents; `nil` when the server cannot listen or an agent's hook
    ///   settings cannot be written.
    static func makeLauncher(
        _ services: StoreServices,
        flows: FlowsStore,
        listeningAgain: Bool = false,
        proxy: () -> AgentProxy?
    ) async -> AgentLaunchers? {
        do {
            let endpoint =
                listeningAgain ? try await services.hookServer.listenAgain() : try await services.hookServer.start()
            // Before the launchers are handed out: an agent started with them waits for this rebuild.
            await flows.useHookEndpoint(endpoint)
            let proxy = proxy()
            var launchers: [AgentKind: any AgentLauncher] = [:]
            for adapter in services.adapters.all {
                launchers[adapter.kind] = try adapter.launcher(
                    for: endpoint,
                    environment: services.environment,
                    proxy: proxy
                )
            }
            return AgentLaunchers(endpoint: endpoint, byAgent: launchers)
        } catch {
            log.error("Hook server failed to start", error: error)
            return nil
        }
    }

    /// Opens the launch folder when it is a repository or holds repositories on its first level.
    private func openFirstRepository(at directory: URL) async {
        do {
            if try await services.git.repositoryRoot(containing: directory) == nil,
                await services.files.nestedRepositories(in: directory).isEmpty
            {
                return
            }
        } catch {
            Self.log.error("Launch folder check failed", error: error)
            return
        }
        await open(directory)
    }

    /// Opens the folders a launch asked for, each as a project; the last one comes forward.
    ///
    /// They come from `open -a`, the Dock and later launches; what is not a folder is passed over.
    package func openRequested(_ folders: [URL]) async {
        for folder in folders where await folderExists(folder) {
            await open(folder)
        }
    }

    // MARK: - Projects and windows

    /// Opens a folder as a project: its repository root, or the folder itself without git; a folder that
    /// holds repositories on its first level is one project of several (``RepositoryState/multiRepo(_:)``).
    ///
    /// An open project is selected instead; a new one goes to `window`, or a new window.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - window: Where a project not open yet goes; `nil` for the first window, or a new one.
    ///   - focus: False for work of its own, such as a task an automation started: nothing comes forward, and the
    ///     window goes on showing what it shows.
    /// - Returns: The project's store; `nil` while the project at that root is being moved to the Trash, which a
    ///   notice tells.
    @discardableResult
    package func open(_ folder: URL, in window: WindowModel? = nil, focus: Bool = true) async -> ProjectStore? {
        let root: URL
        do {
            root = try await services.git.repositoryRoot(containing: folder) ?? folder
        } catch {
            root = folder
        }
        if let existing = project(at: root) {
            noteOpened(root)
            if focus { select(existing) }
            return existing
        }
        guard !refusesOpeningWhilePurged(root, noticeIn: window.map { .project($0.id) }) else { return nil }
        let store = ProjectStore(project: Project(root: root), services: services, app: self)
        let target = window ?? windows.first ?? makeWindow(frame: nil)
        target.projects.append(store)
        if !focus, target.selectedProjectID == nil { target.selectedProjectID = store.id }
        remember(store.project)
        // Taken before the load: a save while it runs, or closing the project, keeps it.
        let layout = takeSavedLayout(for: root)
        store.tabState.layoutToRestore = layout
        // Shown before the load, not after: a project the user picks while it loads stays in front.
        if focus { select(store) }
        store.tabState.startOpening()
        await store.load()
        if let layout, store.tabState.layoutToRestore != nil { store.restore(layout) }
        store.tabState.finishOpening()
        if focus { visibilityChanged() }
        syncPlaces(of: store)
        scheduleSave()
        // Its tabs are known now, and a point whose agent's tab is not among them can be taken again.
        inbox.noteAgentStatusChanged()
        return store
    }

    /// The open project rooted at `root`.
    package func project(at root: URL) -> ProjectStore? {
        projects.first { PathKey.normalized($0.project.root) == PathKey.normalized(root) }
    }

    /// The open project at `root`, else the hidden member of an open folder of several that reads it.
    package func projectOrMember(at root: URL) -> ProjectStore? {
        project(at: root) ?? stores(at: root).first
    }

    /// The window that holds `project`, or the tab of the project whose place on a server it reads.
    package func window(of project: ProjectStore) -> WindowModel? {
        let tab = project.tabStore
        return windows.first { $0.projects.contains { $0 === tab } }
    }

    /// Shows `project` in its window and brings the window forward.
    ///
    /// - Parameters:
    ///   - project: The project to show.
    ///   - keepsInbox: True when the Inbox stays over it, as for a click on a project tab. Whatever else leads to
    ///     another project means to show it.
    package func select(_ project: ProjectStore, keepsInbox: Bool = false) {
        guard let window = window(of: project) else { return }
        // The project already shown keeps it: a late call must not close what the user has just opened.
        if !keepsInbox, window.selectedProject !== project { window.isInboxOpen = false }
        window.selectedProjectID = project.id
        windowToFocus = window.id
        visibilityChanged()
        scheduleSave()
    }

    /// Moves a project tab to `index` among the projects of `window`: dragged along its own title bar or into another
    /// window's.
    package func move(_ project: ProjectStore, to window: WindowModel, at index: Int) {
        guard let source = self.window(of: project) else { return }
        source.projects.removeAll { $0 === project }
        let position = max(0, min(index, window.projects.count))
        window.projects.insert(project, at: position)
        window.selectedProjectID = project.id
        if source.projects.isEmpty {
            windows.removeAll { $0 === source }
        } else if source !== window, source.selectedProjectID == project.id {
            source.selectedProjectID = source.projects.first?.id
        }
        visibilityChanged()
        scheduleSave()
    }

    /// Moves a project tab out into a new window (dropping a tab outside every window).
    @discardableResult
    package func detach(_ project: ProjectStore, frame: WindowGeometry?) -> WindowModel? {
        guard let source = window(of: project), source.projects.count > 1 else { return nil }
        let window = makeWindow(frame: frame)
        move(project, to: window, at: 0)
        return window
    }

    /// Forgets a window the user closed; its projects close with their terminals.
    package func closeWindow(_ window: WindowModel) {
        guard windows.contains(where: { $0 === window }) else { return }
        // The projects stay in the Welcome list; the next save leaves this window out.
        for project in window.projects {
            keepLayout(of: project)
            project.close()
        }
        windows.removeAll { $0 === window }
        scheduleSave()
    }

    /// Closes one project tab of a window, as closing the window does for each of them.
    ///
    /// The tab next to it is shown; the window goes with its last project.
    package func closeProject(_ project: ProjectStore) {
        guard let window = window(of: project), let index = window.projects.firstIndex(where: { $0 === project })
        else { return }
        let wasSelected = window.selectedProject === project
        keepLayout(of: project)
        project.close()
        window.projects.remove(at: index)
        if window.projects.isEmpty {
            windows.removeAll { $0 === window }
        } else if wasSelected {
            window.selectedProjectID = window.projects[min(index, window.projects.count - 1)].id
            visibilityChanged()
        }
        scheduleSave()
    }

    /// Remembers where a window is, for the next launch.
    package func windowMoved(_ window: WindowModel, to frame: WindowGeometry) {
        guard window.frame != frame else { return }
        window.frame = frame
        scheduleSave()
    }

    /// Keeps the sidebar width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeSidebar(to width: Double?) {
        guard sidebarWidth != width else { return }
        sidebarWidth = width
        scheduleSave()
    }

    /// Keeps the Files panel width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeFilesPanel(to width: Double?) {
        guard filesPanelWidth != width else { return }
        filesPanelWidth = width
        scheduleSave()
    }

    /// Keeps the Ask panel width the user dragged to, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeAskPanel(to width: Double?) {
        guard askPanelWidth != width else { return }
        askPanelWidth = width
        scheduleSave()
    }

    /// Keeps the Git log height the user dragged to, for every window and the next launch.
    ///
    /// - Parameter height: Height in points, already within limits; `nil` goes back to the default.
    package func resizeGitLog(to height: Double?) {
        guard gitLogHeight != height else { return }
        gitLogHeight = height
        scheduleSave()
    }

    /// Keeps where the user left the Scratch window and how large they made it, for the next time it shows and
    /// the next launch.
    ///
    /// - Parameter frame: The window's frame on the screens; `nil` goes back to the default frame.
    package func moveScratchWindow(to frame: ScratchWindowSavedFrame?) {
        guard scratchWindowFrame != frame else { return }
        scratchWindowFrame = frame
        scheduleSave()
    }

    /// Keeps the width of the Git log's branches column, for every window and the next launch.
    package func resizeGitTree(to width: Double?) {
        guard gitTreeWidth != width else { return }
        gitTreeWidth = width
        scheduleSave()
    }

    /// Hides or shows the Git log's branches column, for every window and the next launch; its width stays for
    /// when it shows again.
    package func hideGitTree(_ hidden: Bool) {
        guard gitTreeHidden != hidden else { return }
        gitTreeHidden = hidden
        scheduleSave()
    }

    /// Keeps the width of the Git log's commit details column, for every window and the next launch.
    package func resizeGitDetails(to width: Double?) {
        guard gitDetailsWidth != width else { return }
        gitDetailsWidth = width
        scheduleSave()
    }

    /// Keeps the share of the Git log's details height the commit's files take, for every window and the next
    /// launch.
    ///
    /// - Parameter share: From 0 to 1, already within limits; `nil` goes back to the default.
    package func resizeGitCommitFiles(to share: Double?) {
        guard gitCommitFilesShare != share else { return }
        gitCommitFilesShare = share
        scheduleSave()
    }

    /// Keeps the width of the Push dialog's commits column, for every project and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizePushCommits(to width: Double?) {
        guard pushCommitsWidth != width else { return }
        pushCommitsWidth = width
        scheduleSave()
    }

    /// Keeps the width of the Session screen's PROMPTS column, for every window and the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeSessionPrompts(to width: Double?) {
        guard sessionPromptsWidth != width else { return }
        sessionPromptsWidth = width
        scheduleSave()
    }

    /// Keeps the size a resizable dialog was dragged to, for every project and the next launch.
    ///
    /// - Parameters:
    ///   - dialog: The dialog's key, the same each time it opens, such as `commit`.
    ///   - size: Size in points, already within limits; `nil` goes back to the default.
    package func resizeDialog(_ dialog: String, to size: DialogSize?) {
        guard dialogSizes[dialog] != size else { return }
        dialogSizes[dialog] = size
        scheduleSave()
    }

    /// The UI took care of a focus request.
    package func focusHandled() {
        windowToFocus = nil
    }

    func makeWindow(frame: WindowGeometry?) -> WindowModel {
        let window = WindowModel(frame: frame)
        windows.append(window)
        return window
    }

    func remember(_ project: Project) {
        var entry = project
        // The name and group the user gave it on Welcome outlive the open, and so do its id and its places on servers.
        if let known = knownProject(at: project.root) {
            entry.name = known.name
            entry.group = known.group
            entry.projectId = known.projectId
            entry.places = known.places
        }
        entry.lastOpened = now()
        knownProjects.removeAll { PathKey.normalized($0.root) == PathKey.normalized(project.root) }
        knownProjects.insert(entry, at: 0)
        forgetTrash(ofProjectAt: project.root, on: project.rootHost)
    }

    // MARK: - Agents

    /// Remembers the program the user chose for an agent and starts its panes that could not find one.
    package func useAgent(_ kind: AgentKind, at path: String) async {
        var updated = settings
        updated.agentPaths[kind] = path
        await saveSettings(updated)
        await services.adapters[kind]?.locator.forget()
        for project in projects {
            for pane in project.tabs.flatMap(\.orderedPanes) where pane.kind == kind && pane.agentMissing != nil {
                project.panePrograms.restart(pane)
            }
        }
        if let pane = scratch.pane, pane.kind == kind, pane.agentMissing != nil { scratch.retry() }
        inboxPanes.retryMissing(kind)
    }

    /// Tabs with a working agent close without asking from now on ("Don't ask again" in Close ✻ name?).
    func stopAskingBeforeClosingTab() {
        var updated = settings
        updated.askBeforeClosingWorkingAgent = false
        saveSettingsSoon(updated)
    }

    /// Stops asking before panes and tabs with a running program close.
    ///
    /// "Don't ask again" in Close the pane? and Close the tab?.
    func stopAskingBeforeClosingPane() {
        var updated = settings
        updated.askBeforeClosingRunningPane = false
        saveSettingsSoon(updated)
    }

    /// Saves new settings; listeners, this store included, get them through the settings stream.
    package func saveSettings(_ updated: Settings) async {
        settings = updated
        settingsEchoes.saved(updated)
        await queueSettingsWrite(updated).value
    }

    /// Takes new settings at once and saves them in a task: until the store notes them, the stream's echo of an
    /// earlier save would put back what they replace.
    package func saveSettingsSoon(_ updated: Settings) {
        settings = updated
        settingsEchoes.saved(updated)
        queueSettingsWrite(updated)
    }

    @discardableResult
    private func queueSettingsWrite(_ updated: Settings) -> Task<Void, Never> {
        let earlier = lastSettingsWrite
        let write = Task {
            await earlier?.value
            await writeSettings(updated)
        }
        lastSettingsWrite = write
        return write
    }

    private func writeSettings(_ updated: Settings) async {
        do {
            try await services.settings.save(updated)
        } catch {
            Self.log.error("Saving settings failed", error: error)
        }
    }

    func owner(of pane: PaneModel) -> (ProjectStore, TabModel)? {
        for project in projects + placeStores {
            if let tab = project.tabs.first(where: { $0.panes[pane.id] === pane }) { return (project, tab) }
        }
        return nil
    }

    /// Where an agent runs: its project, tab and pane.
    struct AgentPlace {
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    func place(ofAgent agentID: String) -> AgentPlace? {
        for project in projects + placeStores {
            for tab in project.tabs {
                if let pane = tab.orderedPanes.first(where: { $0.agentID == agentID }) {
                    return AgentPlace(project: project, tab: tab, pane: pane)
                }
            }
        }
        return nil
    }

    /// Follows what this Mac's host tells of its agents: the events of their hooks, what their status lines
    /// report and what its waits and checks found of their turns, and the last of each agent when the host's journal
    /// lost what came between.
    private func listenForHooks() {
        tasks.append(followAgents(of: services.thisMacId, client: machines.thisMac.client))
    }

    /// Follows what the host `host` tells of its agents, into the panes that run them.
    func followAgents(of host: HostID, client: HostClient) -> Task<Void, Never> {
        let since = agentNoticesSince[host] ?? AgentNoticesSince()
        agentNoticesSince[host] = since
        let notices = client.agentNotices(of: host, since: since)
        let own = client.connectionID.uuidString
        return Task { [weak self] in
            var following = AgentFollowing(own: own)
            for await delivery in notices { self?.take(delivery, following: &following) }
        }
    }

    /// Takes one delivery of a host's `agents` topic into the panes that run its agents.
    func take(_ delivery: AgentNoticeDelivery, following: inout AgentFollowing) {
        switch delivery {
        case .notice(let notice):
            if let agentID = notice.agentID, following.workingAcross.remove(agentID) != nil {
                workGoesOn(ofAgent: agentID)
            }
            take(notice, own: following.own)
        case .earlier(let notice):
            let leftAtWork = takeEarlier(notice, own: following.own)
            if let agentID = notice.agentID {
                if leftAtWork {
                    following.workingAcross.insert(agentID)
                } else {
                    following.workingAcross.remove(agentID)
                }
            }
        case .snapshot(let records): adoptAgentRecords(records)
        case .trouble(let trouble, let detail):
            Self.hookLog.error("An agent's hooks are in trouble", detail: detail.map { "\(trouble): \($0)" } ?? trouble)
        }
    }

    private static let hookLog = DrakkarLog(.hooks)

    /// Takes what a host told of one of its agents; a fact the window's own connection `own` told, its pane has
    /// already.
    private func take(_ notice: AgentNotice, own: String) {
        switch notice {
        case .event(let event): handle(event)
        case .usage(let agentID, let usage): noteUsage(usage, ofAgent: agentID)
        case .turn(let agentID, let fact, let origin) where origin != own: take(fact, ofAgent: agentID)
        case .turn: break
        }
    }

    /// Takes a notice the host told before the window followed it, such as what a server's agent did while the app
    /// was closed: it brings the agent's turn up to date as old news, ringing no dot, and a restored agent stays quiet
    /// through it, as one of this Mac stays until it works again.
    ///
    /// - Returns: True when the notice left a quiet agent at work: its work goes on across the restore.
    private func takeEarlier(_ notice: AgentNotice, own: String) -> Bool {
        let pane = notice.agentID.flatMap { runningAgent($0)?.pane }
        let wasQuiet = pane?.isQuietAfterRestore == true
        takesEarlierNotice = true
        take(notice, own: own)
        takesEarlierNotice = false
        guard let pane, wasQuiet else { return false }
        pane.isQuietAfterRestore = true
        return UnseenEvents.isWork(pane.displayStatus)
    }

    /// Ends the quiet of a restored agent whose work went on across the restore, once its host tells of it as it
    /// happens: the end of that work is news.
    private func workGoesOn(ofAgent agentID: String) {
        guard let pane = runningAgent(agentID)?.pane, UnseenEvents.isWork(pane.displayStatus) else { return }
        pane.isQuietAfterRestore = false
    }

    /// Takes the status, hold and usage the host last knew of each agent in a pane, for the notices its journal no
    /// longer holds: an agent whose status changed meanwhile would otherwise stay as it was.
    ///
    /// A record of a session the pane no longer runs, or of a pane whose process ended, changes no status.
    func adoptAgentRecords(_ records: [AgentRecord]) {
        for record in records {
            guard let agentID = record.agentID, let agent = runningAgent(agentID) else { continue }
            let pane = agent.pane
            // A record of the pane's last session, or of an agent that exited since, is not this one's.
            guard pane.exit == nil, pane.sessionID == record.sessionID else { continue }
            if let usage = record.usage { noteUsage(usage, ofAgent: agentID) }
            guard let status = record.status else { continue }
            let hold = record.hold ?? pane.turn.hold
            guard pane.status != status || pane.turn.hold != hold else { continue }
            let before = pane.displayStatus
            pane.status = status
            pane.changeTurn { $0.hold = hold }
            statusChanged(of: agent, from: before)
        }
    }

    /// Remembers the processes of agents whose panes closed: until they are gone, their registry
    /// entries do not count as the session running elsewhere.
    func agentsStopped(_ panes: [PaneModel]) {
        endServerSessions(of: panes)
        for pane in panes where pane.kind.isAgent && pane.exit == nil {
            if let pid = pane.processID, let session = pane.sessionID { stoppedAgents[pid] = session }
        }
        endSubagentSessions(of: panes.filter { $0.exit == nil })
    }

    /// Applies an agent's event to the pane whose agent sent it.
    package func handle(_ event: AgentEvent) {
        guard let agentID = event.paneID, let agent = runningAgent(agentID) else { return }
        let pane = agent.pane
        guard pane.owns(event) else {
            followOtherSession(event, of: pane)
            return
        }
        let before = pane.displayStatus
        let wasInShell = pane.isInShell
        let sessionBefore = pane.sessionID
        // A hook that comes after the process ended, such as a permission request it never waited
        // for, must not cover "exited".
        if pane.exit == nil, pane.admit(event) {
            pane.apply(event, limitResetsAt: limitReset(of: pane, at: event.receivedAt ?? now()), home: home(of: agent))
        }
        if event.subagentID == nil { followTurn(event, of: pane) }
        if before.isBusy { endTurn(of: pane) }
        if let sessionBefore, pane.sessionID != sessionBefore { followSession(of: pane, from: sessionBefore) }
        if let place = agent.place { followInProject(event, of: place) }
        followSubagentCopies(event)
        followShell(of: pane, wasInShell: wasInShell)
        statusChanged(of: agent, from: before)
    }

    /// Saves a pane whose agent typed in its shell came or went, and tells this Mac's host of one that went.
    private func followShell(of pane: PaneModel, wasInShell: Bool) {
        guard wasInShell != pane.isInShell else { return }
        if wasInShell { tellTurn(.shellLeft, of: pane) }
        scheduleSave()
    }

    /// Follows a session the pane does not take, such as a background copy its agent forked, only as far as
    /// the copies its subagents work in: they must not look abandoned while it runs.
    private func followOtherSession(_ event: AgentEvent, of pane: PaneModel) {
        switch event.kind {
        case .sessionStarted: pane.otherSessions.insert(event.sessionID)
        case .sessionEnded: pane.otherSessions.remove(event.sessionID)
        default: followSubagentCopies(event)
        }
    }

    /// What an agent's `event` means for the project it runs in.
    private func followInProject(_ event: AgentEvent, of place: AgentPlace) {
        let project = place.project
        project.panePrograms.readSessionTitle(of: place.pane, after: event)
        // An agent's child that stopped working may be merged into its parent already.
        if case .turnEnded = event.kind {
            project.removals.scheduleMergeChecks(after: [project.workspace(of: place.tab)])
        }
        // A turn a host told of before the window followed it is old news, as its ring is.
        if event.subagentID == nil, event.endsTurn, !takesEarlierNotice, !isVisible(place.tab, in: project) {
            place.pane.answeredSinceSeen = true
        }
    }

    /// Keeps what the reports of the workspaces the agent in `pane` created know of its turn, after its own
    /// `event`.
    private func followTurn(_ event: AgentEvent, of pane: PaneModel) {
        if event.endsSession || event.isUserPrompt {
            pane.answersUserWhileHeld = event.isUserPrompt && pane.holdingWorkspaces > 0
        }
        if event.isPrompt {
            if !event.isUserPrompt, pane.awaitedReportWake != nil { pane.wokenByReports = true }
            if event.isUserPrompt { pane.wokenByReports = false }
        }
        // As this Mac's host's turn of the agent does, which ends its wait for reports at a prompt.
        pane.changeTurn { $0.followHold(event, now: Date()) }
    }

    /// Rings the dots of an event the user does not see, after a hook, the registry or the agent's exit changed the
    /// pane's; the agent's host tells what needs a notice (``HostNoticeRelay``).
    func statusChanged(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        inbox.noteAgentStatusChanged()
        reportStatus(of: pane, from: before) {
            noteUnseen(of: pane, in: tab, of: project, from: before)
        }
    }

    /// Rings the rail's dot of the Scratch agent, as for an agent of a tab.
    func scratchStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) {
            if !takesEarlierNotice { scratch.noteUnseen(of: pane, from: before) }
        }
    }

    private func reportStatus(of pane: PaneModel, from before: AgentStatus, noteUnseen: () -> Void) {
        defer { hostNotices.paneChanged(pane) }
        let after = pane.displayStatus
        // Only the agent's own limit is news: a limit its workspaces brought it was told by each of them.
        let reachedLimit = pane.reachedLimit
        pane.reachedLimit = false
        // The answer to the user's prompt while the workspaces the agent created hold it is an event of its own.
        var answeredWhileHeld = false
        let own = pane.ownDisplayStatus
        let turnEnded = own == .done || own == .error || own.isLimit
        if pane.answersUserWhileHeld, turnEnded {
            pane.answersUserWhileHeld = false
            answeredWhileHeld = after.isBusy || (after.isLimit && !reachedLimit)
        }
        if pane.wokenByReports, turnEnded { pane.wokenByReports = false }
        guard before != after || answeredWhileHeld else { return }
        noteUnseen()
        scheduleSave()
    }

    // MARK: - Notifications

    /// True when the user can see `tab`: Drakkar in front, its window key, the tab shown.
    ///
    /// A project's tab shows one of its places: the store of a server's place is in no window's ``WindowModel/projects``,
    /// and this Mac's store is not in front while the tab shows a server's place.
    package func isVisible(_ tab: TabModel, in project: ProjectStore) -> Bool {
        let view = project.viewState
        guard isActive, let window = window(of: project), window.id == keyWindowID,
            window.selectedProject?.shownStore === project, view.mode == .workspaces, !view.isInboxOpen
        else { return false }
        return project.activeTabID == tab.id
    }

    /// Follows the status of the agent of an Inbox session; the row and the rail read its state themselves.
    func inboxSessionStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) {}
    }

    /// Tells the user that the agent of `pane` needs them, finished or failed, as its host told, unless they look at
    /// it: in its tab, Scratch or the Inbox.
    ///
    /// The category's settings say where: the window, a macOS banner while Drakkar is in the background, or
    /// only the history.
    ///
    /// - Returns: The notice; `nil` when none was posted, as the user sees the agent or it is a restored session's
    ///   old news.
    func notifyAgent(_ kind: AgentStateNotice.Kind, of pane: PaneModel) -> UUID? {
        guard let agent = runningAgent(pane.agentID) else { return nil }
        if let place = agent.place {
            return notify(kind, project: place.project, tab: place.tab, pane: place.pane)
        } else if inboxPanes.item(of: pane) != nil {
            return inboxPanes.notify(kind, pane: pane)
        }
        return notifyScratch(kind, pane: pane)
    }

    private func notify(
        _ kind: AgentStateNotice.Kind,
        project: ProjectStore,
        tab: TabModel,
        pane: PaneModel
    ) -> UUID? {
        guard !pane.isQuietAfterRestore, !isVisible(tab, in: project) else { return nil }
        notifiedPanes[tab.id.uuidString] = pane.id
        return post(
            kind,
            of: pane,
            place: project.noticeTitle(of: tab),
            from: project.noticeSource(of: tab, agent: pane.kind),
            in: noticeWindow(for: project)
        )
    }

    /// Tells the user that the Scratch agent needs them, finished or failed, unless they can see the window.
    private func notifyScratch(_ kind: AgentStateNotice.Kind, pane: PaneModel) -> UUID? {
        guard !pane.isQuietAfterRestore, !scratch.isVisible else { return nil }
        return post(kind, of: pane, place: ScratchStore.name, from: .scratch(agent: pane.kind), in: appNoticeWindow)
    }

    private func post(
        _ kind: AgentStateNotice.Kind,
        of pane: PaneModel,
        place: String,
        from source: NoticeSource,
        in window: NoticeWindow?
    ) -> UUID {
        let ask = kind == .needsYou ? pane.ask : nil
        let detail =
            switch kind {
            case .needsYou: ask?.line
            case .limit: pane.status.limitResetsAt.map { UsageText.resetPhrase($0, now: now()) }
            case .finished, .failed, .workspacesCreated: pane.statusDetail
            }
        let body = Self.notificationBody(kind, detail: detail)
        return noticeCenter.post(
            .agent(AgentStateNotice(kind: kind, place: place, body: body, ask: ask)),
            category: kind.category,
            from: source,
            in: window
        )
    }

    /// True when the user looks at a tab of `workspace`: Drakkar in front, its window key, the project
    /// shown in Workspaces, a tab of the workspace in front.
    package func isWatching(_ workspace: WorkspaceModel, in project: ProjectStore) -> Bool {
        guard let tab = project.activeTab, isVisible(tab, in: project) else { return false }
        return project.workspace(of: tab) === workspace
    }

    /// Tells the user that the agent of `parent` created child workspaces, unless they look at its tab.
    ///
    /// The category's settings say where it shows; Show opens the tab of the agent that asked. The main checkout holds several tabs, so another one of its tabs
    /// in front does not count as watching.
    ///
    /// - Parameters:
    ///   - names: The names the children got, in the order asked.
    ///   - parent: The workspace whose agent asked, or the main checkout.
    ///   - project: The project of `parent`.
    ///   - asker: The tab of the agent that asked; `nil` takes the last tab of `parent`.
    func notifyCreated(_ names: [String], parent: WorkspaceModel, in project: ProjectStore, asker: TabModel? = nil) {
        let asking = asker.flatMap { tab in project.tabs.contains { $0 === tab } ? tab : nil }
        guard !names.isEmpty, let tab = asking ?? project.tabState.tab(for: parent), !isVisible(tab, in: project) else {
            return
        }
        let body = Self.createdBody(names, by: tab.agentPane?.kind ?? .defaultAgent)
        let notice = AgentStateNotice(kind: .workspacesCreated, place: project.noticeTitle(of: tab), body: body)
        noticeCenter.post(
            .agent(notice),
            category: notice.kind.category,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project)
        )
    }

    /// `claude created 3 workspaces · login-form, token-refresh, api-auth`.
    static func createdBody(_ names: [String], by agent: AgentKind) -> String {
        let count = plural(names.count, "workspace")
        return "\(agent.name) created \(count) · " + names.joined(separator: ", ")
    }

    /// The second line of a notification.
    package static func notificationBody(_ kind: AgentStateNotice.Kind, detail: String?) -> String {
        switch kind {
        case .needsYou: detail ?? AgentAsk.waitingLine
        case .finished: "Finished"
        case .failed: "Failed" + (detail.flatMap(failureReason).map { " · \($0)" } ?? "")
        case .limit: "Usage limit" + (detail.map { " · \($0)" } ?? "")
        case .workspacesCreated: detail ?? ""
        }
    }

    /// The error class of a failed turn in words: `server_error` → `server error`; `nil` for `unknown`.
    package static func failureReason(_ error: String) -> String? {
        let words = error.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return words.isEmpty || words == "unknown" ? nil : words
    }

    /// Clears the notification, the notices and the unseen rings of what the user now sees.
    func visibilityChanged() {
        markVisibleSeen()
        for project in shownStores {
            guard let tab = project.activeTab, isVisible(tab, in: project) else { continue }
            noticeCenter.tabSeen(tab.id)
            let id = tab.id.uuidString
            Task { [services] in await services.notifier.clear(tabID: id) }
        }
        if scratch.isVisible {
            scratch.markSeen()
            forgetNotifications(ofTab: NoticeSource.scratchTab)
        }
    }

    /// Takes back the notification and the notices of a tab the user can no longer go to: it closed, or
    /// its agent was retired and has no row for a ring.
    func forgetNotifications(of tab: TabModel) {
        forgetNotifications(ofTab: tab.id)
    }

    private func forgetNotifications(ofTab tab: UUID) {
        noticeCenter.tabSeen(tab)
        let id = tab.uuidString
        Task { [services] in await services.notifier.clear(tabID: id) }
    }

    private func listenForNotifications() {
        let notifier = services.notifier
        tasks.append(
            Task { [weak self] in
                _ = await notifier.requestAuthorization()
                self?.refreshNotificationPermission()
                for await activation in notifier.activations {
                    self?.open(activation)
                }
            }
        )
        tasks.append(
            Task { [weak self] in
                for await count in await notifier.pendingCounts() {
                    self?.pendingNotifications = count
                }
            }
        )
    }

    /// Brings a tab forward, as after a click on its notification.
    ///
    /// A pane moved to another tab since it was notified is followed to the tab it is in now.
    package func showTab(id: String) {
        if id == NoticeSource.scratchTab.uuidString {
            scratch.show()
            return
        }
        if let paneID = notifiedPanes[id] {
            for project in projects {
                guard let tab = project.tabs.first(where: { $0.panes[paneID] != nil }) else { continue }
                select(project)
                project.viewState.closeInbox()
                project.tabState.activate(tab)
                tab.focusedPaneID = paneID
                return
            }
        }
        for project in projects {
            guard let tab = project.tabs.first(where: { $0.id.uuidString == id }) else { continue }
            select(project)
            project.viewState.closeInbox()
            project.tabState.activate(tab)
            return
        }
        // A tab of a project's place on a server: its tab shows that place.
        for place in placeStores {
            guard let tab = place.tabs.first(where: { $0.id.uuidString == id }) else { continue }
            let home = place.tabStore
            select(home)
            home.showPlace(place)
            place.viewState.closeInbox()
            place.tabState.activate(tab)
            return
        }
    }

    /// Re-reads which notifications are still in Notification Center, once Drakkar is in front.
    package func refreshNotifications() {
        Task { [services] in await services.notifier.refreshPending() }
        refreshNotificationPermission()
    }

    /// Re-reads whether macOS lets Drakkar show banners: the user may have changed it in System Settings.
    package func refreshNotificationPermission() {
        permissionReads += 1
        let read = permissionReads
        Task { [weak self, services] in
            let permission = await services.notifier.permission()
            // Re-check after await: a read started later has the newer answer.
            guard let self, read == self.permissionReads else { return }
            self.notificationPermission = permission
        }
    }

    // MARK: - Settings and fetch

    private func listenForSettings() {
        let store = services.settings
        tasks.append(
            Task { [weak self] in
                for await settings in await store.changes() {
                    guard let self else { return }
                    guard self.settingsEchoes.shouldApply(settings) else { continue }
                    let fetchChanged = settings.fetchIntervalMinutes != self.settings.fetchIntervalMinutes
                    let flowChanged = settings.defaultFlow != self.settings.defaultFlow
                    let proxyChanged = settings.agentProxy != self.settings.agentProxy
                    self.settings = settings
                    if proxyChanged { self.agentProxy?.settingChanged(settings.agentProxy) }
                    if fetchChanged { self.restartFetch() }
                    if flowChanged { self.flows.scheduleSync() }
                }
            }
        )
    }

    private func restartFetch() {
        fetchTask?.cancel()
        guard let interval = FetchScheduler.interval(from: settings) else { return }
        let reports = FetchScheduler(fetcher: services.fetcher).reports(every: interval) { [weak self] in
            await self?.repositoryRoots() ?? []
        }
        fetchTask = Task { [weak self] in
            for await report in reports {
                for store in self?.stores(at: report.repository) ?? [] {
                    await store.gitState.refresh(after: report.outcome)
                }
            }
        }
    }

    /// Fetches the repository of a window that just came to the front, so ↓ in the branch widget is current.
    ///
    /// Skipped when background fetch is off or the repository was fetched less than a minute ago.
    /// A failure is only logged, like in the interval fetch; a fetch that moved no ref reads only the
    /// copies no folder watch follows (``ProjectGitState/refresh(after:)``).
    ///
    /// - Returns: The task that fetches and refreshes; `nil` when no fetch starts.
    @discardableResult
    package func fetchOnActivation(of window: WindowModel) -> Task<Void, Never>? {
        guard FetchScheduler.interval(from: settings) != nil, let project = window.selectedProject else { return nil }
        let roots = ([project] + project.members).filter(\.repository.isGit).map(\.project.root)
        guard !roots.isEmpty else { return nil }
        let fetcher = services.fetcher
        return Task { [weak self] in
            for root in roots {
                let outcome: FetchOutcome
                do {
                    outcome = try await fetcher.fetch(root, unlessFetchedWithin: Self.activationFetchAge)
                } catch {
                    Self.log.error("Activation fetch failed", error: error)
                    continue
                }
                for store in self?.stores(at: root) ?? [] {
                    await store.gitState.refresh(after: outcome)
                }
            }
        }
    }

    private static let activationFetchAge = Duration.seconds(60)

    /// The repositories to fetch: of every store, members included, each once.
    private func repositoryRoots() -> [URL] {
        var seen = Set<String>()
        return allStores.filter { $0.repository.isGit }.map(\.project.root).filter {
            seen.insert(PathKey.normalized($0)).inserted
        }
    }

    // MARK: - Persistence

    /// Saves the windows and tabs a moment after the last change.
    func scheduleSave() {
        // Every change of the panes a window keeps comes here: a pane opened, moved or closed.
        placeAgents()
        guard !restoring else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    /// The state to save: Welcome projects, windows, tabs and panes, what is kept per project.
    package func snapshot() -> AppState {
        AppState(
            projects: knownProjects,
            groups: groups,
            windows: windows.map { window in
                WindowLayout(
                    frame: window.frame?.saved,
                    projects: window.projects.map { $0.layout() },
                    selectedProject: window.selectedProject?.project.root
                )
            },
            closedProjects: savedLayouts.values.sorted {
                $0.root.path(percentEncoded: false) < $1.root.path(percentEncoded: false)
            },
            panels: PanelSizes(
                sidebarWidth: sidebarWidth,
                filesPanelWidth: filesPanelWidth,
                askPanelWidth: askPanelWidth,
                gitLogHeight: gitLogHeight,
                gitTreeWidth: gitTreeWidth,
                gitTreeHidden: gitTreeHidden,
                gitDetailsWidth: gitDetailsWidth,
                gitCommitFilesShare: gitCommitFilesShare,
                pushCommitsWidth: pushCommitsWidth,
                sessionPromptsWidth: sessionPromptsWidth,
                dialogs: dialogSizes,
                scratchWindow: scratchWindowFrame
            ),
            scratch: scratch.saved,
            trashedProjects: trashedProjects
        )
    }

    /// What was saved about the project at `root`; empty for a project seen for the first time.
    ///
    /// A server's place reads what its server keeps: the settings the project's machines share, which come there by
    /// its replica, and the server's own, such as its setup; empty until the server first answers this run.
    func preferences(for root: URL) -> ProjectPreferences {
        let key = PathKey.normalized(root)
        let entries = serverPlace(at: key).map { placePreferences[$0.id] ?? [] } ?? preferences
        return entries.first { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: root)
    }

    /// Roots of the projects whose preferences name the flow `slug`.
    func projectRoots(namingFlow slug: String) -> [URL] {
        preferences.filter { $0.flow == slug }.map(\.root)
    }

    /// The flows the projects' checkouts name: this Mac's, then those on servers whose preferences the app read.
    func flowChoices() -> [FlowChoice] {
        let here = preferences.compactMap { entry in
            entry.flow.map { FlowChoice(root: entry.root, host: nil, flow: $0) }
        }
        let there = placePreferences.flatMap { host, entries in
            entries.compactMap { entry in entry.flow.map { FlowChoice(root: entry.root, host: host, flow: $0) } }
        }
        return here + there
    }

    /// The flow slugs Settings and project preferences name, whether or not a flow has them.
    func namedFlowSlugs() -> Set<String> {
        Set(preferences.compactMap(\.flow)).union([settings.defaultFlow])
    }

    /// Replaces what is kept about a project, for this and later launches; a server's place keeps it on its server.
    func remember(_ entry: ProjectPreferences) {
        let key = PathKey.normalized(entry.root)
        if let place = serverPlace(at: key) {
            rememberOnServer(entry, of: place)
            dropNotSetUpNotice(of: entry)
            return
        }
        let previous = preferences.last { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: entry.root)
        preferences.removeAll { PathKey.normalized($0.root) == key }
        if !entry.isEmpty { preferences.append(entry) }
        var kept = entry
        // The host finds the entry by the root it is kept under.
        kept.root = previous.root
        services.preferences?.keep(kept, previous: previous)
        dropNotSetUpNotice(of: entry)
    }

    /// Reads the workspaces of several repositories again after another client changed them.
    func reloadGroups() async {
        while true {
            let before = workspaceGroups
            let read = await groupRecords.load()
            // Re-check after await: a change made meanwhile went out after the read began.
            guard workspaceGroups == before else { continue }
            guard let read else {
                return Self.log.error("Reading the workspace groups again failed; they stay as they are")
            }
            workspaceGroups = read
            return
        }
    }

    /// Reads the projects' preferences again after another client changed them on the host.
    ///
    /// A change made here while they are read wins: they are read again after it. A read that fails leaves
    /// them as they are.
    private func reloadPreferences() async {
        guard let storage = services.preferences else { return }
        while true {
            let before = preferences
            let read = await storage.load()
            // Re-check after await: a change made meanwhile went out after the read began.
            guard preferences == before else { continue }
            guard let read else {
                return Self.log.error("Reading the projects' preferences again failed; they stay as they are")
            }
            guard read != before else { return }
            preferences = read
            // Another machine's shared settings, such as starred branches, show without a relaunch.
            for store in allStores { store.takeSavedPreferences() }
            return
        }
    }

    /// Follows the host's lists of workspaces: a workspace made or deleted past the app, as with `git worktree` in a
    /// terminal, shows as the host sees it.
    ///
    /// - Returns: A stream that ends once the following has started, or could not: a project that reads its list
    ///   before then misses what the host tells between the read and the start. It ends too once this Mac's host did
    ///   not connect at the first attempt: the windows open without the following, and its start, once it comes,
    ///   reads every list again.
    private func listenForWorkspaceLists() -> AsyncStream<Never> {
        let listChanges = HostWorkspaceLists(client: machines.thisMac.client).changes()
        let (started, start) = AsyncStream.makeStream(of: Never.self)
        tasks.append(
            Task { [weak self] in
                guard let self, await !self.machines.firstAttempt() else { return }
                self.listsMissedFollowing = true
                start.finish()
            }
        )
        tasks.append(
            Task { [weak self] in
                defer { start.finish() }
                var following = false
                for await project in listChanges {
                    start.finish()
                    guard let self else { return }
                    // The start of following tells nothing new: each project reads its list after it, as it opens.
                    // A gap after it, as when the host was out of reach, may hide any change.
                    defer { following = true }
                    if project == nil, !following, !self.listsMissedFollowing { continue }
                    let key = project.map(PathKey.normalized)
                    for store in self.allStores where key == nil || PathKey.normalized(store.project.root) == key {
                        store.watch.scheduleRefresh()
                    }
                }
            }
        )
        return started
    }

    /// Follows what other clients change on the host: backlogs, Review's notes and the projects' preferences.
    private func listenForStorageChanges() {
        let groupChanges = groupRecords.changes()
        tasks.append(
            Task { [weak self] in
                for await _ in groupChanges { await self?.reloadGroups() }
            }
        )
        if let changes = services.preferences?.changes() {
            tasks.append(
                Task { [weak self] in
                    for await _ in changes { await self?.reloadPreferences() }
                }
            )
        }
        if let changes = services.backlog?.changes() {
            tasks.append(
                Task { [weak self] in
                    for await root in changes {
                        guard let self else { return }
                        let backlogs = root.map { self.backlogs[$0].map { [$0] } ?? [] } ?? Array(self.backlogs.values)
                        for backlog in backlogs { await backlog.reload() }
                    }
                }
            )
        }
        if let changes = reviews?.notesChanges() {
            tasks.append(
                Task { [weak self] in
                    for await root in changes { await self?.reviews?.reloadNotes(ofProject: root) }
                }
            )
        }
    }

    func save() async {
        // Until the restore ends the windows hold only part of the saved state; the file still
        // has all of it.
        guard isReady else { return }
        let state = snapshot()
        let previous = stateWrite
        let write = Task { [services] in
            // The store may take writes out of order: an older state landing after this one would
            // undo what changed since, such as a tab opened just before quitting.
            await previous?.value
            do {
                try await services.appState.save(state)
            } catch {
                Self.log.error("Saving the app state failed", error: error)
            }
        }
        stateWrite = write
        await write.value
    }

    private func restore() async {
        let state: AppState?
        do {
            state = try await services.appState.load()
        } catch {
            Self.log.error("Reading the app state failed", error: error)
            state = nil
        }
        preferences = await services.preferences?.load() ?? []
        guard let state else {
            scratch.restore(nil)
            return
        }
        knownProjects = state.projects
        trashedProjects = state.trashedProjects
        groups = state.groups
        sidebarWidth = state.panels.sidebarWidth
        filesPanelWidth = state.panels.filesPanelWidth
        askPanelWidth = state.panels.askPanelWidth
        gitLogHeight = state.panels.gitLogHeight
        gitTreeWidth = state.panels.gitTreeWidth
        gitTreeHidden = state.panels.gitTreeHidden
        gitDetailsWidth = state.panels.gitDetailsWidth
        gitCommitFilesShare = state.panels.gitCommitFilesShare
        pushCommitsWidth = state.panels.pushCommitsWidth
        sessionPromptsWidth = state.panels.sessionPromptsWidth
        dialogSizes = state.panels.dialogs
        scratchWindowFrame = state.panels.scratchWindow
        workspaceGroups = await groupRecords.load() ?? []
        scratch.restore(state.scratch)
        // Tabs of a project removed from Welcome wait for Open folder only while its folder is
        // there; a listed project keeps them even then, its disk may just not be mounted yet.
        keepLayouts(await layoutsThatWait(state.closedProjects))
        guard settings.onStart == .reopen else {
            keepLayouts(of: state.windows)
            return
        }
        restoring = true
        defer { restoring = false }
        for (windowIndex, windowLayout) in state.windows.enumerated() {
            let window = makeWindow(frame: windowLayout.frame.map(WindowGeometry.init))
            for projectLayout in windowLayout.projects {
                // A project that lives only on a server opens once its server is known (``restoreServerTabs()``).
                if serverOnlyHost(ofProjectAt: projectLayout.root) != nil {
                    // Its tabs wait on Welcome until then: a save meanwhile keeps them.
                    keepLayouts([projectLayout])
                    serverTabsToRestore.append(
                        ServerTabToRestore(
                            window: window,
                            windowIndex: windowIndex,
                            frame: windowLayout.frame.map(WindowGeometry.init),
                            index: window.projects.count,
                            layout: projectLayout,
                            wasSelected: windowLayout.selectedProject.map(PathKey.normalized)
                                == PathKey.normalized(projectLayout.root)
                        )
                    )
                    continue
                }
                // A folder on a disk that is not mounted yet: its tabs wait on Welcome.
                guard await services.files.isFolder(projectLayout.root) == true else {
                    keepLayouts([projectLayout])
                    continue
                }
                let store = ProjectStore(project: Project(root: projectLayout.root), services: services, app: self)
                store.tabState.layoutToRestore = projectLayout
                store.places.pendingLayouts = projectLayout.places ?? []
                window.projects.append(store)
                await store.load()
                if store.tabState.layoutToRestore != nil { store.restore(projectLayout) }
            }
            window.selectedProjectID = windowLayout.selectedProject ?? window.projects.first?.id
            if window.projects.isEmpty { windows.removeAll { $0 === window } }
        }
        // The servers' caches may be read already: the tabs waiting for them open now.
        restoring = false
        restoreServerTabs()
    }
}

extension AppStore {
    /// The tabs of closed projects that wait for Open folder: a listed project's, and those whose folder is still
    /// there or whose machine cannot tell.
    private func layoutsThatWait(_ closed: [ProjectLayout]) async -> [ProjectLayout] {
        let listed = Set(knownProjects.map { PathKey.normalized($0.root) })
        var waiting: [ProjectLayout] = []
        for layout in closed {
            if listed.contains(PathKey.normalized(layout.root)) {
                waiting.append(layout)
            } else if await services.files.isFolder(layout.root) != false {
                waiting.append(layout)
            }
        }
        return waiting
    }
}

extension PaneModel {
    /// Updates status, session, title and what the agent asks from one of its events; `limitResetsAt` is when the
    /// usage limit that ends a turn starts over, `nil` when unknown; `home` is the home folder of the agent's
    /// machine, where paths it asks about start with `~`.
    func apply(_ event: AgentEvent, limitResetsAt: Date? = nil, home: URL?) {
        var ask: AgentAsk?
        if case .needsUser(_, let draft) = event.kind {
            ask = draft?.ask(root: PathKey.normalized(directory), home: home.map(PathKey.normalized) ?? "/")
        }
        let sessionBefore = sessionID
        changeTurn { $0.apply(event, ask: ask, limitResetsAt: limitResetsAt, now: Date()) }
        if event.subagentID != nil { return }
        switch event.kind {
        case .sessionStarted(let reason, _):
            if reason == .resume || reason == .compact { hasTranscript = true }
            // `/clear` and `/resume` go on in another conversation; a compaction or a fork in the same one.
            let otherConversation = [.startup, .clear, .resume].contains(reason)
            if otherConversation, sessionBefore != nil, sessionID != sessionBefore { forgetSessionName() }
        case .promptSubmitted(by: .user, _, let line):
            hasTranscript = true
            if firstPrompt == nil { firstPrompt = line }
        case .promptSubmitted: hasTranscript = true
        default: break
        }
        if let title = event.sessionTitle, !title.isEmpty { sessionTitle = title }
    }
}

/// What the window keeps while it follows one host's agents.
struct AgentFollowing {
    /// The connection of the window's client of the host.
    let own: String
    /// The restored agents that earlier notices left at work.
    var workingAcross: Set<String> = []
}

extension AgentNotice {
    /// The pane of the agent the notice is about, `nil` for an agent outside one.
    fileprivate var agentID: String? {
        switch self {
        case .event(let event): event.paneID
        case .usage(let agentID, _): agentID
        case .turn(let agentID, _, _): agentID
        }
    }
}

extension AppStore: TrashKeeperDelegate {
    func batchGone(_ batch: UUID) {
        noteBatchPurgedInBacklogs(batch)
        inbox.record(.batchPurged(batch))
        forgetRetiredTabs(of: batch)
    }

    /// Forgets the names the user gave the workspaces at `folders`: a workspace a typed name makes in one of them
    /// before the next listing would take the name.
    func foldersPurged(_ folders: [URL]) {
        let purged = Set(folders.map(PathKey.normalized))
        var seen: Set<ObjectIdentifier> = []
        for store in allStores + placeStores where seen.insert(ObjectIdentifier(store)).inserted {
            store.worktrees.forgetGoneNames(
                preferences(for: store.project.root).workspaceNames,
                keeping: Set(store.workspaces.map { PathKey.normalized($0.path) }),
                purged: purged
            )
        }
    }
}

extension AppStore: MoveCleanupDelegate, ReplicaRunnerDelegate, ConnectionsSyncDelegate {}
