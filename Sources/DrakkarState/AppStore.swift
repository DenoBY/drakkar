import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation
import os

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
}

/// Root of the app state: settings, windows, open projects, and the agents' hook events.
@Observable
package final class AppStore {
    package internal(set) var settings = Settings() {
        didSet { noticeCenter.settings = settings.notifications }
    }
    @ObservationIgnored private var settingsEchoes = SettingsEchoes()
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
    /// Height the user dragged the Git log to, the same in every window; `nil` for the default.
    package internal(set) var gitLogHeight: Double?
    /// Width the user dragged the Git log's branches column to, the same in every window; `nil` for the default.
    package internal(set) var gitTreeWidth: Double?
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
    /// The flows, which project follows which, and the plugins built from them.
    package let flows: FlowsStore
    /// Runs the checks of the flows when the agents' hooks post them.
    @ObservationIgnored let flowChecks: FlowCheckRunner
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
    /// The machines and the clients of their hosts.
    package let machines: MachineStore
    /// Tells this Mac's host where the agent of each pane works.
    let agentPlacements: AgentPlacements
    /// The workspaces of several repositories this Mac's host keeps: ``workspaceGroups`` is what it last told.
    let groupRecords: HostWorkspaceGroups

    @ObservationIgnored let services: StoreServices
    @ObservationIgnored private var preferences: [ProjectPreferences] = []
    /// The launchers of new agents; Restart listening replaces them with ones for the new port.
    @ObservationIgnored var launcher: Task<AgentLaunchers?, Never>?
    /// The tokens of this launch's hook endpoints, Restart listening's new ones too.
    ///
    /// A process carrying one in `DRAKKAR_TOKEN` was started by an agent of this Drakkar. Never logged or shown.
    @ObservationIgnored var agentTokens: Set<String> = []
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
    @ObservationIgnored private var restoring = false
    /// Processes of agents whose panes Drakkar closed, while the registry still lists them.
    @ObservationIgnored private(set) var stoppedAgentPIDs: Set<Int32> = []
    @ObservationIgnored let sleepKeeper: SleepKeeper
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
    /// Replaces every agent's ``AgentTimings/wakeGrace`` when set, for tests and scenarios that need
    /// another pace; `nil` keeps each agent's own (``wakeGrace(of:)``).
    @ObservationIgnored package var agentWakeGrace: Duration?
    /// Replaces every agent's ``AgentTimings/promptGrace`` when set, for tests; `nil` keeps each agent's own.
    @ObservationIgnored var promptGrace: Duration?
    /// How often the background shells of an agent that waits for them are checked for servers.
    @ObservationIgnored var serverProbeInterval = Duration.seconds(3)
    /// How long after its first check a background shell may still turn out a server: servers bind within
    /// seconds, and a long check or a watcher is not checked for ever.
    @ObservationIgnored var serverBindWindow = Duration.seconds(60)
    /// How long a background shell listens on a port of its own, its processes quiet, before it counts as a
    /// server: a check that runs tests listens for a moment, such as for a test of servers, and still ends.
    @ObservationIgnored package var serverSettle = Duration.seconds(10)
    /// The share of one processor the processes of a listening background shell may use and still count as
    /// waiting for requests: a test run that serves on a port of its own works, a server idles.
    @ObservationIgnored package var serverBusyShare = 0.5
    /// The current instant that ``serverBindWindow`` and ``serverSettle`` go by; tests move it on instead of
    /// waiting.
    @ObservationIgnored var serverProbeNow: () -> ContinuousClock.Instant = { .now }
    /// How often the processes that keep agents' copies and external worktrees busy are checked for
    /// having exited (``ProjectStore/refreshBusy(workRead:)``).
    @ObservationIgnored var busyProcessCheckInterval = Duration.seconds(5)
    /// The agent panes whose background shells are being checked for servers.
    @ObservationIgnored var serverProbedPanes: Set<UUID> = []
    /// The current time for the deadlines of background tasks, the end of the usage limit and when a project
    /// opens; tests move it on instead of waiting.
    @ObservationIgnored var now: () -> Date = { Date() }
    /// The longest wait between checks of the deadlines of an agent's background tasks and of the end of its usage
    /// limit: the wall clock they go by can jump, such as after the Mac slept.
    @ObservationIgnored var taskDeadlineCheckInterval = Duration.seconds(60)
    /// The agent panes whose background tasks' deadlines are being watched.
    @ObservationIgnored var deadlineWatchedPanes: Set<UUID> = []
    /// The watch of the end of each agent pane's usage limit, by the pane's id: a newer limit's watch replaces the
    /// one before, which may sleep past the newer limit's end.
    @ObservationIgnored var limitWatches: [UUID: UUID] = [:]
    /// The last status-line update of any agent that told of subscription limits: the limits are the account's,
    /// and an agent without updates of its own, such as the Scratch one, goes by it.
    @ObservationIgnored var lastLimits: AgentUsage?
    /// The last report of each workspace an agent created whose work ended or paused, by its key in
    /// ``WorkspaceHolds``; in memory only.
    @ObservationIgnored var workspaceReports: [String: WorkspaceReportEntry] = [:]
    /// The workspaces an agent created whose work goes on, by their keys in ``WorkspaceHolds``.
    @ObservationIgnored var busyChildren: [String: BusyChild] = [:]
    /// The ends of turns waiting for reports of the workspaces their agent created, by the agent's pane.
    @ObservationIgnored var reportWaits: [UUID: ReportWait] = [:]

    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private static let saveDelay = Duration.seconds(1)

    /// Creates the store; nothing runs until ``start(launchDirectory:)``.
    ///
    /// - Parameters:
    ///   - services: The services the stores call.
    ///   - thisMac: This Mac's host, which only ``machines`` connects to.
    package init(services: StoreServices, thisMac: LocalHost) {
        var services = services
        services.thisMacId = thisMac.hostId
        self.services = services
        machines = MachineStore(thisMac: thisMac)
        agentPlacements = AgentPlacements(client: machines.thisMac.client)
        let groupLog = Logger(subsystem: "dev.drakkar", category: "storage")
        groupRecords = HostWorkspaceGroups(client: machines.thisMac.client) { method, error in
            groupLog.error("\(method, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        subagentActivity = SubagentActivity(copyNames: services.agents.subagentCopyNames)
        sleepKeeper = SleepKeeper(sleepGuard: services.sleepGuard)
        trash = TrashKeeper(services: services)
        flows = FlowsStore(
            store: services.flowStore,
            plugins: services.flowPlugins,
            imports: services.flowImports,
            dialect: services.adapters.defaultAgent.flowDialect,
            reservedNames: services.adapters.reservedFlowNames,
            loading: services.adapters.flowLoadCommands
        )
        flowChecks = FlowCheckRunner(git: services.git, commands: services.flowCommands)
        scratch = ScratchStore(services: services)
        automations = AutomationsStore(
            services: services.automations,
            watcher: services.fileWatcher,
            createFolder: services.createFolder
        )
        connections = ConnectionsStore(
            services: services.automations,
            adapters: services.adapters,
            environment: services.environment,
            watcher: services.fileWatcher
        )
        inbox = InboxStore(
            services: services.automations,
            watcher: services.fileWatcher,
            createFolder: services.createFolder
        )
        inboxPanes = InboxPanes(services: services.automations, adapters: services.adapters)
        inbox.sessions = inboxPanes
        flows.app = self
        flowChecks.app = self
        scratch.app = self
        automations.app = self
        connections.app = self
        inbox.app = self
        inboxPanes.app = self
        trash.onPurge = { [weak self] result in self?.notePurge(result) }
        trash.onBatchGone = { [weak self] batch in
            self?.noteBatchPurgedInBacklogs(batch)
            self?.inbox.record(.batchPurged(batch))
        }
        connectNoticeCenter()
    }

    /// How long the agent of `kind` whose last background subagent stopped, or whose end of turn was sent the
    /// reports of its workspaces, has to take them up before its turn counts as over.
    func wakeGrace(of kind: AgentKind) -> Duration {
        agentWakeGrace ?? services.adapters.timings(of: kind).wakeGrace
    }

    /// How long the agent of `kind` launched with its prompt may start after its session started before that
    /// prompt is submitted.
    func promptGrace(of kind: AgentKind) -> Duration {
        promptGrace ?? services.adapters.timings(of: kind).promptGrace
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
        machines.start()
        settings = await services.settings.load()
        settingsLoaded()
        launcher = Task { [weak self, services, flows] in
            let made = await Self.makeLauncher(services, flows: flows)
            if let made { self?.agentTokens.insert(made.token) }
            return made
        }
        await flows.start()
        await services.hookServer.provideSessionContext { [weak self] agentID, event in
            guard let moment = event.contextMoment else { return nil }
            var reason: SessionStartReason?
            if case .sessionStarted(let started, _) = event.kind { reason = started }
            return await self?.sessionStartContext(
                forAgent: agentID,
                agent: event.agent,
                event: moment,
                session: event.sessionID,
                reason: reason
            )
        }
        await services.hookServer.provideMCPTools(DrakkarTools(app: self))
        await services.hookServer.provideStatusLine { [weak self] _, status in
            await self?.statusLine(status) ?? ""
        }
        await services.hookServer.provideFlowChecks { [weak self] request in
            await self?.flowChecks.reply(to: request)
        }
        await services.hookServer.provideWorkspaceReports { [weak self] agentID in
            await self?.waitForReports(ofAgent: agentID)
        }
        listenForHooks()
        listenForHookOutages()
        listenForUnexpandedHeaders()
        listenForRegistry()
        listenForSettings()
        listenForNotifications()
        listenForStorageChanges()
        // The projects open, and read their lists, once the host's word on them is followed.
        for await _ in listenForWorkspaceLists() {}
        await restore()
        if windows.isEmpty, let launchDirectory, launchDirectory.path(percentEncoded: false) != "/" {
            await openFirstRepository(at: launchDirectory)
        }
        // The projects' flows are known once their preferences are restored.
        flows.scheduleSync()
        restartFetch()
        watchAgentsForSleep()
        watchWorkspaceHolds()
        trash.startSweeping { [weak self] in
            (self?.settings ?? Settings(), self?.allStores.map(\.project.root) ?? [])
        }
        // Teardowns that failed in earlier runs wait in the trash: unsolved problems from the start.
        tasks.append(Task { [weak self] in await self?.failedTeardowns() })
        isReady = true
        // Changes made while the windows were restored were not saved yet.
        scheduleSave()
        // After the windows and settings: a task an automation asked for opens in them.
        inboxPanes.removeLeftovers()
        // The connections first take their folders into their names and the automations follow: what was missed runs
        // after that, by the new names.
        await automations.start(startsProgram: false)
        await connections.start()
        await automations.startProgram()
        await inbox.start()
    }

    /// Stops background work and saves the state, the review notes and the backlogs, before the app quits.
    package func shutdown() async {
        tasks.forEach { $0.cancel() }
        fetchTask?.cancel()
        saveTask?.cancel()
        sleepKeeper.stop()
        trash.stop()
        flows.stop()
        automations.stop()
        connections.stop()
        inbox.stop()
        inboxPanes.endAll()
        await save()
        await services.preferences?.flush()
        await reviews?.saveNotes()
        await saveBacklogs()
        await services.sessions.saveIndex()
        await machines.stop()
    }

    /// Starts the hook server, or takes its endpoint, and writes the hook files and flow plugins for it.
    ///
    /// - Parameters:
    ///   - services: The hook server and where the hook files go.
    ///   - flows: Rebuilds the flow plugins for the endpoint.
    ///   - listeningAgain: Restart listening: a new port and a new token.
    /// - Returns: The launchers of new agents; `nil` when the server cannot listen or an agent's hook
    ///   settings cannot be written.
    static func makeLauncher(
        _ services: StoreServices,
        flows: FlowsStore,
        listeningAgain: Bool = false
    ) async -> AgentLaunchers? {
        do {
            let endpoint =
                listeningAgain ? try await services.hookServer.listenAgain() : try await services.hookServer.start()
            // Before the launchers are handed out: an agent started with them waits for this rebuild.
            await flows.useHookEndpoint(endpoint)
            var launchers: [AgentKind: any AgentLauncher] = [:]
            for adapter in services.adapters.all {
                launchers[adapter.kind] = try adapter.launcher(for: endpoint, environment: services.environment)
            }
            return AgentLaunchers(token: endpoint.token, byAgent: launchers)
        } catch {
            log.error(
                "Hook server failed to start: \(String(describing: type(of: error)), privacy: .public) \(String(describing: error), privacy: .private)"
            )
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
            Self.log.error("Launch folder check failed: \(String(describing: error), privacy: .private)")
            return
        }
        await open(directory)
    }

    /// Opens the folders a launch asked for, each as a project; the last one comes forward.
    ///
    /// They come from `open -a`, the Dock and later launches; what is not a folder is passed over.
    package func openRequested(_ folders: [URL]) async {
        for folder in folders where await folderExists(folder) {
            select(await open(folder))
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
    /// - Returns: The project's store.
    @discardableResult
    package func open(_ folder: URL, in window: WindowModel? = nil, focus: Bool = true) async -> ProjectStore {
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
        let store = ProjectStore(project: Project(root: root), services: services, app: self)
        let target = window ?? windows.first ?? makeWindow(frame: nil)
        target.projects.append(store)
        if focus || target.selectedProjectID == nil { target.selectedProjectID = store.id }
        if focus { target.isInboxOpen = false }
        remember(store.project)
        // Taken before the load: a save while it runs, or closing the project, keeps it.
        let layout = takeSavedLayout(for: root)
        store.layoutToRestore = layout
        store.startOpening()
        await store.load()
        if let layout, store.layoutToRestore != nil { store.restore(layout) }
        store.finishOpening()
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

    /// The window that holds `project`.
    package func window(of project: ProjectStore) -> WindowModel? {
        windows.first { $0.projects.contains { $0 === project } }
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

    /// Moves a project tab into `window` at `index` (dragging a tab between windows).
    package func move(_ project: ProjectStore, to window: WindowModel, at index: Int) {
        guard let source = self.window(of: project) else { return }
        source.projects.removeAll { $0 === project }
        let position = max(0, min(index, window.projects.count))
        window.projects.insert(project, at: position)
        window.selectedProjectID = project.id
        if source.projects.isEmpty {
            windows.removeAll { $0 === source }
        } else if source.selectedProjectID == project.id {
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

    private func makeWindow(frame: WindowGeometry?) -> WindowModel {
        let window = WindowModel(frame: frame)
        windows.append(window)
        return window
    }

    private func remember(_ project: Project) {
        var entry = project
        // The name and group the user gave it on Welcome outlive the open.
        if let known = knownProject(at: project.root) {
            entry.name = known.name
            entry.group = known.group
        }
        entry.lastOpened = now()
        knownProjects.removeAll { PathKey.normalized($0.root) == PathKey.normalized(project.root) }
        knownProjects.insert(entry, at: 0)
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
                project.restart(pane)
            }
        }
        if let pane = scratch.pane, pane.kind == kind, pane.agentMissing != nil { scratch.retry() }
        inboxPanes.retryMissing(kind)
    }

    /// Tabs with a working agent close without asking from now on ("Don't ask again" in Close ✻ name?).
    func stopAskingBeforeClosingTab() {
        var updated = settings
        updated.askBeforeClosingWorkingAgent = false
        Task { await saveSettings(updated) }
    }

    /// Stops asking before panes and tabs with a running program close.
    ///
    /// "Don't ask again" in Close the pane? and Close the tab?.
    func stopAskingBeforeClosingPane() {
        var updated = settings
        updated.askBeforeClosingRunningPane = false
        Task { await saveSettings(updated) }
    }

    /// Saves new settings; listeners, this store included, get them through the settings stream.
    package func saveSettings(_ updated: Settings) async {
        settings = updated
        settingsEchoes.saved(updated)
        do {
            try await services.settings.save(updated)
        } catch {
            Self.log.error("Saving settings failed: \(String(describing: error), privacy: .private)")
        }
    }

    func owner(of pane: PaneModel) -> (ProjectStore, TabModel)? {
        for project in projects {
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
        for project in projects {
            for tab in project.tabs {
                if let pane = tab.orderedPanes.first(where: { $0.agentID == agentID }) {
                    return AgentPlace(project: project, tab: tab, pane: pane)
                }
            }
        }
        return nil
    }

    /// Follows what this Mac's host tells of its agents: the events of their hooks and what their status lines
    /// report, and the last of each agent when the host's journal lost what came between.
    private func listenForHooks() {
        let notices = machines.thisMac.client.agentNotices(of: services.thisMacId)
        tasks.append(
            Task { [weak self] in
                for await delivery in notices {
                    switch delivery {
                    case .notice(.event(let event)): self?.handle(event)
                    case .notice(.usage(let agentID, let usage)): self?.noteUsage(usage, ofAgent: agentID)
                    case .snapshot(let records): self?.adoptAgentRecords(records)
                    case .trouble(let trouble): Self.hookLog.error("\(trouble, privacy: .private)")
                    }
                }
            }
        )
    }

    private static let hookLog = Logger(subsystem: "dev.drakkar", category: "hooks")

    /// Takes the status and usage the host last knew of each agent in a pane, for the notices its journal no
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
            guard let status = record.status, pane.status != status else { continue }
            let before = pane.displayStatus
            pane.status = status
            statusChanged(of: agent, from: before)
        }
    }

    /// Follows the status the agents write to their session registry, for what their events never tell.
    private func listenForRegistry() {
        let updates = services.sessions.liveSessionUpdates()
        tasks.append(
            Task { [weak self] in
                for await live in updates {
                    self?.adoptRegistry(live)
                }
            }
        )
    }

    /// Updates the agents in panes from the running agent processes; a session that two processes
    /// run says nothing about either.
    func adoptRegistry(_ live: [AgentPresence]) {
        let bySession = Dictionary(grouping: live, by: \.sessionID)
        // A pid gone from the registry can come back as another process.
        stoppedAgentPIDs.formIntersection(live.map(\.pid))
        for project in projects {
            for tab in project.tabs {
                for pane in tab.orderedPanes {
                    let place = AgentPlace(project: project, tab: tab, pane: pane)
                    adopt(bySession, in: RunningAgent(pane: pane, place: place))
                }
            }
        }
        for pane in panesOutsideTabs { adopt(bySession, in: RunningAgent(pane: pane, place: nil)) }
    }

    /// Updates `agent` from the running agent processes, by session.
    private func adopt(_ bySession: [String: [AgentPresence]], in agent: RunningAgent) {
        let pane = agent.pane
        guard let session = pane.sessionID, let entries = bySession[session], entries.count == 1 else { return }
        let before = pane.displayStatus
        // A starting pane may share its session with an agent outside Drakkar for a moment.
        if !pane.isStarting, pane.exit == nil { pane.processID = entries[0].pid }
        pane.adopt(entries[0])
        if pane.status == .idle, before.isBusy { settleIdle(of: pane) }
        statusChanged(of: agent, from: before)
    }

    /// Keeps the agent in `pane`, made idle by the registry, holding the agent that created its workspace for
    /// its ``wakeGrace(of:)``, unless an agent event comes first: the registry may tell of the end of a turn
    /// before the agent does.
    private func settleIdle(of pane: PaneModel) {
        let id = UUID()
        pane.idleSettle = id
        let grace = wakeGrace(of: pane.kind)
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard pane.idleSettle == id else { return }
            pane.idleSettle = nil
            // No end of turn came: the idle is what the agent was stopped at, which the Inbox waited to know.
            self?.inbox.noteAgentStatusChanged()
        }
    }

    /// Remembers the processes of agents whose panes closed: until they are gone, their registry
    /// entries do not count as the session running elsewhere.
    func agentsStopped(_ panes: [PaneModel]) {
        for pane in panes where pane.kind.isAgent && pane.exit == nil {
            if let pid = pane.processID { stoppedAgentPIDs.insert(pid) }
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
        let statusBefore = pane.status
        let wasInShell = pane.isInShell
        let sessionBefore = pane.sessionID
        // A hook that comes after the process ended, such as a permission request it never waited
        // for, must not cover "exited".
        if pane.exit == nil, pane.admit(event) { pane.apply(event, limitResetsAt: limitReset(of: pane)) }
        if event.subagentID == nil { followTurn(event, of: pane) }
        let outcome = before.isBusy ? endTurn(of: pane) : .goesOn
        if let sessionBefore, pane.sessionID != sessionBefore { followSession(of: pane, from: sessionBefore) }
        // A limit a workspace brought ends the turn as done would: only a failure drops the deferred Delete.
        if let place = agent.place { followInProject(event, of: place, turnFailed: outcome == .error) }
        followSubagentCopies(event)
        watchServerShells(of: pane)
        watchTaskDeadlines(of: pane)
        if wasInShell != pane.isInShell { scheduleSave() }
        statusChanged(of: agent, from: before)
        if pane.status == .waiting(agents: 0), statusBefore != pane.status { awaitWake(of: pane) }
        if pane.status.isLimit, statusBefore != pane.status { scheduleLimitReset(of: pane) }
        if event.startsSession, pane.startsWithPrompt { awaitPrompt(of: pane) }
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
    private func followInProject(_ event: AgentEvent, of place: AgentPlace, turnFailed: Bool) {
        let project = place.project
        // An agent's child that stopped working may be merged into its parent already.
        if case .turnEnded = event.kind { project.scheduleMergeChecks(after: [project.workspace(of: place.tab)]) }
        if event.subagentID == nil, event.endsTurn, !isVisible(place.tab, in: project) {
            place.pane.answeredSinceSeen = true
        }
        followDeferredDelete(event, of: place.pane, in: project, turnFailed: turnFailed)
    }

    /// Keeps what the reports of the workspaces the agent in `pane` created know of its turn, after its own
    /// `event`.
    private func followTurn(_ event: AgentEvent, of pane: PaneModel) {
        if event.endsSession || event.isUserPrompt {
            // Another turn: what failed or ran into the usage limit in the last one is not its news.
            pane.childFailedInTurn = false
            pane.childLimitInTurn = nil
            if event.isUserPrompt { pane.userPromptedAt = Date() }
            pane.answersUserWhileHeld = event.isUserPrompt && pane.holdingWorkspaces > 0
        }
        // Its turn goes on or another starts: the next end of turn waits again.
        if event.isPrompt {
            if !event.isUserPrompt, pane.awaitedReportWake != nil { pane.wokenByReports = true }
            if event.isUserPrompt { pane.wokenByReports = false }
            endReportWait(of: pane.id)
            // Woken with the reports it was sent, or given another prompt.
            pane.awaitedReportWake = nil
        }
        guard pane.exit == nil else { return }
        pane.reportWakeLapsed = false
        switch event.kind {
        // Its end of turn asks for the reports next, unless they are on their way already.
        case .turnEnded: pane.reportWakeOpen = pane.awaitedReportWake == nil
        // `/clear` ends the session but not the wait for the reports.
        case .promptSubmitted, .turnFailed, .limitReached, .sessionEnded:
            pane.reportWakeOpen = reportWaits[pane.id] != nil
        default: break
        }
    }

    /// Ends the start of an agent launched with its prompt when the prompt is not submitted within
    /// ``promptGrace(of:)`` of its session start, such as one stopped at a question in its terminal: it shows
    /// idle and holds the agent that created its workspace no more.
    private func awaitPrompt(of pane: PaneModel) {
        let agentID = pane.agentID
        let generation = pane.generation
        let grace = promptGrace(of: pane.kind)
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: grace)
            // Re-check after the wait: the prompt may have come, the pane relaunched or closed.
            guard let agent = runningAgent(agentID), agent.pane.generation == generation,
                agent.pane.startsWithPrompt
            else { return }
            let before = agent.pane.displayStatus
            agent.pane.isStarting = false
            agent.pane.startsWithPrompt = false
            statusChanged(of: agent, from: before)
        }
    }

    /// Deletes a workspace its own agent merged with `delete` once that agent's turn is over.
    ///
    /// The turn is over when it ended or failed with no background subagent or other task it waits for
    /// running, and after an ended turn once no workspace it created holds it; the user's new prompt or the end
    /// of the session first means the turn ended otherwise. The prompt that wakes the agent with a background
    /// task's result continues the turn. A turn that a failed child made an error (``endTurn(of:)``) drops the
    /// deletion instead.
    private func followDeferredDelete(
        _ event: AgentEvent,
        of pane: PaneModel,
        in project: ProjectStore,
        turnFailed: Bool
    ) {
        let agentID = pane.agentID
        guard event.subagentID == nil, let review = project.review, review.deferredDeletes[agentID] != nil
        else { return }
        switch event.kind {
        case .turnEnded where pane.subagents.hasWork, .turnFailed where pane.subagents.hasWork,
            .limitReached where pane.subagents.hasWork:
            // Deleting the workspace would end them: the last subagent's end ends the turn
            // (``awaitWake(of:)``), or the agent's next end of turn after it takes up their results.
            break
        case .turnEnded where pane.holdingWorkspaces > 0:
            // The agent waits for the workspaces it created: the last one's release ends the turn
            // (``watchWorkspaceHolds()``).
            break
        case .turnEnded, .turnFailed, .limitReached:
            endDeferredDelete(of: pane, in: project, turnFailed: turnFailed)
        case .promptSubmitted(by: .user, _), .sessionEnded:
            review.dropDeferredDelete(of: agentID)
        default:
            break
        }
    }

    /// Ends the turn of an agent whose last background subagent stopped, unless the agent takes up the
    /// result within its ``wakeGrace(of:)``: the agent is woken with a prompt of its own, and its next end of
    /// turn ends it instead, with the one "Finished" — or "Failed" when a workspace it created failed
    /// meanwhile (``endTurn(of:)``).
    func awaitWake(of pane: PaneModel) {
        let agentID = pane.agentID
        // Every later status of the pane's hooks has a later date: this wait is over then.
        let since = pane.hookStatusDate
        let grace = wakeGrace(of: pane.kind)
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: grace)
            // Re-check after the wait: the agent may work again, the tab may have closed.
            guard let agent = runningAgent(agentID), agent.pane.status == .waiting(agents: 0),
                agent.pane.hookStatusDate == since
            else { return }
            let before = agent.pane.displayStatus
            agent.pane.finishWaiting()
            let outcome = endTurn(of: agent.pane)
            statusChanged(of: agent, from: before)
            // While workspaces it created hold it, their release ends the turn.
            if let place = agent.place, agent.pane.holdingWorkspaces == 0 {
                endDeferredDelete(of: agent.pane, in: place.project, turnFailed: outcome == .error)
            }
        }
    }

    /// Notifies a status that needs it, and rings the dots of an event the user does not see, after a
    /// hook, the registry or the agent's exit changed the pane's.
    func statusChanged(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        inbox.noteAgentStatusChanged()
        reportStatus(of: pane, from: before) {
            noteUnseen(of: pane, in: tab, of: project, from: before)
        } notify: { kind in
            notify(kind, project: project, tab: tab, pane: pane)
        }
    }

    /// Notifies a status of the Scratch agent that needs it, and rings the rail's dot, as for an agent of a tab.
    func scratchStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) {
            scratch.noteUnseen(of: pane, from: before)
        } notify: { kind in
            notifyScratch(kind, pane: pane)
        }
    }

    private func reportStatus(
        of pane: PaneModel,
        from before: AgentStatus,
        noteUnseen: () -> Void,
        notify: (AgentStateNotice.Kind) -> Void
    ) {
        let after = pane.displayStatus
        // Only the agent's own limit is news: a limit its workspaces brought it was told by each of them.
        let reachedLimit = pane.reachedLimit
        pane.reachedLimit = false
        var answeredWhileHeld = false
        let own = pane.ownDisplayStatus
        let turnEnded = own == .done || own == .error || own.isLimit
        if pane.answersUserWhileHeld, turnEnded {
            pane.answersUserWhileHeld = false
            answeredWhileHeld = after.isBusy || (after.isLimit && !reachedLimit)
        }
        // Each workspace told of its own end: the answer to their reports is not news of its own.
        let answeredReports = pane.wokenByReports && turnEnded
        if answeredReports { pane.wokenByReports = false }
        guard before != after || answeredWhileHeld else { return }
        noteUnseen()
        if after == .needsYou {
            notify(.needsYou)
        } else if after == .done, before.isBusy, !answeredReports {
            notify(.finished)
        } else if after == .error {
            notify(.failed)
        } else if after.isLimit, reachedLimit {
            notify(.limit)
        } else if answeredWhileHeld {
            // The answer to the user's prompt, though the workspaces the agent created still hold it.
            notify(.finished)
        }
        scheduleSave()
    }

    // MARK: - Notifications

    /// True when the user can see `tab`: Drakkar in front, its window key, the tab shown.
    package func isVisible(_ tab: TabModel, in project: ProjectStore) -> Bool {
        guard isActive, let window = window(of: project), window.id == keyWindowID,
            window.selectedProject === project, project.mode == .workspaces, !project.isInboxOpen
        else { return false }
        return project.activeTabID == tab.id
    }

    /// Notifies a status of the agent of an Inbox session that needs it; the row and the rail read its state themselves.
    func inboxSessionStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) {
        } notify: { kind in
            inboxPanes.notify(kind, pane: pane)
        }
    }

    /// Tells the user that the agent of `tab` needs them, finished or failed, unless they look at its tab.
    ///
    /// The category's settings say where: the window, a macOS banner while Drakkar is in the background, or
    /// only the history.
    private func notify(
        _ kind: AgentStateNotice.Kind,
        project: ProjectStore,
        tab: TabModel,
        pane: PaneModel
    ) {
        guard !pane.isQuietAfterRestore, !isVisible(tab, in: project) else { return }
        notifiedPanes[tab.id.uuidString] = pane.id
        post(
            kind,
            of: pane,
            place: project.noticeTitle(of: tab),
            from: project.noticeSource(of: tab, agent: pane.kind),
            in: noticeWindow(for: project)
        )
    }

    /// Tells the user that the Scratch agent needs them, finished or failed, unless they can see the window.
    private func notifyScratch(_ kind: AgentStateNotice.Kind, pane: PaneModel) {
        guard !pane.isQuietAfterRestore, !scratch.isVisible else { return }
        post(kind, of: pane, place: ScratchStore.name, from: .scratch(agent: pane.kind), in: appNoticeWindow)
    }

    private func post(
        _ kind: AgentStateNotice.Kind,
        of pane: PaneModel,
        place: String,
        from source: NoticeSource,
        in window: NoticeWindow?
    ) {
        let ask = kind == .needsYou ? pane.ask : nil
        let detail =
            switch kind {
            case .needsYou: ask?.line
            case .limit: pane.status.limitResetsAt.map { StatusLineRenderer.resetPhrase($0, now: now()) }
            case .finished, .failed, .workspacesCreated: pane.statusDetail
            }
        let body = Self.notificationBody(kind, detail: detail)
        noticeCenter.post(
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
        guard !names.isEmpty, let tab = asking ?? project.tab(for: parent), !isVisible(tab, in: project) else {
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
        let count = names.count == 1 ? "1 workspace" : "\(names.count) workspaces"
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
        for project in projects {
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
                project.closeInbox()
                project.activate(tab)
                tab.focusedPaneID = paneID
                return
            }
        }
        for project in projects {
            guard let tab = project.tabs.first(where: { $0.id.uuidString == id }) else { continue }
            select(project)
            project.closeInbox()
            project.activate(tab)
            return
        }
    }

    /// Re-reads which notifications are still in Notification Center, once Drakkar is in front.
    package func refreshNotifications() {
        Task { [services] in await services.notifier.refreshPending() }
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
                    self.settings = settings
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
                    await store.refresh(after: report.outcome)
                }
            }
        }
    }

    /// Fetches the repository of a window that just came to the front, so ↓ in the branch widget is current.
    ///
    /// Skipped when background fetch is off or the repository was fetched less than a minute ago.
    /// A failure is only logged, like in the interval fetch; a fetch that moved no ref reads only the
    /// copies no folder watch follows (``ProjectStore/refresh(after:)``).
    ///
    /// - Returns: The task that fetches and refreshes; `nil` when no fetch starts.
    @discardableResult
    package func fetchOnActivation(of window: WindowModel) -> Task<Void, Never>? {
        guard FetchScheduler.interval(from: settings) != nil, let project = window.selectedProject else { return nil }
        // A folder of several fetches each of its repositories.
        let roots = ([project] + project.members).filter(\.repository.isGit).map(\.project.root)
        guard !roots.isEmpty else { return nil }
        let fetcher = services.fetcher
        return Task { [weak self] in
            for root in roots {
                let outcome: FetchOutcome
                do {
                    outcome = try await fetcher.fetch(root, unlessFetchedWithin: Self.activationFetchAge)
                } catch {
                    Self.log.error("Activation fetch failed: \(String(describing: error), privacy: .private)")
                    continue
                }
                for store in self?.stores(at: root) ?? [] {
                    await store.refresh(after: outcome)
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
                gitLogHeight: gitLogHeight,
                gitTreeWidth: gitTreeWidth,
                gitDetailsWidth: gitDetailsWidth,
                gitCommitFilesShare: gitCommitFilesShare,
                pushCommitsWidth: pushCommitsWidth,
                sessionPromptsWidth: sessionPromptsWidth,
                dialogs: dialogSizes,
                scratchWindow: scratchWindowFrame
            ),
            workspaceGroups: workspaceGroups,
            scratch: scratch.saved
        )
    }

    /// What was saved about the project at `root`; empty for a project seen for the first time.
    func preferences(for root: URL) -> ProjectPreferences {
        let key = PathKey.normalized(root)
        return preferences.first { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: root)
    }

    /// Roots of the projects whose preferences name the flow `slug`.
    func projectRoots(namingFlow slug: String) -> [URL] {
        preferences.filter { $0.flow == slug }.map(\.root)
    }

    /// The flow slugs Settings and project preferences name, whether or not a flow has them.
    func namedFlowSlugs() -> Set<String> {
        Set(preferences.compactMap(\.flow)).union([settings.defaultFlow])
    }

    /// Replaces what is kept about a project, for this and later launches.
    func remember(_ entry: ProjectPreferences) {
        let key = PathKey.normalized(entry.root)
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
    private func reloadGroups() async {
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
            preferences = read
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
                        store.scheduleRefresh()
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

    private func save() async {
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
                Self.log.error("Saving the app state failed: \(String(describing: error), privacy: .private)")
            }
        }
        stateWrite = write
        await write.value
    }

    private func restore() async {
        // The app's state first: on this Mac the preferences are in the same file, and their read would set a
        // broken file aside before the app hears of it.
        let state: AppState?
        do {
            state = try await services.appState.load()
        } catch {
            Self.log.error("Reading the app state failed: \(String(describing: error), privacy: .private)")
            state = nil
        }
        preferences = await services.preferences?.load() ?? []
        guard let state else {
            scratch.restore(nil)
            return
        }
        knownProjects = state.projects
        groups = state.groups
        sidebarWidth = state.panels.sidebarWidth
        gitLogHeight = state.panels.gitLogHeight
        gitTreeWidth = state.panels.gitTreeWidth
        gitDetailsWidth = state.panels.gitDetailsWidth
        gitCommitFilesShare = state.panels.gitCommitFilesShare
        pushCommitsWidth = state.panels.pushCommitsWidth
        sessionPromptsWidth = state.panels.sessionPromptsWidth
        dialogSizes = state.panels.dialogs
        scratchWindowFrame = state.panels.scratchWindow
        // The host keeps them; the app's own copy of the file is what is left when it cannot be asked.
        workspaceGroups = await groupRecords.load() ?? state.workspaceGroups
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
        for windowLayout in state.windows {
            let window = makeWindow(frame: windowLayout.frame.map(WindowGeometry.init))
            for projectLayout in windowLayout.projects {
                // A folder on a disk that is not mounted yet: its tabs wait on Welcome.
                guard await services.files.isFolder(projectLayout.root) == true else {
                    keepLayouts([projectLayout])
                    continue
                }
                let store = ProjectStore(project: Project(root: projectLayout.root), services: services, app: self)
                store.layoutToRestore = projectLayout
                window.projects.append(store)
                await store.load()
                if store.layoutToRestore != nil { store.restore(projectLayout) }
            }
            window.selectedProjectID = windowLayout.selectedProject ?? window.projects.first?.id
            if window.projects.isEmpty { windows.removeAll { $0 === window } }
        }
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
    /// The home folder, where paths an agent asks about start with `~`.
    private static let home = PathKey.normalized(FileManager.default.homeDirectoryForCurrentUser)

    /// Updates status, session, title and what the agent asks from one of its events; `limitResetsAt` is when the
    /// usage limit that ends a turn starts over, `nil` when unknown.
    func apply(_ event: AgentEvent, limitResetsAt: Date? = nil) {
        // An event says what the registry's idle only guessed.
        idleSettle = nil
        limitEnded = false
        // Idle between its session's start and its prompt, a workspace's agent would release the agent that
        // created the workspace for a moment, and that agent's wait for the report would end with nothing.
        if !event.startsSession || !startsWithPrompt {
            isStarting = false
            startsWithPrompt = false
        }
        var ask: AgentAsk?
        if case .needsUser(_, let draft) = event.kind {
            ask = draft?.ask(root: PathKey.normalized(directory), home: Self.home)
        }
        applyStatus(of: event, ask: ask, limitResetsAt: limitResetsAt)
        // What a subagent runs is not the agent's; its question set its own detail.
        if event.subagentID != nil { return }
        applyOwn(event)
        if let title = event.sessionTitle, !title.isEmpty { sessionTitle = title }
    }

    /// Takes the session, what the agent runs and how its turn ended from one of its own events.
    private func applyOwn(_ event: AgentEvent) {
        switch event.kind {
        case .sessionStarted(let reason, _):
            sessionID = event.sessionID
            if reason == .resume || reason == .compact { hasTranscript = true }
        case .sessionEnded(let reason) where reason.agentGoesOn:
            leftSession = event.sessionID
        case .promptSubmitted:
            hasTranscript = true
            sessionID = event.sessionID
        case .working(let activity?), .needsUser(let activity?, _):
            statusDetail = activity
        case .turnEnded(let message, _):
            statusDetail = nil
            lastTurnEnd = TurnEnd(message: message, failure: nil, date: Date())
        case .turnFailed(let error, let details, let message, _):
            statusDetail = error
            lastTurnEnd = TurnEnd(message: message, failure: details ?? error, date: Date())
        case .limitReached(let message, _):
            statusDetail = nil
            lastTurnEnd = TurnEnd(message: message, failure: nil, date: Date())
            reachedLimit = true
        default:
            break
        }
    }
}
