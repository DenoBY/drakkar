import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The app's state: its areas, made and linked together.
///
/// The areas hold the app's state and logic, and views call them (``appWindows``, ``appSettings``, ``knownProjects``…);
/// the store starts and stops them in order, opens projects, and answers what an area asks of the app as a whole.
@Observable
package final class AppStore {
    /// The settings in force, their saves and the background fetch they time.
    package let appSettings: AppSettings
    /// What is kept about each project, this Mac's and its places' on servers.
    package let preferences: Preferences
    /// See ``AppSettings/settings``.
    package var settings: Settings { appSettings.settings }
    /// The projects Welcome lists, its groups and the tabs of the projects that are not open.
    package let knownProjects: KnownProjects
    /// The open projects and their windows, the key window and the windows the UI is asked to bring forward.
    package let appWindows: AppWindows
    /// The sizes the user dragged the panels and dialogs to.
    package let panels = AppPanels()
    /// Workspaces of folders of several repositories, the subagents' copies of them and the names creations hold.
    package let workspaceGroups: AppWorkspaceGroups
    /// Every notification: the windows' stacks, the history behind the bell, the missed count.
    package let noticeCenter: NoticeCenter
    /// The long work under way in the background, which the corner of every status bar shows.
    package let activities: ActivityCenter
    /// The corner's activities of the setups under way, and the machine of a project's activity.
    package let setupActivities: SetupActivities
    /// The flows, which project follows which, and the plugins built from them.
    package let flows: FlowsStore
    /// The agent of the Scratch window, outside every project.
    package let scratch: ScratchStore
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
    /// Brings the servers' copies of the connections to what this Mac allowed; `nil` without a source of them.
    package let connectionsSync: ConnectionsSyncRunner?
    /// The proxy each machine's agents start with, Settings › Proxy; `nil` without its services.
    package let agentProxy: AgentProxyStore?
    package let serverDevices: ServerDevicesRunner
    package let devices: DevicesStore
    /// Keeps the files every machine of a project shares the same on each.
    package let sharedFiles = SharedFilesRunner()
    /// The stores of the projects' places on servers and of the projects that live only there, and what follows the
    /// servers.
    package let serverPlaces: ServerPlaces
    /// The agents of servers' places, the Scratch's and the Inbox's on servers, and what the servers' hosts start
    /// themselves.
    package let serverAgents: ServerAgents
    /// This Mac's agents, Scratch's and the Inbox's: their starts, turns and usage, and their subagents.
    package let agentRuns: AgentRuns
    package let agentPrograms: AgentPrograms
    let agentModels: AgentModelsStore
    /// What the app tells the user of agents, terminals, setups, machines and workspace settings.
    package let appNotices: AppNotices
    /// The saved state: what is saved a moment after a change, and opened again at the launch.
    package let stateKeeper: AppStateKeeper

    @ObservationIgnored let services: StoreServices
    /// The hook server the agents report to, its launchers and tokens.
    package let hookListening: HookListening
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    /// This Mac's host keeping the Mac awake while its own agents and automation runs work.
    @ObservationIgnored package let thisMacAwake: ThisMacAwake
    package let screenAwake: ScreenAwake
    /// Deleted workspaces waiting in this Mac's trash, and those whose teardown failed.
    package let workspaceTrash: WorkspaceTrash
    /// Projects moved to the Trash or deleted on their server, and their purges.
    package let projectTrash: ProjectTrash
    /// The places taken from servers whose Undo still runs.
    package let placeRemovals: PlaceRemovals
    /// The window's part of the hosts' Deletes, and the tabs they retire.
    let deletes: HostDeletes
    /// Review of every open project, for an agent's `merge_workspace` while Review may be closed.
    ///
    /// The composition root sets it.
    @ObservationIgnored package weak var reviews: ReviewCenter?
    /// The backlogs of the project roots and the notices of what agents changed in them.
    package let backlogs: Backlogs
    /// The current time an agent's turn ends at, when the usage limit of an event starts over and when a project
    /// opens; tests move it on instead of waiting.
    @ObservationIgnored package var now: () -> Date = { Date() }

    private static let log = DrakkarLog(.app)

    /// Creates the store; nothing runs until ``start(launchDirectory:)``.
    ///
    /// - Parameters:
    ///   - services: The services the stores call.
    ///   - thisMac: This Mac's host, which only ``machines`` connects to.
    ///   - screenHold: Keeps this Mac's screen on; `nil` leaves ``screenAwake`` off.
    ///   - sinceLastInput: How long ago the user last touched a key or the mouse.
    ///   - nextInput: Returns once the user touches a key or the mouse, or its task is cancelled.
    ///   - commandShortcut: The shortcut a keymap gives a command a text names.
    package init(
        services: StoreServices,
        thisMac: LocalHost,
        screenHold: (any SleepHold)? = nil,
        sinceLastInput: @escaping @Sendable () -> Duration = { .zero },
        nextInput: @escaping @Sendable () async -> Void = {},
        commandShortcut: @escaping CommandShortcut
    ) {
        let parts = AppStoreParts(
            services: services,
            thisMac: thisMac,
            noticeCenter: NoticeCenter(sinceLastInput: sinceLastInput),
            commandShortcut: commandShortcut
        )
        let services = parts.services
        self.services = services
        machines = parts.machines
        activities = parts.activities
        setupActivities = parts.setupActivities
        thisMacAwake = parts.thisMacAwake
        screenAwake = ScreenAwake(hold: screenHold)
        noticeCenter = parts.noticeCenter
        flows = parts.flows
        scratch = parts.scratch
        automations = parts.automations
        connections = parts.connections
        inbox = parts.inbox
        inboxPanes = parts.inboxPanes
        connectionsSync = parts.connectionsSync
        knownProjects = parts.knownProjects
        appWindows = parts.appWindows
        agentProxy = parts.agentProxy
        serverDevices = parts.serverDevices
        devices = DevicesStore(host: HostDevices(client: machines.thisMac.client))
        appSettings = parts.appSettings
        agentPrograms = parts.agentPrograms
        agentModels = parts.agentModels
        hookListening = parts.hookListening
        preferences = parts.preferences
        workspaceTrash = parts.workspaceTrash
        backlogs = parts.backlogs
        projectTrash = parts.projectTrash
        placeRemovals = parts.placeRemovals
        workspaceGroups = parts.workspaceGroups
        let agentPlacements = AgentPlacements(client: machines.thisMac.client)
        let hostNotices = HostNoticeRelay(asks: PendingAsksStore(nextInput: nextInput))
        deletes = HostDeletes(
            machines: machines,
            agentPlacements: agentPlacements,
            workspaceTrash: workspaceTrash,
            workspaceGroups: workspaceGroups,
            appWindows: appWindows
        )
        serverPlaces = ServerPlaces(
            services: services,
            machines: machines,
            knownProjects: knownProjects,
            preferences: preferences,
            projectTrash: projectTrash,
            appSettings: appSettings,
            noticeCenter: noticeCenter,
            hostNotices: hostNotices,
            inbox: inbox,
            automations: automations,
            connections: connections,
            connectionsSync: connectionsSync,
            agentProxy: agentProxy,
            serverDevices: serverDevices,
            sharedFiles: sharedFiles,
            appWindows: appWindows
        )
        serverAgents = ServerAgents(
            services: services,
            machines: machines,
            appSettings: appSettings,
            preferences: preferences,
            scratch: scratch,
            inboxPanes: inboxPanes,
            agentPlacements: agentPlacements,
            serverPlaces: serverPlaces,
            appWindows: appWindows
        )
        agentRuns = AgentRuns(
            services: services,
            machines: machines,
            appSettings: appSettings,
            flows: flows,
            connections: connections,
            scratch: scratch,
            inbox: inbox,
            inboxPanes: inboxPanes,
            hookListening: hookListening,
            hostNotices: hostNotices,
            serverAgents: serverAgents,
            agentPlacements: agentPlacements,
            appWindows: appWindows
        )
        appNotices = AppNotices(
            services: services,
            noticeCenter: noticeCenter,
            preferences: preferences,
            scratch: scratch,
            inbox: inbox,
            inboxPanes: inboxPanes,
            hostNotices: hostNotices,
            agentRuns: agentRuns,
            appWindows: appWindows
        )
        stateKeeper = AppStateKeeper(
            services: services,
            machines: machines,
            appSettings: appSettings,
            preferences: preferences,
            knownProjects: knownProjects,
            projectTrash: projectTrash,
            panels: panels,
            workspaceGroups: workspaceGroups,
            scratch: scratch,
            serverPlaces: serverPlaces,
            appWindows: appWindows
        )
        connectAreas()
        connectNoticeCenter()
    }

    /// The stores of the servers' places of the open projects, the tab's own of a project that lives only on a server
    /// first.
    package var placeStores: [ProjectStore] {
        appWindows.projects.flatMap { project in (project.isServerPlace ? [project] : []) + project.places.stores }
    }

    /// The store of a server's place whose checkout is at the normalized `root`, with its server; `nil` for a root
    /// of this Mac's.
    func serverPlace(at root: String) -> (id: HostID, store: ProjectStore)? {
        // This Mac's projects come first: a server's place goes by its own spelling, which a folder here may share.
        guard !appWindows.allStores.contains(where: { PathKey.normalized($0.project.root) == root }) else { return nil }
        for place in placeStores {
            for store in [place] + place.members where PathKey.normalized(store.project.root) == root {
                if let (id, _) = store.services.server { return (id, store) }
            }
        }
        return nil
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
        tasks.append(serverPlaces.followPlaces())
        machines.start()
        await appSettings.load()
        settingsLoaded()
        followAwake()
        await hookListening.start()
        await flows.start()
        // The context of a starting session, the checks of the flows and the waits for the reports of workspaces are
        // this Mac's host's.
        await services.hookServer.provideMCPTools(DrakkarTools(app: self))
        await services.hookServer.provideAgentEnvironment(
            AgentEnvironmentProvider(
                paneSession: { [weak self] agentID in await self?.agentRuns.shellPaneSession(ofPane: agentID) },
                secrets: { [weak self] agentID in await self?.agentRuns.shellAgentEnvironment(ofPane: agentID) ?? [:] }
            )
        )
        listenForHooks()
        appNotices.hostNotices.start()
        tasks.append(hookListening.listenForOutages())
        tasks.append(hookListening.listenForUnexpandedHeaders())
        tasks.append(appSettings.listen())
        tasks += appNotices.listen()
        listenForStorageChanges()
        tasks.append(deletes.listen())
        // The projects open, and read their lists, once the host's word on them is followed.
        let lists = stateKeeper.listenForWorkspaceLists()
        tasks += lists.following
        for await _ in lists.started {}
        await stateKeeper.restore()
        let ranBeforeThereWasAChoice = !knownProjects.all.isEmpty
        if ranBeforeThereWasAChoice { await agentPrograms.keepDefaultMainAgent() }
        tasks.append(Task { [weak self] in await self?.agentPrograms.refresh(.start) })
        // Before the clients elsewhere hear of the open projects: what they begin there comes to this following.
        tasks.append(WindowApplies(client: machines.thisMac.client, app: self).start())
        tasks.append(stateKeeper.tellProjects(agents: agentPrograms))
        tasks.append(OpenTabsTelling(app: self).start())
        tasks += SetupsTelling(client: machines.thisMac.client, app: self).start()
        serverPlaces.syncAllPlaces()
        serverPlaces.replicas.start()
        if appWindows.windows.isEmpty, let launchDirectory, launchDirectory.path(percentEncoded: false) != "/" {
            await openFirstRepository(at: launchDirectory)
        }
        // The projects' flows are known once their preferences are restored.
        flows.scheduleSync()
        appSettings.restartFetch()
        agentRuns.tellWorkspaceWork()
        setupActivities.follow()
        workspaceTrash.trash.startSweeping { [weak self] in
            self?.appWindows.allStores.map { ($0.project.root, $0.watch.worktreeLayout?.root) } ?? []
        }
        // Teardowns that failed in earlier runs wait in the trash: unsolved problems from the start.
        tasks.append(Task { [weak self] in await self?.workspaceTrash.failedTeardowns() })
        projectTrash.schedulePurges()
        stateKeeper.isReady = true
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
        serverDevices.start()
        devices.start()
        serverPlaces.serverCalls.start()
        await automations.startProgram()
        await inbox.start()
    }

    /// Stops the app's background work in one turn of the main actor, first of what quitting stops.
    func stopBackgroundWork() {
        tasks.forEach { $0.cancel() }
        appSettings.stopFetch()
        stateKeeper.stopSaving()
        appNotices.hostNotices.stop()
        thisMacAwake.stop()
        workspaceTrash.trash.stop()
        // A project's purge goes on at the next launch: its record is saved.
        projectTrash.projectPurges.values.forEach { $0.cancel() }
        flows.stop()
        automations.stop()
        connections.stop()
        connectionsSync?.stop()
        agentProxy?.stop()
        serverDevices.stop()
        devices.stop()
        serverPlaces.serverCalls.stop()
        serverPlaces.replicas.stop()
        inbox.stop()
        inboxPanes.endAll()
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
        if let existing = appWindows.project(at: root) {
            knownProjects.noteOpened(root)
            if focus { appWindows.select(existing) }
            return existing
        }
        guard !projectTrash.refusesOpeningWhilePurged(root, noticeIn: window.map { .project($0.id) }) else {
            return nil
        }
        let store = ProjectStore(project: Project(root: root), services: services, app: self)
        let target = window ?? appWindows.windows.first ?? appWindows.makeWindow(frame: nil)
        target.projects.append(store)
        if !focus, target.selectedProjectID == nil { target.selectedProjectID = store.id }
        remember(store.project)
        // Taken before the load: a save while it runs, or closing the project, keeps it.
        let layout = knownProjects.takeSavedLayout(for: root)
        store.tabState.layoutToRestore = layout
        // Shown before the load, not after: a project the user picks while it loads stays in front.
        if focus { appWindows.select(store) }
        store.tabState.startOpening()
        await store.load()
        if let layout, store.tabState.layoutToRestore != nil { store.restore(layout) }
        store.tabState.finishOpening()
        if focus { visibilityChanged() }
        serverPlaces.syncPlaces(of: store)
        scheduleSave()
        // Its tabs are known now, and a point whose agent's tab is not among them can be taken again.
        inbox.noteAgentStatusChanged()
        return store
    }

    func remember(_ project: Project) {
        knownProjects.remember(project)
        projectTrash.forgetTrash(ofProjectAt: project.root, on: project.rootHost)
    }

    // MARK: - Agents

    /// Remembers the program the user chose for an agent and starts its panes that could not find one.
    package func useAgent(_ kind: AgentKind, at path: String) async {
        var updated = settings
        updated.agentPaths[kind] = path
        await appSettings.save(updated)
        await retryUnready(kind)
    }

    /// Looks for the agent's program again and starts its panes that could not start, after the user installed,
    /// updated or signed it in.
    package func retryUnready(_ kind: AgentKind) async {
        await services.adapters[kind]?.locator.forget()
        await agentPrograms.check(kind, .full)
        for project in appWindows.projects {
            for pane in project.tabs.flatMap(\.orderedPanes) where pane.kind == kind && pane.launch.unready != nil {
                project.panePrograms.restart(pane)
            }
        }
        for tab in scratch.tabs where tab.pane?.kind == kind && tab.pane?.launch.unready != nil { tab.retry() }
        inboxPanes.retryUnready(kind)
    }

    /// The panes of agents in no tab and no project: Scratch's and the Inbox's.
    var panesOutsideTabs: [PaneModel] {
        scratch.panes + inboxPanes.allPanes
    }

    func owner(of pane: PaneModel) -> (ProjectStore, TabModel)? {
        for project in appWindows.projects + placeStores {
            if let tab = project.tabs.first(where: { $0.panes[pane.id] === pane }) { return (project, tab) }
        }
        return nil
    }

    /// Where an agent runs: its project, tab and pane.
    struct AgentPlace {
        // swiftlint:disable:next whole_store_carried - carries the project an agent runs in
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    func place(ofAgent agentID: String) -> AgentPlace? {
        for project in appWindows.projects + placeStores {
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
        tasks.append(agentRuns.followAgents(of: services.thisMacId, client: machines.thisMac.client))
    }

    // MARK: - Notifications

    /// Clears the notification, the notices and the unseen rings of what the user now sees.
    func visibilityChanged() {
        appWindows.markVisibleSeen()
        for project in appWindows.shownStores {
            guard let tab = project.activeTab, appWindows.isVisible(tab, in: project) else { continue }
            noticeCenter.tabSeen(tab.id)
            let id = tab.id.uuidString
            Task { [services] in await services.notifier.clear(tabID: id) }
        }
        if let tab = scratch.activeTab, scratch.isVisible(tab) {
            tab.markSeen()
            appNotices.forgetNotifications(ofTab: tab.id)
        }
        // Observation does not tell of another desktop.
        appNotices.hostNotices.asks.look()
    }

    /// Brings a tab forward, as after a click on its notification.
    ///
    /// A pane moved to another tab since it was notified is followed to the tab it is in now.
    package func showTab(id: String) {
        if scratch.showTab(id: id) { return }
        if let paneID = appNotices.notifiedPanes[id] {
            for project in appWindows.projects {
                guard let tab = project.tabs.first(where: { $0.panes[paneID] != nil }) else { continue }
                appWindows.select(project)
                project.viewState.closeInbox()
                project.tabState.activate(tab)
                tab.focusedPaneID = paneID
                return
            }
        }
        for project in appWindows.projects {
            guard let tab = project.tabs.first(where: { $0.id.uuidString == id }) else { continue }
            appWindows.select(project)
            project.viewState.closeInbox()
            project.tabState.activate(tab)
            return
        }
        for place in placeStores {
            guard let tab = place.tabs.first(where: { $0.id.uuidString == id }) else { continue }
            let home = place.tabStore
            appWindows.select(home)
            home.showPlace(place)
            place.viewState.closeInbox()
            place.tabState.activate(tab)
            return
        }
    }

    // MARK: - Persistence

    /// Saves the windows and tabs a moment after the last change.
    func scheduleSave() {
        // Every change of the panes a window keeps comes here: a pane opened, moved or closed.
        agentRuns.placeAgents()
        stateKeeper.scheduleSave()
    }

    /// Follows what other clients change on the host: backlogs, Review's notes and the projects' preferences.
    private func listenForStorageChanges() {
        tasks.append(workspaceGroups.listen())
        if let following = preferences.listen() { tasks.append(following) }
        if let changes = services.backlog?.changes() {
            tasks.append(
                Task { [weak self] in
                    for await root in changes {
                        guard let self else { return }
                        await self.backlogs.reload(atRoot: root)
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
}

extension AppStore {
    private func connectAreas() {
        inbox.sessions = inboxPanes
        flows.app = self
        scratch.app = self
        automations.app = self
        connections.app = self
        connectionsSync?.delegate = knownProjects
        sharedFiles.app = self
        inbox.app = self
        inboxPanes.app = self
        serverPlaces.hostLogs.app = self
        serverPlaces.hostShells.app = self
        appNotices.hostNotices.app = self
        appNotices.hostNotices.asks.viewer = appNotices
        agentProxy?.delegate = hookListening
        serverPlaces.serverCalls.app = self
        workspaceTrash.trash.delegate = self
        workspaceTrash.delegate = self
        projectTrash.delegate = self
        placeRemovals.delegate = self
        deletes.delegate = self
        panels.delegate = self
        appWindows.delegate = self
        setupActivities.delegate = self
        backlogs.delegate = self
        preferences.delegate = self
        knownProjects.delegate = self
        hookListening.delegate = self
        serverPlaces.delegate = self
        serverPlaces.agentsDelegate = serverAgents
        serverAgents.delegate = self
        serverAgents.runs = agentRuns
        agentRuns.delegate = self
        appNotices.delegate = self
        stateKeeper.delegate = self
    }
}

/// The stores and areas the app makes first, from the services and this Mac's host alone: the rest take them.
private struct AppStoreParts {
    let services: StoreServices
    let machines: MachineStore
    let activities: ActivityCenter
    let setupActivities: SetupActivities
    let thisMacAwake: ThisMacAwake
    let noticeCenter: NoticeCenter
    let flows: FlowsStore
    let scratch: ScratchStore
    let automations: AutomationsStore
    let connections: ConnectionsStore
    let inbox: InboxStore
    let inboxPanes: InboxPanes
    let connectionsSync: ConnectionsSyncRunner?
    let knownProjects: KnownProjects
    let appWindows: AppWindows
    let agentProxy: AgentProxyStore?
    let serverDevices: ServerDevicesRunner
    let appSettings: AppSettings
    let agentPrograms: AgentPrograms
    let hookListening: HookListening
    let preferences: Preferences
    let workspaceTrash: WorkspaceTrash
    let backlogs: Backlogs
    let agentModels = AgentModelsStore()
    let projectTrash: ProjectTrash
    let placeRemovals: PlaceRemovals
    let workspaceGroups: AppWorkspaceGroups

    init(
        services: StoreServices,
        thisMac: LocalHost,
        noticeCenter: NoticeCenter,
        commandShortcut: @escaping CommandShortcut
    ) {
        var services = services
        services.thisMacId = thisMac.hostId
        self.services = services
        let machines = MachineStore(thisMac: thisMac)
        self.machines = machines
        let activities = ActivityCenter()
        self.activities = activities
        setupActivities = SetupActivities(activities: activities, machines: machines)
        thisMacAwake = ThisMacAwake(client: machines.thisMac.client)
        self.noticeCenter = noticeCenter
        flows = FlowsStore(
            store: services.flowStore,
            plugins: services.flowPlugins,
            definitions: services.adapters.agents
        )
        scratch = ScratchStore(services: services)
        automations = AutomationsStore(
            services: services.automations,
            agentModels: agentModels,
            watcher: services.fileWatcher,
            createFolder: services.createFolder
        )
        connections = ConnectionsStore(services: services.automations)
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
        let knownProjects = KnownProjects(
            services: services,
            noticeCenter: noticeCenter,
            connectionsSync: connectionsSync
        )
        self.knownProjects = knownProjects
        let appWindows = AppWindows(noticeCenter: noticeCenter, knownProjects: knownProjects)
        self.appWindows = appWindows
        agentProxy = services.agentProxy.map {
            AgentProxyStore(machines: machines, services: $0, watcher: services.fileWatcher)
        }
        serverDevices = ServerDevicesRunner(machines: machines)
        appSettings = AppSettings(
            storage: services.settings,
            fetcher: services.fetcher,
            commandShortcut: commandShortcut,
            noticeCenter: noticeCenter,
            flows: flows,
            agentProxy: agentProxy,
            appWindows: appWindows
        )
        agentPrograms = AgentPrograms(adapters: services.adapters, appSettings: appSettings)
        hookListening = HookListening(
            services: services,
            appSettings: appSettings,
            agentPrograms: agentPrograms,
            agentProxy: agentProxy,
            noticeCenter: noticeCenter,
            appWindows: appWindows
        )
        preferences = Preferences(
            storage: services.preferences,
            machines: machines,
            noticeCenter: noticeCenter,
            appSettings: appSettings,
            appWindows: appWindows,
            knownProjects: knownProjects
        )
        let workspaceTrash = WorkspaceTrash(
            services: services,
            client: machines.thisMac.client,
            activities: activities,
            noticeCenter: noticeCenter,
            appSettings: appSettings,
            appWindows: appWindows
        )
        self.workspaceTrash = workspaceTrash
        backlogs = Backlogs(
            storage: services.backlog,
            trash: workspaceTrash.trash,
            noticeCenter: noticeCenter,
            appWindows: appWindows
        )
        projectTrash = ProjectTrash(
            services: services,
            machines: machines,
            activities: activities,
            noticeCenter: noticeCenter,
            appSettings: appSettings,
            preferences: preferences,
            knownProjects: knownProjects,
            workspaceTrash: workspaceTrash,
            hookListening: hookListening,
            appWindows: appWindows,
            agentPrograms: agentPrograms
        )
        placeRemovals = PlaceRemovals(
            machines: machines,
            noticeCenter: noticeCenter,
            knownProjects: knownProjects,
            appWindows: appWindows
        )
        workspaceGroups = AppWorkspaceGroups(
            client: machines.thisMac.client,
            services: services,
            preferences: preferences,
            appWindows: appWindows
        )
    }
}

extension AppStore: TrashKeeperDelegate {
    func notePurge(_ result: PurgeResult) {
        workspaceTrash.notePurge(result)
    }

    func batchGone(_ batch: UUID) {
        backlogs.noteBatchPurged(batch)
        inbox.record(.batchPurged(batch))
        deletes.forgetRetiredTabs(of: batch)
    }

    /// Forgets the names the user gave the workspaces at `folders`: a workspace a typed name makes in one of them
    /// before the next listing would take the name.
    func foldersPurged(_ folders: [URL]) {
        let purged = Set(folders.map(PathKey.normalized))
        var seen: Set<ObjectIdentifier> = []
        for store in appWindows.allStores + placeStores where seen.insert(ObjectIdentifier(store)).inserted {
            store.worktrees.forgetGoneNames(
                preferences.preferences(for: store.project.root).workspaceNames,
                keeping: Set(store.workspaces.map { PathKey.normalized($0.path) }),
                purged: purged
            )
        }
    }
}

extension AppStore: AppPanelsDelegate, AppWindowsDelegate, ServerPlacesDelegate, AppStateKeeperDelegate {
    /// See ``AppStateKeeper/restoring``.
    var restoring: Bool { stateKeeper.restoring }

    func makeStore(of project: Project, services: StoreServices, home: ProjectStore?) -> ProjectStore {
        ProjectStore(project: project, services: services, app: self, home: home)
    }
}

extension AppStore: KnownProjectsDelegate {
    func syncPlaces(ofProjectAt root: URL) {
        if let open = appWindows.project(at: root) { serverPlaces.syncPlaces(of: open) }
    }

    func closeTab(ofProjectAt root: URL) {
        if let open = appWindows.project(at: root) { appWindows.closeProject(open) }
    }
}

extension AppStore: BacklogsDelegate, PreferencesDelegate {}

extension AppStore: WorkspaceTrashDelegate, ProjectTrashDelegate, PlaceRemovalsDelegate, HostDeletesDelegate {}

extension AppStore: HookListeningDelegate, AgentRunsDelegate, AppNoticesDelegate {}

extension AppStore: SetupActivitiesDelegate {
    var storesAndPlaces: [ProjectStore] { appWindows.allStores + placeStores }
}
