import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The engine of a host: it serves its clients' connections and answers their calls, the same in the app
/// for this Mac as in `drakkar-host` on a server.
///
/// - A connection starts with `host.initialize`; any other call before it is refused with `unauthorized`.
/// - A method the engine does not know gets JSON-RPC `methodNotFound`, which a client reads as a host of
///   another build.
/// - Calls run side by side. A read listens to `$/cancel`; a change that carries a `requestKey` runs once
///   for all its repeats (``ChangeMemory``) and runs to its end.
/// - A result that can outgrow an RPC frame goes on a stream the answer names (`StreamedAnswer`).
/// - The machine it runs on comes in through `HostPlatform`; a daemon of its own, on a server, through
///   `HostDaemonControl`.
package actor HostEngine {
    /// Who the host is in the handshake.
    package struct Identity: Sendable, Hashable {
        package var hostId: HostID
        /// The build the host runs: a Mac's client asks for its own build exactly.
        package var build: String

        package init(hostId: HostID, build: String) {
            self.hostId = hostId
            self.build = build
        }
    }

    package nonisolated let identity: Identity
    /// The engine's own background work, which ``stop()`` ends; a composition root adds what serves the engine alone.
    package nonisolated let background: TaskBag
    /// The stop under way, once ``stop()`` came: the engine takes no new connection or call.
    private var stopping: Task<Void, Never>?
    /// Whether ``stop()`` came.
    var isStopping: Bool { stopping != nil }
    /// The index of the agents' sessions, which the stop writes.
    private let sessionIndex: any SessionStore
    /// The run of this engine: it keeps no `requestKey` results from an earlier one.
    private let runId: UUID
    /// The home folder of the engine's user, without a trailing slash.
    let homeFolder: String
    let platform: any HostPlatform
    /// The daemon the engine runs in, `nil` inside the app.
    let daemon: (any HostDaemonControl)?
    private let configuration: FrameConnection.Configuration
    private var clients: [ObjectIdentifier: Client] = [:]
    private let services: [String: any CallService]
    private let changes = ChangeMemory()
    /// The journal of events clients subscribe to with `events.subscribe`.
    private var journal: EventJournal
    /// The agents the host runs, by kind.
    package nonisolated let adapters: HostAgentAdapters
    /// The agents of the machine as their hooks tell, for the `agents` topic.
    private var agents: HostAgents
    /// The workspace of each agent pane, as the clients placed it.
    nonisolated let places: AgentPlaces
    /// The projects' preferences: which flow each follows among them.
    let preferences: PreferencesStore
    /// The copy of the Mac's flows and the changes the agents asked for (``FlowsKeeper``).
    var flows: FlowsKeeper
    /// A title lowercased and folded to Latin, for the id of a line or set a flow tool adds (`FlowToolAnswers.fold`).
    nonisolated let flowFold: @Sendable (String) -> String
    /// Runs the checks of the flows' lines (`/flow`).
    nonisolated let flowChecks: FlowChecks
    /// The flows' plugins of the machine's agents and the projects linked to them (`HostEngine+FlowPlugins`).
    var flowPlugins: EngineFlowPlugins
    /// Reads the agents' hooks in the order their listener queued them.
    nonisolated let hookOrder = HookOrder()
    /// Gives the agents' copies the files of their workspaces.
    private nonisolated let agentCopies: AgentCopyFiller
    /// The projects' lists of workspaces, which the engine follows for the clients that listed them.
    nonisolated let lists: WorkspaceLists
    /// Where each agent may edit files.
    nonisolated let editScopes: EditScopes
    /// The workspaces of several repositories the machine keeps.
    nonisolated let groups: WorkspaceGroupStore
    /// The folders an agent writes in its normal work, writable from any workspace: the agents' own and the temporary.
    private nonisolated let alwaysWritable: [URL]
    /// The notes of moves that the agents of moved sessions read with their next prompt here.
    private nonisolated let moveNotes: MoveNotes
    /// The journal of notices for clients that were away (`notices.*`).
    let notices: NoticeBook
    /// Keeps the machine awake while its work goes on (`power.*`).
    let awake: AwakeKeeper
    /// The status the `machine` topic last told.
    var toldAwake: AwakeStatus?
    /// The turn of each agent pane of the machine (``AgentTurns``).
    var turns = AgentTurns()
    /// The waits and checks under way for the agents' turns.
    var turnWaits = AgentTurnWaits()
    /// The work of the workspaces the machine's agents created: what holds each agent, and their reports.
    var work = WorkspaceWork()
    var workWaits = WorkspaceWorkWaits()
    /// Checks and runs the Deletes the machine's agents ask for of their own workspaces.
    let deleter: WorkspaceDeleter
    /// The Deletes waiting for the end of their agents' turns, and what clients told of them.
    var deletes = EngineDeletes()
    /// The engine's checks of the agents' merged children (``mergedChildren(_:)``).
    var mergeChecks = EngineMergedChildren()
    /// Makes the workspaces of the machine's projects.
    let maker: DiskWorkspaceMaker
    /// The workspaces the agents create and the agents the engine starts in them (`HostEngine+WorkspaceCreate`).
    var childStarts: EngineChildStarts
    /// The setups, trials and saves of the agents' workspace settings tools (`HostEngine+SettingsTools`).
    var settingsRuns = EngineSettingsRuns()
    /// What clients' windows apply for their agents' tools, and the answers to their reports (`HostEngine+ToolApply`).
    var applies = EngineApplies()
    /// The merges whose askers no longer wait for them.
    nonisolated let mergeStops = MergeStops()
    /// The last runs of the projects' setup and teardown.
    let runLog: WorkspaceRunFile
    /// The projects' backlogs, which `backlog.*` and the agents' backlog tools change.
    let backlogFiles: ProjectFileStore<BacklogFile>
    /// How long the engine waits, and how often it checks, for the agents' turns.
    let turnTimings: AgentTurnTimings
    /// The wait of a Delete for the clients to retire the tabs of its folders, by default ``HostEngine/retireWait``.
    let retireWait: RetireWait
    /// The machine the engine serves (``Role``).
    let role: Role
    /// The files each agent starts with when `agent.run` launches it, from the daemon once its hooks listen.
    let launchFiles: AgentLaunchFileKeeper
    /// Tells which background shells of an agent serve, `nil` on a machine that cannot.
    let serverProbe: (any ServerProbe)?
    /// The machine's automations, which its agents' automation tools reach; `nil` for a host without them.
    let automationParts: AutomationRunnerParts?
    /// The families of the tools the engine answers for its agents (`HostEngine+Tools`).
    let tools: EngineTools
    /// The machine's connections, which its agents' connection tools reach; `nil` for a host without them.
    nonisolated let connections: (any ConnectionsBook)?
    /// What changes the machine's connections: the user's Mac's book (``Role/editsConnections``), `nil` elsewhere.
    nonisolated let connectionEdits: (any ConnectionsBookEdits)?
    /// The deleted connections whose Undo works (`HostEngine+ConnectionDeletes`).
    var connectionDeletes: EngineConnectionDeletes
    /// The values forms of Settings › Connections wrote before their save (`HostEngine+ConnectionBook`).
    var connectionStagings = EngineConnectionStagings()
    /// The last call of each connection as the clients were last told it.
    var toldConnectionCalls: [String: ConnectionCallRecord] = [:]
    /// The server's sign-ins as the clients were last told them, by connection.
    var toldSignIns: [String: ConnectionSignInState] = [:]
    /// The panes of the agents of Scratch this host launched, each with the folder it started in: no project, every
    /// connection this host keeps.
    var scratchAgents: [String: String] = [:]
    /// What the agents' session registry tells of their processes, each time it changes.
    let liveSessionUpdates: @Sendable () -> AsyncStream<[AgentPresence]>

    /// How long a daemon that gave way waits for its caller to hang up on the answer before it ends anyway.
    static let hangUpWait: Duration = .seconds(10)

    /// Creates the engine of a host; the app, the daemon and the background program make theirs with the factory of
    /// their ``Role``: `userMac`, `server`, `scheduler`.
    ///
    /// - Parameters:
    ///   - role: The machine it serves.
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The machine it runs on.
    ///   - storage: Where it keeps the backlogs, Review's notes and the projects' preferences, the index of the
    ///     sessions and the workspace run log.
    ///   - adapters: The agents it runs: whose hooks it reads, whose sessions it reads, whose files its workspaces
    ///     sync and whose copy folders git leaves out; their setups, where the host installs and signs them in for its
    ///     agents, are what `agentSetup.*` serves and `agent.run` launches.
    ///   - home: The user's home folder, for the agents' rules of where their copies live.
    ///   - gitAccess: The server's own way to its projects' remotes, which `gitAccess.*` serves; `nil` where git is
    ///     the user's own, as on a Mac.
    ///   - languageServers: Where the editors' language servers, which `lsp.*` runs, find their programs; `nil` for a
    ///     host that runs none, as in a test of something else.
    ///   - connections: The machine's connections, which its agents' connection tools reach: the user's Mac's own,
    ///     which `connectionBook.*` changes, or the copy of them a server keeps (``ServerConnectionsBook``); `nil` for a
    ///     host without them, as in a test of something else.
    ///   - connectionReplica: The copy of the Mac's connections a server keeps, which `connection.*` serves to the Mac's
    ///     sync and whose sign-ins the `connectionSignIns` topic tells; only a server's.
    ///   - automations: The machine's automations, which `automation.*` and `inbox.*` serve and the topics
    ///     `automations`, `runs`, `inbox` and `automationRequests` follow; `nil` for a host without them, as in a test
    ///     of something else.
    ///   - ask: What answers questions about the code of the machine's copies, which `ask.*` serves; `nil` for a host
    ///     without them, as in a test of something else.
    ///   - daemon: The daemon the engine runs in, `nil` inside the app.
    ///   - flowCommands: Runs the commands of the flows' checks in place of the platform's programs, such as a test's
    ///     script; `nil` runs them as the platform runs any program.
    ///   - flowPlugins: Where the engine builds its agents' flow plugins; `nil` builds none.
    ///   - flowFold: Folds a title for the id of a line or set a flow tool adds, as the Mac's flows name them: the
    ///     app's on this Mac. `nil` only lowercases it, as a server's build lacks the transliteration of full
    ///     Foundation, so the id of a title in another script may differ from the Mac's.
    ///   - keepAwake: The user's setting: keep the machine awake while its agents and automations work.
    ///   - awakeReleaseDelay: How long nothing has to work before the machine may sleep again.
    ///   - configuration: The timings of its connections.
    ///   - turnTimings: How long it waits, and how often it checks, for the turns of its agents.
    ///   - retireWait: How long a Delete waits for the clients to retire the tabs of its folders.
    ///   - connectionUndoWindow: How long the Undo of a deleted connection works.
    ///   - liveSessions: What the agents' session registry tells of their processes, each time it changes; `nil` for
    ///     the registry the default agent's adapter reads.
    ///   - listInventory: Reads the projects' lists of workspaces in place of the disk, such as a client's fake
    ///     repository in a test, whose projects ``layOut(_:as:)`` gives; `nil` reads the disk.
    ///   - deleteParts: What the engine's own Deletes remove with, check processes with and time their wait for the
    ///     clients with, in place of its own, such as a test's spies over the same disk.
    package init(
        role: Role = .userMac,
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        gitAccess: GitAccess? = nil,
        languageServers: LanguageServerSetup? = nil,
        connections: (any ConnectionsBook)? = nil,
        connectionReplica: ConnectionStore? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts? = nil,
        daemon: (any HostDaemonControl)? = nil,
        flowCommands: (any ProcessRunner)? = nil,
        flowPlugins: FlowPluginSetup? = nil,
        flowFold: (@Sendable (String) -> String)? = nil,
        keepAwake: Bool = false,
        awakeReleaseDelay: Duration = HostEngine.awakeReleaseDelay,
        configuration: FrameConnection.Configuration = FrameConnection.Configuration(),
        turnTimings: AgentTurnTimings = AgentTurnTimings(),
        retireWait: Duration = HostEngine.retireWait,
        connectionUndoWindow: Duration = RemovedConnection.undoWindow,
        liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil,
        listInventory: (any WorktreeInventory)? = nil,
        deleteParts: DeleteParts = DeleteParts()
    ) {
        self.identity = identity
        let background = TaskBag()
        self.background = background
        notices = NoticeBook(folder: role.keepsNotices ? storage.folder : nil, log: platform.log)
        awake = AwakeKeeper(hold: platform.sleepHold, enabled: keepAwake, releaseDelay: awakeReleaseDelay)
        let runId = UUID()
        self.runId = runId
        homeFolder = PathKey.plain(home)
        journal = EventJournal(hostId: identity.hostId, runId: runId, capacity: Self.journalCapacity)
        self.platform = platform
        self.daemon = daemon
        self.configuration = configuration
        self.turnTimings = turnTimings
        self.retireWait = RetireWait(duration: retireWait, after: deleteParts.afterRetireWait)
        automationParts = automations
        self.connections = connections
        assert(connectionReplica == nil || role == .server, "Only a server keeps a copy of the Mac's connections")
        assert(!role.editsConnections || connections == nil || connections?.edits != nil, "The Mac's book changes")
        connectionEdits = role.editsConnections ? connections?.edits : nil
        connectionDeletes = EngineConnectionDeletes(window: connectionUndoWindow)
        let replica = role == .server ? connectionReplica : nil
        self.role = role
        launchFiles = AgentLaunchFileKeeper(log: platform.log)
        self.adapters = adapters
        agents = HostAgents(adapters: adapters)
        let agents = adapters.registry
        serverProbe = platform.serverProbe
        let git = CLIGitClient(
            runner: platform.processes,
            trash: { try platform.trash($0) },
            log: platform.log,
            remoteEnvironment: { await gitAccess?.remoteEnvironment(in: $0) ?? [:] }
        )
        let files = DiskFiles(runner: platform.processes, trash: { try platform.trash($0) })
        let probes = Dictionary(adapters.all.map { ($0.kind, $0.copyProbe(on: platform)) }) { _, later in later }
        let preferences = PreferencesStore(
            backing: storage.preferences,
            replicas: ProjectFileStore(
                folder: storage.folder(named: PreferencesReplicaFile.folderName),
                log: platform.log
            ),
            folderName: platform.folderName(ofRealPath:)
        )
        self.preferences = preferences
        flows = FlowsKeeper(folder: role.keepsFlows ? storage.folder : nil, log: platform.log)
        self.flowFold = flowFold ?? { $0.lowercased() }
        flowChecks = FlowChecks(
            tree: { try await git.worktreeTree(in: $0) },
            commands: flowCommands ?? platform.processes,
            log: platform.log,
            snapshotLimit: FlowLine.snapshotLimit
        )
        self.flowPlugins = EngineFlowPlugins(
            builder: flowPlugins.map { FlowPluginBuilder(setup: $0, platform: platform) }
        )
        let places = AgentPlaces()
        self.places = places
        childStarts = .kept(in: role.keepsChildStarts ? storage.folder : nil, placing: places, log: platform.log)
        agentCopies = AgentCopyFiller(git: git, platform: platform, agents: agents, preferences: preferences)
        let inventory = DiskWorktreeInventory(
            git: git,
            agents: agents,
            probes: probes,
            home: home,
            creationDate: { platform.creationDate(ofPath: $0) },
            log: platform.log
        )
        let (listNews, toldNews) = AsyncStream.makeStream(of: WorkspaceLists.News.self)
        let (forgottenPanes, forgotten) = AsyncStream.makeStream(of: String.self)
        let lists = WorkspaceLists(
            inventory: listInventory ?? inventory,
            git: git,
            watcher: platform.watcher,
            agents: agents,
            log: platform.log
        ) { toldNews.yield($0) }
        self.lists = lists
        let groups = WorkspaceGroupStore(backing: storage.groups)
        self.groups = groups
        let (creationNews, toldCreation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let scopes = EditScopes(lists: lists, groups: groups, preferences: preferences) { toldCreation.yield() }
        editScopes = scopes
        alwaysWritable = adapters.all.flatMap(\.alwaysWritable) + EditScopeCheck.temporaryFolders
        let serverRuns = LanguageServerRuns()
        let indexes = languageServers.map { setup in
            LanguageServerIndexes(
                cacheFolder: setup.cacheFolder,
                servers: serverRuns,
                stopGrace: setup.stopGrace,
                log: platform.log
            )
        }
        let maker = DiskWorkspaceMaker(
            platform: platform,
            agents: agents,
            teardowns: TrashTeardownLedger(folder: storage.folder, log: platform.log),
            languageServerIndexes: indexes,
            worktreesChanged: { await lists.readAgain($0) }
        )
        self.maker = maker
        let moves = MoveFolders(
            root: storage.folder(named: MoveFolders.folderName)
                ?? FileManager.default.temporaryDirectory.appending(
                    path: "drakkar-moves-\(UUID().uuidString.lowercased())",
                    directoryHint: .isDirectory
                )
        )
        moveNotes = moves.notes
        let moveGates = MoveGates()
        let sessions = adapters.defaultAgent.sessions(
            on: AgentSessionsMachine(
                platform: platform,
                index: storage.folder.map { SessionIndexFile.inside($0, build: identity.build) },
                byWorkspaceID: role.indexesSessionsByWorkspace,
                moves: moves,
                gates: moveGates
            )
        )
        let mover = WorkspaceMover(
            maker: maker,
            platform: platform,
            folders: moves,
            sessions: sessions.mover,
            gates: moveGates,
            home: PathKey.plain(home)
        )
        let sessionStore = sessions.store
        sessionIndex = sessionStore
        liveSessionUpdates = liveSessions ?? { sessionStore.liveSessionUpdates() }
        let (toldTurns, turnTold) = AsyncStream.makeStream(of: ToldTurnFact.self)
        let (toldWork, workTold) = AsyncStream.makeStream(of: ToldWork.self)
        let workSource = WorkspaceWorkSource()
        let engineLink = EngineLink()
        let runLog = WorkspaceRunFile(folder: storage.folder, log: platform.log)
        self.runLog = runLog
        let backlogFiles = ProjectFileStore<BacklogFile>(
            folder: storage.folder(named: BacklogFile.folderName),
            log: platform.log
        )
        self.backlogFiles = backlogFiles
        tools = EngineTools(
            backlog: BacklogTools(
                preferences: preferences,
                lists: lists,
                groups: groups,
                git: git,
                files: backlogFiles,
                link: engineLink
            ),
            automations: AutomationTools(parts: automations, machine: role.machine, link: engineLink),
            link: engineLink
        )
        let workspaceSettings = WorkspaceSettingsDisk(log: platform.log, git: git)
        let agentFiles = AgentFilesSync(platform: platform, agents: agents)
        let processes = MachineProcesses(table: platform.processTable, probes: probes)
        let remover = deleteParts.remover ?? maker
        // The engine's own maker runs a purge's teardowns as parts of its job, which a stop reaches.
        let erase: EngineTrash.Purge? =
            deleteParts.remover == nil
            ? { @Sendable records, teardown, runs in await maker.purge(records, teardown: teardown, runs) } : nil
        deleter = WorkspaceDeleter(
            git: git,
            inventory: inventory,
            occupancy: deleteParts.occupancy ?? processes,
            leftBehind: deleteParts.leftBehind ?? processes,
            remover: remover,
            agentFiles: agentFiles,
            settings: workspaceSettings,
            agents: agents,
            trash: EngineTrash(remover: remover, purge: erase) { purge in
                await (try? engineLink.engine())?.trashPurged(purge)
            },
            ownFolders: maker,
            log: platform.log
        )
        let placeKeeper = PlaceKeeper(git: git, platform: platform, home: home, folder: storage.folder) {
            // A Mac's git reaches origin the user's way, asking nothing of a terminal it has not got.
            await gitAccess?.remoteEnvironment(in: nil) ?? ["GIT_TERMINAL_PROMPT": "0"]
        }
        background.run { await placeKeeper.sweepLeftDrafts() }
        let projectPlaces = ProjectPlaces(
            layout: { [lists, scopes] in await lists.layout(of: $0) ?? scopes.folderLayout(of: $0) },
            worktrees: { [git] in (try? await git.worktrees(in: $0))?.map(\.path) ?? [] },
            groups: { [groups] root in
                let key = PathKey.normalized(root)
                return await groups.load().filter { PathKey.normalized($0.root) == key }
                    .flatMap { [$0.folder] + $0.members.map(\.worktree) }
            }
        )
        var services: [any CallService] = [
            GitService(git: git, languageServerIndexes: indexes),
            FilesService(
                files: files,
                watcher: platform.watcher,
                watches: Watches(),
                sha256: platform.sha256,
                places: projectPlaces
            ),
            SearchService(files: files, places: projectPlaces),
            TerminalService(terminals: platform.terminals, attachments: Attachments(), places: places),
            AgentService(
                terminals: platform.terminals,
                places: places,
                forgotten: forgotten,
                turns: turnTold,
                work: workTold,
                link: engineLink
            ),
            ReviewService(
                rollbacker: BlockRollbacker(git: git, files: files),
                notes: ReviewNotesService(
                    files: ProjectFileStore(
                        folder: storage.folder(named: ReviewNotesFile.folderName),
                        log: platform.log
                    )
                )
            ),
            BacklogService(files: backlogFiles),
            PreferencesService(store: preferences) { [engineLink] in
                await (try? engineLink.engine())?.countWorkNow()
            },
            SessionsService(
                sessions: sessions.store,
                projects: sessions.projects,
                watches: Watches(),
                watcher: platform.watcher,
                mover: sessions.mover
            ),
            WorkspaceService(
                settings: workspaceSettings,
                groups: groups,
                maker: maker,
                agentFiles: agentFiles,
                runLog: runLog,
                inventory: inventory,
                lists: lists,
                scopes: scopes,
                processes: processes,
                work: workSource,
                link: engineLink,
                background: background
            ),
            MoveService(mover: mover, sessions: sessions.mover),
            HostCheckService(platform: platform, started: Date()),
            PlaceService(keeper: placeKeeper),
        ]
        let setups = Dictionary(
            uniqueKeysWithValues: adapters.all.compactMap { adapter in
                adapter.setup.map { (adapter.kind, $0.service()) }
            }
        )
        if !setups.isEmpty {
            services += AgentSetupCall.groups.map { AgentSetupGroup(group: $0, setups: setups) }
        }
        if let gitAccess { services.append(GitAccessService(access: gitAccess)) }
        services += Self.connectionServices(
            for: role,
            book: connections,
            replica: replica,
            processes: platform.processes,
            link: engineLink
        )
        if let automations {
            let trashed = TrashedFiles(places: automations.places, log: automations.log)
            services.append(
                AutomationService(parts: automations, trashed: trashed, follower: platform.follower, watches: Watches())
            )
            services.append(InboxService(parts: automations, trashed: trashed))
        }
        services += Self.askServices(ask, storage: storage, log: platform.log)
        if let languageServers, let indexes {
            services.append(
                LanguageServerService(
                    setup: languageServers,
                    processes: platform.processes,
                    runs: serverRuns,
                    indexes: indexes,
                    places: projectPlaces
                )
            )
        }
        self.services = Dictionary(uniqueKeysWithValues: services.map { ($0.group, $0) })
        if let automations, let watcher = platform.watcher { followAutomationFiles(automations, watcher: watcher) }
        followConnectionCalls(watcher: platform.watcher)
        followConnectionsFile(watcher: platform.watcher)
        followSignIns(of: replica, watcher: platform.watcher)
        removeLeftConnectionValues()
        background.follow { [weak self] in
            for await news in listNews {
                await self?.publish(news)
            }
        }
        background.follow { [weak self] in
            // Sessions of Inbox items an earlier daemon started and nobody forgot: their files go after a day.
            self?.removeLeftAutomationSessionFiles()
            for await agentID in forgottenPanes {
                self?.queueForget(agent: agentID)
                self?.removeAutomationSessionFiles(ofAgent: agentID)
                await self?.forgetStartedAgent(agentID)
            }
        }
        background.follow { [weak self] in
            for await told in toldTurns {
                guard let self else {
                    told.queued()
                    continue
                }
                queueTold(told)
            }
        }
        followWork(told: toldWork, creations: creationNews)
        workSource.follow { [weak self] project in await self?.workStatus(ofProject: project) ?? [] }
        engineLink.follow { [weak self] in self }
    }

    deinit {
        turnWaits.registry?.cancel()
    }

    /// The service of `ask.*` with `parts`, none without them.
    private static func askServices(_ parts: AskParts?, storage: HostStorage, log: DrakkarLog) -> [any CallService] {
        guard let parts else { return [] }
        return [
            AskService(
                parts: parts,
                folders: AskFolders(in: storage.folder),
                conversations: ProjectFileStore(
                    folder: storage.folder(named: AskConversationsFile.folderName),
                    log: log
                ),
                runs: AskRuns(stopLimit: parts.stopGrace + parts.killWait)
            )
        ]
    }

    /// Queues a fact a client told about a pane's turn after every hook queued before it (``takeTold(_:)``), and lets
    /// the client's call answer.
    nonisolated func queueTold(_ told: ToldTurnFact) {
        _ = hookOrder.enqueue { await self.takeTold(told) }
        told.queued()
    }

    /// Queues a fact the engine's own wait or check found about the turn of the pane `agentID` after every hook queued
    /// before it: a hook read first may make it no longer hold.
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String) {
        _ = hookOrder.enqueue { await self.take(fact, of: agentID, origin: nil) }
    }

    /// Queues what a client played straight into its own store in place of an agent's hooks, as a test or a
    /// scenario's stand-in for an agent does, after every hook queued before it: the pane's turn and the machine's work
    /// take an event and the engine keeps a status line's usage, as for a hook it read, and tells neither: the client
    /// has them already.
    ///
    /// The notice an event brings is told, as for a hook.
    package nonisolated func queuePlayed(_ notice: AgentNotice) {
        _ = hookOrder.enqueue { await self.takePlayed(notice) }
    }

    /// Waits until every hook, fact and played notice queued before is taken, such as for a client that plays the
    /// registry after them.
    package nonisolated func waitForQueued() async {
        await hookOrder.enqueue {}.value(or: ())
    }

    private func takePlayed(_ notice: AgentNotice) {
        switch notice {
        case .event(let event):
            followWork(of: event)
            // The client has the event, not its notice.
            notify(of: event, from: followTurn(of: event))
        case .usage(let agentID, let usage): turns.noteUsage(usage, of: agentID)
        case .turn: break
        }
    }

    /// Queues the end of the start of an agent whose prompt did not come, after every hook queued before it.
    ///
    /// - Parameters:
    ///   - agentID: The agent's pane.
    ///   - launch: Which start of its program waited for the prompt.
    nonisolated func queuePromptLapse(of agentID: String, launch: Int) {
        _ = hookOrder.enqueue { await self.lapsePrompt(of: agentID, launch: launch) }
    }

    /// Events the journal keeps for a client that comes back: one that missed more gets a snapshot.
    static let journalCapacity = 4096

    /// How long nothing has to work before the machine may sleep again: the gaps between an agent's turns.
    package static let awakeReleaseDelay = Duration.seconds(30)

    /// The folders the list of `project` follows, by their real paths, and how deep.
    func followedFolders(of project: URL) async -> [String: WatchDepth] {
        await lists.followedFolders(of: project)
    }

    /// How many connections the engine serves: one ends when either side closes it.
    package var connectionCount: Int { clients.count }

    /// How many streams stay open after their answer, such as watches of folders, on every connection.
    var liveStreamCount: Int { clients.values.reduce(0) { $0 + $1.live.count } }

    /// Serves a connection over `transport` until it ends.
    ///
    /// - Parameter transport: A fresh transport from a client.
    package func accept(_ transport: any HostTransport) async {
        await accept(transport, configuration: configuration)
    }

    private func accept(_ transport: any HostTransport, configuration: FrameConnection.Configuration) async {
        guard stopping == nil else {
            await transport.close()
            return
        }
        let connection = FrameConnection(transport: transport, role: .host, configuration: configuration)
        let key = ObjectIdentifier(connection)
        clients[key] = Client(connection: connection)
        await connection.start()
        // The connection's own: they end with it, and the engine's stop closes it.
        Task { [weak self] in
            for await stream in connection.laggingStreams {
                await self?.lagged(stream, from: key)
            }
        }
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(Incoming.read(message), from: key)
            }
            await self?.ended(key)
        }
    }

    /// Opens a connection in memory, framed as over ssh: the app reaches this Mac's own host so.
    ///
    /// In memory the connection has no heartbeat: it cannot drop silently, and PINGs would only wake
    /// the Mac.
    ///
    /// - Returns: The client's end.
    package func connectInMemory() async -> any HostTransport {
        let (client, host) = InMemoryTransport.pair()
        var configuration = configuration
        configuration.pingInterval = nil
        await accept(host, configuration: configuration)
        return client
    }

    // MARK: - Calls

    private func received(_ incoming: Incoming, from key: ObjectIdentifier) async {
        guard let connection = clients[key]?.connection else { return }
        let envelope: RPCEnvelope
        switch incoming.envelope {
        case .success(let read): envelope = read
        case .failure(let error):
            send(RPCFailure(id: nil, error: error), on: connection)
            return
        }
        switch envelope {
        case .request(let id, let method):
            answer(id, method, incoming, from: key)
        case .notification(let method) where method == RPCNotificationMethod.cancel.name:
            guard let cancel = try? RPCCoding.decode(RPCNotification<CancelParams>.self, from: incoming.message) else {
                return
            }
            clients[key]?.running[cancel.params.id]?.cancel()
        case .notification:
            // A newer client's other notifications are additive.
            break
        case .success, .failure:
            // The host calls no client: a client that answers one disagrees with it about the protocol.
            platform.log.error("A client sent a response, but the host makes no calls; closing its connection.")
            await connection.close()
        }
    }

    private func answer(_ id: RequestID, _ method: String, _ incoming: Incoming, from key: ObjectIdentifier) {
        let message = incoming.message
        guard var client = clients[key] else { return }
        guard stopping == nil else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.stopping))), on: client.connection)
            return
        }
        if method == RPCMethod.initialize.name {
            do {
                let params = try RPCCoding.decode(RPCRequest<InitializeParams>.self, from: message).params
                client.info = params.client
                client.origin = params.connection.uuidString
            } catch {
                send(RPCFailure(id: id, error: error), on: client.connection)
                return
            }
            client.isIntroduced = true
            clients[key] = client
            reply(id, handshake(), on: client.connection)
            return
        }
        guard client.isIntroduced else {
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)), on: client.connection)
            return
        }
        switch method {
        case RPCMethod.handover.name:
            stop(id, message, on: client.connection) { (daemon, params: HandoverParams) async throws(HostError) in
                try await daemon.handOver(to: params.build)
            }
            return
        case RPCMethod.shutdown.name:
            stop(id, message, on: client.connection) { (daemon, params: HostShutdownParams) async throws(HostError) in
                try await daemon.shutDown(endingSessions: params.endingSessions)
            }
            return
        default:
            break
        }
        if answersUploaded(id, method, incoming, from: key) { return }
        dispatch(id, method, incoming, of: client, from: key)
    }

    /// Answers a call of a group the engine keeps itself, and runs the call of a service otherwise.
    private func dispatch(
        _ id: RequestID,
        _ method: String,
        _ incoming: Incoming,
        of client: Client,
        from key: ObjectIdentifier
    ) {
        if method == RPCMethod.agentReport.name {
            answerReport(id, incoming.message, on: client.connection)
            return
        }
        if answersDeleteWord(id, method, incoming.message, of: client.origin, on: client.connection) { return }
        switch method.prefix(while: { $0 != "." }) {
        case "events": answerEvents(id, method, incoming.message, from: key)
        case "notices": answerNotices(id, method, incoming.message, on: client.connection)
        case "power": answerPower(id, method, incoming.message, on: client.connection)
        case "flows": answerFlows(id, method, incoming.message, on: client.connection)
        default: run(id, method, incoming, of: client, from: key)
        }
    }

    /// Runs a call of a service: a change once for all its repeats, a read until `$/cancel`.
    private func run(
        _ id: RequestID,
        _ method: String,
        _ incoming: Incoming,
        of client: Client,
        from key: ObjectIdentifier
    ) {
        guard let service = services[String(method.prefix { $0 != "." })] else {
            send(
                RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)),
                on: client.connection
            )
            return
        }
        let requestKey: UUID?
        switch incoming.fields {
        case .success(let fields): requestKey = fields.requestKey
        case .failure(let error):
            send(RPCFailure(id: id, error: error), on: client.connection)
            return
        }
        noteScriptRun(method, incoming.message)
        let call = HostCall(
            method: method,
            message: incoming.message,
            connection: client.connection,
            origin: client.origin
        )
        let log = platform.log
        let changes = changes
        guard let requestKey else {
            clients[key]?.running[id] = Task {
                self.conclude(id, await Self.run(call, on: service, log: log), of: call, from: key)
            }
            return
        }
        // A change runs to its end, the engine's stop waits for it: a repeat of it on another connection may be waiting
        // for its outcome.
        background.run {
            let outcome = await changes.outcome(of: requestKey) { await Self.run(call, on: service, log: log) }
            await self.conclude(id, outcome, of: call, from: key)
        }
    }

    /// Delivers the outcome of `call` and tells the subscribers of what it changed.
    private func conclude(_ id: RequestID, _ outcome: CallOutcome, of call: HostCall, from key: ObjectIdentifier) {
        deliver(outcome, to: id, from: key)
        for notice in call.notices.posted {
            publish(.changed(notice.topic, kind: call.method, origin: notice.origin), key: notice.key)
        }
    }

    /// Answers a request whose params did not fit a frame once the whole of it came on the client's stream.
    ///
    /// - Returns: False for a request that came whole.
    private func answersUploaded(_ id: RequestID, _ method: String, _ incoming: Incoming, from key: ObjectIdentifier)
        -> Bool
    {
        guard case .success(let fields) = incoming.fields, let upload = fields.paramsUpload,
            let connection = clients[key]?.connection
        else { return false }
        Task {
            let call = HostCall(method: method, message: incoming.message, connection: connection, origin: "")
            // The connection ended first: nobody is left to answer.
            guard let whole = try? await call.upload(upload) else { return }
            self.answer(id, method, await Incoming.read(whole), from: key)
        }
        return true
    }

    private static func run(_ call: HostCall, on service: any CallService, log: DrakkarLog) async -> CallOutcome {
        do {
            switch try await service.answer(call) {
            case .value(let value):
                return .value(value)
            case .streamed(let value):
                return .streamed(Array(try RPCCoding.encoder.encode(value)))
            case .live(let run):
                return .live(run)
            }
        } catch let error as HostError {
            return .failure(RPCErrorObject(error))
        } catch let error as RPCErrorObject {
            return .failure(error)
        } catch is CancellationError {
            return .failure(RPCErrorObject(.cancelled))
        } catch {
            log.error("\(call.method) failed: \(type(of: error))")
            return .failure(RPCErrorObject(.internal))
        }
    }

    private func deliver(_ outcome: CallOutcome, to id: RequestID, from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        client.running[id] = nil
        let connection = client.connection
        switch outcome {
        case .value(let value):
            clients[key] = client
            reply(id, value, on: connection)
        case .failure(let error):
            clients[key] = client
            send(RPCFailure(id: id, error: error), on: connection)
        case .streamed(let bytes):
            let stream = client.nextStream
            client.nextStream += 1
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
            Task {
                for chunk in StreamedAnswer.chunks(of: bytes, on: stream) {
                    // The connection ended: nobody is left to read the rest.
                    guard (try? await connection.write(chunk)) != nil else { return }
                }
            }
        case .live(let run):
            let stream = client.nextStream
            client.nextStream += 1
            let live = LiveStream(id: stream, connection: connection)
            client.liveStreams[stream] = live
            client.live[stream] = Task {
                await run(live)
                self.stopped(stream, from: key)
            }
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
        }
    }

    /// Tells a live stream that the connection dropped its queue, as it does a terminal's that fell behind.
    private func lagged(_ stream: UInt32, from key: ObjectIdentifier) {
        clients[key]?.liveStreams[stream]?.lag()
    }

    private func stopped(_ stream: UInt32, from key: ObjectIdentifier) {
        clients[key]?.live[stream] = nil
        clients[key]?.liveStreams[stream] = nil
    }

    // MARK: - Events

    private func answerEvents(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.eventsSubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsSubscribeParams>.self, from: message).params
                client.topics.formUnion(params.topics)
                clients[key] = client
                if case .tail(let events) = journal.replay(since: params.since, topics: params.topics) {
                    let tail = EventsSubscribeResult(
                        hostId: identity.hostId,
                        head: journal.head,
                        snapshots: nil,
                        events: events,
                        runId: runId
                    )
                    // A tail longer than an RPC frame goes as the snapshots, as after a gap in the journal: the client
                    // then reads the topics' state anew.
                    if let json = try? RPCCoding.encode(RPCSuccess(id: id, result: tail)) {
                        try? client.connection.sendRPC(json)
                        return
                    }
                }
                let snapshots = params.topics.map { TopicSnapshot(topic: $0, payload: snapshot(of: $0)) }
                let result = EventsSubscribeResult(
                    hostId: identity.hostId,
                    head: journal.head,
                    snapshots: snapshots,
                    events: [],
                    runId: runId
                )
                reply(id, result, on: client.connection)
            case RPCMethod.eventsUnsubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsUnsubscribeParams>.self, from: message).params
                client.topics.subtract(params.topics)
                clients[key] = client
                reply(id, Empty(), on: client.connection)
            default:
                throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
        } catch {
            send(RPCFailure(id: id, error: error), on: client.connection)
        }
    }

    // MARK: - Agents

    /// Queues a request of an agent on this machine to its host's hook listener, at once as the listener read it
    /// whole: a hook or a status line is read, and its news told to the subscribers of `agents`, after every request
    /// queued before it (``HookOrder``); a copy into an agent's copy (``fillAgentCopy(_:)``), a wait for reports and the
    /// check of a flow line (``flowCheckAnswer(_:)``) wait on none.
    ///
    /// - Parameters:
    ///   - request: The request, its token checked.
    ///   - copyDeadline: How long a copy into an agent's copy may take before the answer is 202 and the copy stops.
    /// - Returns: The answer to the agent: 400 for a body that is not the route's; for a copy 200 once it is
    ///   filled, 404 when the engine did nothing for it, so its hook links the agent's files itself; for a flow check
    ///   the agent's JSON output, empty once the line's budget passed; for `/env` 404, as only the Mac's hook server
    ///   gives the shim's secrets.
    package nonisolated func queueHook(_ request: HookRequest, copyDeadline: Duration = AgentCopyPost.deadline)
        -> HookOrder.Pending<HookAnswer>
    {
        switch request.route {
        case .copy:
            return .now { await self.copy(request, within: copyDeadline) }
        case .reports:
            return .now { await self.reportsAnswer(to: request) }
        case .flow:
            return .now { await self.flowCheckAnswer(request) }
        case .mcp:
            return .now { await self.mcpAnswer(request) }
        case .env:
            return .now { .notFound }
        case .hook, .statusLine:
            let read = queueRead(request)
            return .now { await read.value(or: HookReceipt(answer: .empty)).answer }
        }
    }

    /// Queues a request as ``queueHook(_:copyDeadline:)`` does and waits for its answer.
    package func receiveHook(_ request: HookRequest, copyDeadline: Duration = AgentCopyPost.deadline) async
        -> HookAnswer
    {
        await queueHook(request, copyDeadline: copyDeadline).value(or: .empty)
    }

    /// Queues a hook or a status line for a hook server that answers it itself, such as this Mac's: it is read after
    /// every request queued before it.
    ///
    /// - Returns: What reading it gave: its answer, the events it told and what a reply may hold.
    package nonisolated func queueRead(_ request: HookRequest) -> HookOrder.Pending<HookReceipt> {
        let receivedAt = turnTimings.now()
        let read = hookOrder.enqueue { await self.readInOrder(request, receivedAt: receivedAt) }
        // The answer to an edit waits for nothing queued after it.
        return .now { await self.answer(read.value(or: HookReceipt(answer: .empty)), to: request) }
    }

    /// Queues forgetting the session `session` after every request queued before (``forgetAgentSession(_:)``).
    package nonisolated func queueForget(session: String) {
        _ = hookOrder.enqueue { await self.forgetAgentSession(session) }
    }

    /// Queues forgetting the agent of the pane `agentID`, which closed, after every request queued before
    /// (``agentGone(_:)``): it no longer keeps the machine awake.
    nonisolated func queueForget(agent agentID: String) {
        _ = hookOrder.enqueue { await self.agentGone(agentID) }
    }

    /// Fills the agent's copy `request` names within `deadline` (``HookWaits/copy(_:within:fill:)``).
    private nonisolated func copy(_ request: HookRequest, within deadline: Duration) async -> HookAnswer {
        let status = await HookWaits.copy(request.body, within: deadline) { await self.fillAgentCopy($0) }
        return HookAnswer(status: status.code, body: [])
    }

    /// Gives an agent's copy the synced and copied files of the workspace it was made from.
    ///
    /// The agent's `worktree-create` hook just made or reused the copy; the lists are its project's on this machine.
    /// What is not copied goes to the log, and the copy goes on without it.
    ///
    /// - Returns: False, nothing done, for a folder that is not such a copy, or synced files that could not be
    ///   linked: the hook then links the agent's own files itself.
    package nonisolated func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        let log = platform.log
        do {
            let result = try await agentCopies.fill(post.copy, reused: post.reused)
            for failure in result.failures {
                log.error("Not copied into an agent's copy", detail: "\(failure.path): \(failure.reason)")
            }
            return true
        } catch {
            log.error("Nothing given to an agent's copy", detail: String(describing: error))
            return false
        }
    }

    /// Reads a hook of an agent on this machine, tells the subscribers of `agents` what it changed, and returns
    /// the events it told, for a hook server that answers the hook itself, such as this Mac's.
    ///
    /// The body is parsed before the engine's actor takes it: a large hook holds up nothing else.
    ///
    /// - Returns: The answer, a refusal of an edit outside the agent's scope among them, the events and what a reply
    ///   may hold: 400 and none for a body that is not the route's.
    package nonisolated func readHook(_ request: HookRequest) async -> HookReceipt {
        await answer(await readInOrder(request, receivedAt: turnTimings.now()), to: request)
    }

    /// Reads a hook or a status line as ``readHook(_:)`` does, without its answer to an edit, as of `receivedAt`, when
    /// it came.
    private nonisolated func readInOrder(_ request: HookRequest, receivedAt: Date) async -> HookReceipt {
        guard let input = HostAgents.parse(request, in: adapters) else { return HookReceipt(answer: .badRequest) }
        var receipt = await read(input, of: request, receivedAt: receivedAt)
        receipt.edit = input.edit
        if let context = await startContext(of: receipt, request) { receipt.answer = .json(context) }
        if let note = moveNote(of: receipt) {
            receipt.answer = .json(HostAgents.contextOutput(note, at: .prompt, of: request.agent, in: adapters))
            receipt.reply = .context
        }
        return receipt
    }

    /// The note of the move a session's agent reads with its first prompt here, the prompt the hook just read told:
    /// the session came from another machine and its conversation names that machine's paths (``MoveNotes``); `nil`
    /// for any other hook, and for a session that did not move here or read its note already.
    private nonisolated func moveNote(of receipt: HookReceipt) -> String? {
        guard let prompt = receipt.events.first(where: { $0.isPrompt && $0.subagentID == nil }) else { return nil }
        return moveNotes.take(prompt.sessionID, log: platform.log)
    }

    /// The agent's output that adds context to the session that the hook just read starts, in its turn: what it missed
    /// counts as given then (``sessionStartContext(ofAgent:agent:session:reason:)``); `nil` for any other hook.
    private func startContext(of receipt: HookReceipt, _ request: HookRequest) async -> [UInt8]? {
        guard receipt.reply == .context, let agentID = request.agentID,
            let event = receipt.events.first(where: { $0.contextMoment == .sessionStart }),
            case .sessionStarted(let reason, _) = event.kind,
            let context = await sessionStartContext(
                ofAgent: agentID,
                agent: request.agent,
                session: event.sessionID,
                reason: reason
            )
        else { return nil }
        return HostAgents.contextOutput(context, at: .sessionStart, of: request.agent, in: adapters)
    }

    /// The receipt of a read hook with its answer: the agent's refusal of a file edit outside the scope of the pane's
    /// place, as it is now (``EditScopes``); the receipt as it was for any other hook, and an agent placed nowhere.
    private nonisolated func answer(_ receipt: HookReceipt, to request: HookRequest) async -> HookReceipt {
        guard let edit = receipt.edit, let workspace = request.agentID.flatMap(places.workspace(of:)),
            let scope = await editScopes.scope(of: workspace),
            let reason = EditScopeCheck.refusal(
                ofEditing: edit.path,
                cwd: edit.cwd,
                scope: scope,
                writable: alwaysWritable
            )
        else { return receipt }
        var answered = receipt
        answered.answer = .json(HostAgents.editRefusal(reason, of: request.agent, in: adapters))
        return answered
    }

    /// Reads a parsed hook or status line, as of `receivedAt`, when it came, and tells the subscribers of `agents` what
    /// it changed.
    private func read(_ input: HostAgents.Input, of request: HookRequest, receivedAt: Date) -> HookReceipt {
        let reading = agents.read(input, agentID: request.agentID, at: receivedAt)
        if let log = reading.log { platform.log.info(log.message, detail: log.detail) }
        for notice in reading.notices {
            var before: AgentStatus?
            switch notice {
            case .event(let event):
                followWork(of: event)
                before = followTurn(of: event)
            case .usage(let agentID, let usage):
                turns.noteUsage(usage, of: agentID)
            case .turn:
                break
            }
            publish(.agentNotice(notice, source: request.route.rawValue), key: Self.key(of: notice))
            // After the event: a client's pane has taken it when its notice comes.
            if case .event(let event) = notice { notify(of: event, from: before) }
        }
        let events = reading.notices.compactMap { notice -> AgentEvent? in
            if case .event(let event) = notice { event } else { nil }
        }
        return HookReceipt(answer: reading.answer, events: events, reply: reading.reply)
    }

    /// The key of an `agents` event: the agent's pane, else its session.
    private static func key(of notice: AgentNotice) -> String {
        switch notice {
        case .event(let event): event.paneID ?? event.sessionID
        case .usage(let agentID, let usage): agentID ?? usage.sessionID ?? ""
        case .turn(let agentID, _, _): agentID
        }
    }

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling, such as one of
    /// a pane that closed: it no longer keeps the machine awake either.
    package func forgetAgentSession(_ session: String) {
        let gone = agents.records.values.filter { $0.sessionID == session }.map(\.key)
        agents.forget(session: session)
        for key in Set(gone + [session]) { agentGone(key) }
    }

    /// The last of each agent, the `agents` topic's snapshot: each with the workspace its pane was placed in.
    private func agentsSnapshot() -> JSONValue {
        let records = agents.snapshot.map { record in
            var placed = record
            placed.workspace = record.agentID.flatMap(places.workspace(of:))
            // The turn the engine follows knows what the last event does not: a wake that lapsed, a deadline.
            if let turn = record.agentID.flatMap({ turns[$0]?.turn }), turn.sessionID == record.sessionID {
                placed.status = turn.status
                placed.hold = turn.hold
            }
            return placed
        }
        return (try? JSONValue(encoding: records)) ?? .array([])
    }

    /// The workspace the client placed the agent pane `agentID` in, `nil` for a pane placed in none or not placed.
    package nonisolated func workspace(ofAgent agentID: String) -> AgentWorkspace? {
        places.workspace(of: agentID)
    }

    /// Tells the subscribers of `workspaces` that a workspace of a project came, changed or went.
    private func publish(_ news: WorkspaceLists.News) {
        // A workspace that came or went may be a child that holds its agent.
        if news.kind == .removed {
            forgetSetup(of: news.event.workspace)
            forgetWaitingSetup(at: news.event.workspace)
        }
        scheduleCount()
        let key = news.event.workspace.path(percentEncoded: false)
        publish(.workspaceListed(news.kind, news.event), key: key)
    }

    /// The state of a topic for a client that missed its events: `null` for a topic without state of its own, which
    /// says only that the client knows nothing older.
    private func snapshot(of topic: EventTopic) -> JSONValue {
        switch topic {
        case .agents: agentsSnapshot()
        case .notices: (try? JSONValue(encoding: notices.page(after: nil))) ?? .null
        case .machine: .object([AwakeStatus.eventKey: (try? JSONValue(encoding: awakeStatus)) ?? .null])
        case .flows: flowsSnapshot()
        case .agentStarts: agentStartsSnapshot()
        case .connections: connectionCallsSnapshot()
        case .connectionSignIns: connectionSignInsSnapshot()
        case .connectionBook: connectionBookSnapshot()
        default: .null
        }
    }

    /// The connections of the clients subscribed to `topic` now.
    func subscribers(of topic: EventTopic) -> Set<String> {
        Set(clients.values.filter { $0.topics.contains(topic) }.map(\.origin))
    }

    /// Adds an event to the journal and sends it to every client subscribed to its body's topic.
    func publish(_ body: HostEventBody, key: String) {
        let topic = body.topic
        // A project's preferences name the flow its plugin folder points at; their key is the project's root.
        if topic == .preferences { preferencesChanged(ofProject: key) }
        guard let event = try? journal.append(key: key, body: body, at: Timestamp(Date())),
            let json = try? RPCCoding.encode(RPCNotification(method: RPCNotificationMethod.event.name, params: event))
        else { return }
        for client in clients.values where client.topics.contains(topic) {
            try? client.connection.sendRPC(json)
        }
    }

    private func handshake() -> InitializeResult {
        InitializeResult(
            hostId: identity.hostId,
            build: identity.build,
            protocolVersion: ProtocolVersion.current,
            capabilities: Capability.current,
            os: platform.system.os,
            arch: platform.system.arch,
            hostTime: Timestamp(Date()),
            runId: runId,
            home: homeFolder,
            shell: platform.shell,
            scratch: adapters.scratch?.path(percentEncoded: false)
        )
    }

    /// Answers `host.handover` or `host.shutdown`: the daemon lets go, the caller gets the answer, and the
    /// process ends once the caller hangs up on it, since the answer may still be queued until then.
    private func stop<Params: Codable & Sendable>(
        _ id: RequestID,
        _ message: [UInt8],
        on connection: FrameConnection,
        _ body: @escaping @Sendable (any HostDaemonControl, Params) async throws(HostError) -> Void
    ) {
        let params: Params
        do {
            params = try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
            return
        }
        guard let daemon else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.notADaemon))), on: connection)
            return
        }
        // Not the engine's background work: the daemon's end, which it ends in, waits for the engine's stop.
        Task {
            do throws(HostError) {
                try await body(daemon, params)
            } catch {
                send(RPCFailure(id: id, error: RPCErrorObject(error)), on: connection)
                return
            }
            reply(id, Empty(), on: connection)
            await Self.waitForEnd(of: connection, upTo: Self.hangUpWait)
            await daemon.exit()
        }
    }

    /// Waits until `connection` ends, or `limit` passes.
    private static func waitForEnd(of connection: FrameConnection, upTo limit: Duration) async {
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        let ended = Task {
            _ = await connection.ended()
            continuation.yield()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield()
        }
        for await _ in signal { break }
        ended.cancel()
        timer.cancel()
    }

    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection) {
        do {
            try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: result)))
        } catch is HostError {
            platform.log.error("An answer did not fit an RPC frame or did not encode")
            send(RPCFailure(id: id, error: RPCErrorObject(.internal)), on: connection)
        } catch {
            // The connection ended: nobody is left to answer.
        }
    }

    /// Sends a failure; one that does not fit a frame or does not encode goes as `internal`, so the call
    /// never waits for ever.
    func send(_ failure: RPCFailure, on connection: FrameConnection) {
        let json: [UInt8]
        do {
            json = try RPCCoding.encode(failure)
        } catch {
            platform.log.error("A failure did not fit an RPC frame or did not encode")
            guard let plain = try? RPCCoding.encode(RPCFailure(id: failure.id, error: RPCErrorObject(.internal))) else {
                return
            }
            json = plain
        }
        try? connection.sendRPC(json)
    }

    // MARK: - Stop

    /// Stops the engine, as its daemon ends or the app quits, and returns once it stopped.
    ///
    /// It takes no new connection or call, ends its own background work, the workspaces' setups and teardowns and the
    /// servers its gateway keeps with their processes and its clients' connections, and keeps the session index; the
    /// machine's sessions, terminals and automation runs go on. A second call waits for the same stop.
    package func stop() async {
        if let stopping { return await stopping.value }
        let services = stopServices()
        let stop = Task { await services.stop() }
        stopping = stop
        await stop.value
    }

    /// What the engine's stop ends, in order.
    private func stopServices() -> ServiceGroup {
        let (background, hookOrder, sessionIndex, scripts) = (background, hookOrder, sessionIndex, maker.scripts)
        let stop = ServiceGroup.Wait.ownWork
        let processStop = ServiceGroup.Wait.processes
        return ServiceGroup(
            [
                ServiceGroup.Entry("the engine's follow-ups", waits: stop) { await self.cancelFollowUps() },
                ServiceGroup.Entry("the hooks queued", waits: stop) { await hookOrder.enqueue {}.value(or: ()) },
                ServiceGroup.Entry("the workspaces' setups and teardowns", waits: processStop) {
                    await scripts.stopAll()
                },
                ServiceGroup.Entry("the connections' servers", waits: processStop) {
                    await self.connections?.gateway.stopAll()
                },
                ServiceGroup.Entry("the engine's work", waits: processStop) { await background.ended() },
                ServiceGroup.Entry("the session index", waits: .toEnd) { await sessionIndex.saveIndex() },
                ServiceGroup.Entry("the clients' connections", waits: processStop) { await self.closeClients() },
            ],
            log: platform.log
        )
    }

    private func cancelFollowUps() {
        background.cancelFollowing()
        turnWaits.registry?.cancel()
    }

    /// Closes the clients' connections and waits for what ran on them, the live streams of language servers and
    /// questions among it.
    private func closeClients() async {
        let tasks = clients.values.flatMap { Array($0.running.values) + Array($0.live.values) }
        for client in clients.values { await client.connection.close() }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    private func ended(_ key: ObjectIdentifier) async {
        guard let client = clients.removeValue(forKey: key) else { return }
        // The lists it followed are followed no more for it.
        await lists.clientGone(client.origin)
        // Its dialogs are gone, and a Delete waits for its answer no more, once no other connection of it is left: the
        // end of one it replaced may come after the next one's handshake.
        if !clients.values.contains(where: { $0.origin == client.origin }) {
            deleteClientGone(client.origin)
            settingsClientGone(client.origin)
            appliesClientGone(client.origin)
        }
        for task in client.running.values {
            task.cancel()
        }
        for task in client.live.values {
            task.cancel()
        }
        let end = await client.connection.ended()
        switch end {
        case .closed, .transportClosed:
            break
        case .timedOut, .violation, .creditViolation, .misdirectedInput, .overloaded:
            platform.log.error("A client connection broke: \(end)")
        }
    }
}

/// One client connection of the engine.
private struct Client {
    let connection: FrameConnection
    /// Whether the client made the handshake, which every other call waits for.
    var isIntroduced = false
    /// Who the client said it is in the handshake.
    var info: ClientInfo?
    /// The connection the client named in the handshake: the origin of its changes.
    var origin = ""
    /// The id of the next stream the host sends; never used twice on a connection.
    var nextStream: UInt32 = 1
    /// Reads under way, which `$/cancel` stops.
    var running: [RequestID: Task<Void, Never>] = [:]
    /// The event topics the client subscribed to.
    var topics: Set<EventTopic> = []
    /// Streams that stay open after their answer, by id: they stop when the connection ends.
    var live: [UInt32: Task<Void, Never>] = [:]
    /// The same streams, which hear when the connection drops their queue.
    var liveStreams: [UInt32: LiveStream] = [:]
}

/// A message of a client as the engine reads it before it answers, read off the engine's actor: a large request
/// does not hold up the others.
private struct Incoming: Sendable {
    /// The whole message.
    let message: [UInt8]
    let envelope: Result<RPCEnvelope, RPCErrorObject>
    /// The fields of a request the engine needs besides its params.
    let fields: Result<RequestFields, RPCErrorObject>

    @concurrent
    static func read(_ message: [UInt8]) async -> Incoming {
        let envelope = Result { () throws(RPCErrorObject) in try RPCEnvelope(json: message) }
        let fields: Result<RequestFields, RPCErrorObject> =
            if case .success(.request) = envelope {
                Result { () throws(RPCErrorObject) in try RPCCoding.decode(RequestFields.self, from: message) }
            } else {
                .success(RequestFields())
            }
        return Incoming(message: message, envelope: envelope, fields: fields)
    }
}

/// The fields of a request beside its params.
private struct RequestFields: Codable, Sendable {
    /// The stream a request too large for a frame comes on.
    var paramsUpload: UInt32?
    var requestKey: UUID?
}
