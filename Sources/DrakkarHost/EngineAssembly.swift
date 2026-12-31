import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The engine's init builds its parts in these steps, each in the order of the last: what a part starts as it is made
// starts in the same order every time.
struct EngineAssembly {
    let given: EngineGiven
    let folders: WorkspaceParts
    let machine: SessionParts
    let serving: ServiceParts

    init(_ given: EngineGiven) {
        self.given = given
        folders = WorkspaceParts(given)
        machine = SessionParts(given, folders)
        serving = ServiceParts(given, folders, machine)
    }

    /// The machine's git, files, flows and lists of workspaces.
    struct WorkspaceParts {
        let git: CLIGitClient
        let files: DiskFiles
        let probes: [AgentKind: any AgentCopyProbe]
        let preferences: PreferencesStore
        let flows: FlowsKeeper
        let flowPluginBuilders: [AgentKind: FlowPluginBuilder]
        let places: AgentPlaces
        let childStarts: EngineChildStarts
        let agentCopies: AgentCopyFiller
        let inventory: DiskWorktreeInventory
        let lists: WorkspaceLists
        /// The workspaces of the lists that came, changed or went.
        let listNews: AsyncStream<WorkspaceLists.News>
        /// The agent panes that closed, as the clients tell them.
        let forgottenPanes: AsyncStream<String>
        let forgotten: AsyncStream<String>.Continuation
        let groups: WorkspaceGroupStore
        let scopes: EditScopes
        /// A workspace the agents' scopes learned of.
        let creationNews: AsyncStream<Void>

        init(_ given: EngineGiven) {
            let (platform, gitAccess) = (given.platform, given.gitAccess)
            let agents = given.adapters.registry
            let git = CLIGitClient(
                runner: platform.processes,
                trash: { try platform.trash($0) },
                log: platform.log,
                remoteEnvironment: { await gitAccess?.remoteEnvironment(in: $0) ?? [:] }
            )
            self.git = git
            files = DiskFiles(runner: platform.processes, trash: { try platform.trash($0) })
            let adapters = given.adapters
            let probes = Dictionary(
                uniqueKeysWithValues: adapters.all.compactMap { adapter in
                    adapter.copyProbe(on: platform).map { (adapter.kind, $0) }
                }
            )
            self.probes = probes
            let preferences = PreferencesStore(
                backing: given.storage.preferences,
                replicas: ProjectFileStore(
                    folder: given.storage.folder(named: PreferencesReplicaFile.folderName),
                    log: platform.log
                ),
                folderName: platform.folderName(ofRealPath:)
            )
            self.preferences = preferences
            flows = FlowsKeeper(folder: given.role.keepsFlows ? given.storage.folder : nil, log: platform.log)
            flowPluginBuilders = Dictionary(
                uniqueKeysWithValues: given.adapters.all.compactMap { adapter in
                    guard let setup = given.flowPlugins, let dialect = adapter.agent.flowDialect else { return nil }
                    let builder = FlowPluginBuilder(
                        agent: adapter.kind,
                        dialect: dialect,
                        setup: setup,
                        platform: platform
                    )
                    return (adapter.kind, builder)
                }
            )
            let places = AgentPlaces()
            self.places = places
            childStarts = .kept(
                in: given.role.keepsChildStarts ? given.storage.folder : nil,
                placing: places,
                log: platform.log
            )
            agentCopies = AgentCopyFiller(git: git, platform: platform, agents: agents, preferences: preferences)
            let inventory = DiskWorktreeInventory(
                git: git,
                agents: agents,
                probes: probes,
                home: given.home,
                creationDate: { platform.creationDate(ofPath: $0) },
                log: platform.log
            )
            self.inventory = inventory
            let (listNews, toldNews) = AsyncStream.makeStream(of: WorkspaceLists.News.self)
            self.listNews = listNews
            (forgottenPanes, forgotten) = AsyncStream.makeStream(of: String.self)
            let lists = WorkspaceLists(
                inventory: given.seams.listInventory ?? inventory,
                git: git,
                watcher: platform.watcher,
                agents: agents,
                log: platform.log
            ) { toldNews.yield($0) }
            self.lists = lists
            let groups = WorkspaceGroupStore(backing: given.storage.groups)
            self.groups = groups
            let (creationNews, toldCreation) = AsyncStream.makeStream(
                of: Void.self,
                bufferingPolicy: .bufferingNewest(1)
            )
            self.creationNews = creationNews
            scopes = EditScopes(lists: lists, groups: groups, preferences: preferences) { toldCreation.yield() }
        }
    }

    /// The machine's workspaces as they are made and moved, its agents' sessions and what the services tell the engine.
    struct SessionParts {
        let serverRuns: LanguageServerRuns
        let indexes: LanguageServerIndexes?
        let maker: DiskWorkspaceMaker
        let moveNotes: MoveNotes
        let sessions: MachineSessions
        let sessionMover: SessionMover
        let mover: WorkspaceMover
        let liveSources: AgentLiveSources
        /// The facts the clients told of their panes' turns.
        let toldTurns: AsyncStream<ToldTurnFact>
        let turnTold: AsyncStream<ToldTurnFact>.Continuation
        /// What the clients told of their agents' work.
        let toldWork: AsyncStream<ToldWork>
        let workTold: AsyncStream<ToldWork>.Continuation
        let workSource: WorkspaceWorkSource
        let engineLink: EngineLink
        let agentBeats = AgentBeats()
        let ownDevicePairs: OwnDevicePairs
        let runLog: WorkspaceRunFile
        let mergeStops = MergeStops()
        let backlogFiles: ProjectFileStore<BacklogFile>
        let reviewNotes: ProjectFileStore<ReviewNotesFile>

        init(_ given: EngineGiven, _ folders: WorkspaceParts) {
            let platform = given.platform
            let storage = given.storage
            let serverRuns = LanguageServerRuns()
            self.serverRuns = serverRuns
            indexes = given.languageServers.map { setup in
                LanguageServerIndexes(
                    cacheFolder: setup.cacheFolder,
                    servers: serverRuns,
                    stopGrace: setup.stopGrace,
                    log: platform.log
                )
            }
            let maker = DiskWorkspaceMaker(
                platform: platform,
                agents: given.adapters.registry,
                teardowns: TrashTeardownLedger(folder: storage.folder, log: platform.log),
                languageServerIndexes: indexes,
                worktreesChanged: { [lists = folders.lists] in await lists.readAgain($0) },
                settingsFiles: given.seams.settingsFiles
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
            let moveGates = TurnGates<UUID>()
            let sessionsMachine = AgentSessionsMachine(
                platform: platform,
                cache: storage.folder.map { AgentSessionsCache(folder: $0, build: given.identity.build) },
                byWorkspaceID: given.role.indexesSessionsByWorkspace
            )
            let byAgent = given.adapters.all.map { (adapter: $0, sessions: $0.sessions(on: sessionsMachine)) }
            sessions = MachineSessions(byAgent.map { (kind: $0.adapter.kind, sessions: $0.sessions) })
            sessionMover = SessionMover(
                agents: byAgent.map { (kind: $0.adapter.kind, sessions: $0.sessions.mover) },
                folders: moves,
                gates: moveGates,
                platform: platform
            )
            mover = WorkspaceMover(
                maker: maker,
                platform: platform,
                folders: moves,
                sessions: sessionMover,
                gates: moveGates,
                home: PathKey.plain(given.home)
            )
            let toldByTest = given.seams.liveSessions
            let toldAgent = given.adapters.defaultAgent.kind
            liveSources = byAgent.map { agent in
                guard let toldByTest, agent.adapter.kind == toldAgent else {
                    return (agent.adapter.kind, { agent.adapter.liveSource(over: agent.sessions) })
                }
                return (agent.adapter.kind, { AgentLiveNews.running(toldByTest()) })
            }
            (toldTurns, turnTold) = AsyncStream.makeStream(of: ToldTurnFact.self)
            (toldWork, workTold) = AsyncStream.makeStream(of: ToldWork.self)
            workSource = WorkspaceWorkSource()
            engineLink = EngineLink()
            ownDevicePairs = OwnDevicePairs(engine: engineLink.narrowed { $0 })
            runLog = WorkspaceRunFile(folder: storage.folder, log: platform.log)
            backlogFiles = ProjectFileStore<BacklogFile>(
                folder: storage.folder(named: BacklogFile.folderName),
                log: platform.log
            )
            reviewNotes = ProjectFileStore<ReviewNotesFile>(
                folder: storage.folder(named: ReviewNotesFile.folderName),
                log: platform.log
            )
        }
    }

    /// The tools, the Deletes and the places of the projects the engine and its services share.
    struct ServiceParts {
        let tools: EngineTools
        let workspaceSettings: WorkspaceSettingsDisk
        let agentFiles: AgentFilesSync
        let processes: MachineProcesses
        let deleter: WorkspaceDeleter
        let placeKeeper: PlaceKeeper
        let projectPlaces: ProjectPlaces
        let projects: EngineProjects
        let addresses: WorkspaceAddresses
        let deviceParams: DeviceParams

        init(_ given: EngineGiven, _ folders: WorkspaceParts, _ machine: SessionParts) {
            let platform = given.platform
            let (git, lists, groups, scopes) = (folders.git, folders.lists, folders.groups, folders.scopes)
            let agents = given.adapters.registry
            let engineLink = machine.engineLink
            let removals = engineLink.narrowed { $0 as any WorkspaceServiceEngine }
            tools = EngineTools(
                backlog: BacklogTools(
                    preferences: folders.preferences,
                    lists: lists,
                    groups: groups,
                    git: git,
                    files: machine.backlogFiles,
                    engine: engineLink.narrowed { $0 }
                ),
                automations: AutomationTools(
                    automations: given.automations,
                    store: given.automations.parts?.store(),
                    machine: given.role.machine,
                    engine: engineLink.narrowed { $0 }
                )
            )
            let workspaceSettings = WorkspaceSettingsDisk(log: platform.log, git: git)
            self.workspaceSettings = workspaceSettings
            let agentFiles = AgentFilesSync(platform: platform, agents: agents)
            self.agentFiles = agentFiles
            let processes = MachineProcesses(table: platform.processTable, probes: folders.probes)
            self.processes = processes
            let deleteParts = given.seams.deleteParts
            let maker = machine.maker
            let remover = deleteParts.remover ?? maker
            // The engine's own maker runs a purge's teardowns as parts of its job, which a stop reaches.
            let erase: EngineTrash.Purge? =
                deleteParts.remover == nil
                ? { @Sendable records, teardown, runs in await maker.purge(records, teardown: teardown, runs) } : nil
            deleter = WorkspaceDeleter(
                git: git,
                inventory: folders.inventory,
                occupancy: deleteParts.occupancy ?? processes,
                leftBehind: deleteParts.leftBehind ?? processes,
                remover: remover,
                agentFiles: agentFiles,
                settings: workspaceSettings,
                agents: agents,
                trash: EngineTrash(remover: remover, purge: erase) { purge in
                    await (try? removals())?.trashPurged(purge)
                },
                ownFolders: maker,
                log: platform.log
            )
            let (gitAccess, home, storage) = (given.gitAccess, given.home, given.storage)
            let background = given.background
            let placesChanged: @Sendable () -> Void = {
                background.run {
                    guard let engine = try? engineLink.narrowed({ $0 })() else { return }
                    await engine.publish(.changed(.workspaces, kind: "places.changed", origin: nil), key: "")
                }
            }
            let placeKeeper = PlaceKeeper(
                git: git,
                platform: platform,
                home: home,
                folder: storage.folder,
                changed: placesChanged
            ) {
                // A Mac's git reaches origin the user's way, asking nothing of a terminal it has not got.
                await gitAccess?.remoteEnvironment(in: nil) ?? ["GIT_TERMINAL_PROMPT": "0"]
            }
            self.placeKeeper = placeKeeper
            given.background.run { await placeKeeper.sweepLeftDrafts() }
            let projectPlaces = ProjectPlaces(
                layout: { [lists, scopes] in await lists.layout(of: $0) ?? scopes.folderLayout(of: $0) },
                worktrees: { [git] in (try? await git.worktrees(in: $0))?.map(\.path) ?? [] },
                groups: { [groups] root in
                    let key = PathKey.normalized(root)
                    return await groups.load().filter { PathKey.normalized($0.root) == key }
                        .flatMap { [$0.folder] + $0.members.map(\.worktree) }
                }
            )
            self.projectPlaces = projectPlaces
            let adapters = given.adapters
            let settings = engineLink.narrowed { $0 as any BeginningsEngine }
            let projects = EngineProjects(places: placeKeeper, git: git) {
                guard let startable = await adapters.startable(for: .servers) else { return nil }
                let main = await (try? settings())?.isolated { $0.mainAgentOfMac }
                return main.map(startable.leading(with:)) ?? startable
            }
            self.projects = projects
            addresses = WorkspaceAddresses(
                projects: projects,
                places: folders.places,
                engine: engineLink.narrowed { $0 }
            )
            deviceParams = DeviceParams(
                projects: { [lists, scopes] in
                    await lists.laidOutProjects + scopes.laidOutFolders + projects.roots()
                },
                workspaces: { await projectPlaces.workspaces(of: $0) }
            )
        }
    }

    func pairedDevices() -> PairedDevices {
        switch given.devices?.pairs {
        case .own(let own): PairedDevices(registry: deviceRegistry(own))
        case .trusted(let files):
            PairedDevices(
                ofServer: ServerDevices(files: files, source: machine.ownDevicePairs, log: given.platform.log)
            )
        case .given, nil: PairedDevices()
        }
    }

    private func deviceRegistry(_ own: OwnDevices) -> DeviceRegistry? {
        guard let parts = given.devices else { return nil }
        return DeviceRegistry(
            own,
            source: machine.ownDevicePairs,
            folder: given.storage.folder,
            seams: DeviceRegistry.Seams(
                network: given.platform.relay,
                proxy: parts.proxy,
                links: given.seams.devices.naming(given.identity.build),
                log: given.platform.log,
                engine: machine.engineLink.narrowed { $0 }
            )
        )
    }

    /// The services of the engine's calls, by group.
    func services() -> [String: any CallService] {
        let (platform, files) = (given.platform, folders.files)
        let agents = machine.engineLink.narrowed { $0 as any AgentServiceEngine }
        let sessions = machine.sessions
        var services: [any CallService] = [
            GitService(git: folders.git, languageServerIndexes: machine.indexes),
            FilesService(
                files: files,
                watcher: platform.watcher,
                watches: Watches(),
                sha256: platform.sha256,
                places: serving.projectPlaces
            ),
            SearchService(files: files, places: serving.projectPlaces),
            TerminalService(
                terminals: platform.terminals,
                attachments: Attachments(),
                places: folders.places,
                scratch: given.adapters.scratch.map(ScratchFolder.init(url:)),
                engine: machine.engineLink.narrowed { $0 }
            ),
            AgentService(
                terminals: platform.terminals,
                places: folders.places,
                forgotten: folders.forgotten,
                turns: machine.turnTold,
                work: machine.workTold,
                engine: machine.engineLink.narrowed { $0 },
                beginnings: AgentBeginnings(self)
            ),
            ReviewService(
                rollbacker: BlockRollbacker(git: folders.git, files: files),
                notes: ReviewNotesService(files: machine.reviewNotes)
            ),
            BacklogService(files: machine.backlogFiles),
            PreferencesService(store: folders.preferences) { [agents] in
                await (try? agents())?.countWorkNow()
            },
            SessionsService(
                sessions: sessions,
                projects: { await sessions.projects(worktreesRoot: $0) },
                agents: { await sessions.agents(in: $0) },
                watches: Watches(),
                watcher: platform.watcher,
                mover: machine.sessionMover
            ),
            WorkspaceService(
                settings: serving.workspaceSettings,
                groups: folders.groups,
                maker: machine.maker,
                agentFiles: serving.agentFiles,
                runLog: machine.runLog,
                inventory: folders.inventory,
                lists: folders.lists,
                preferences: folders.preferences,
                scopes: folders.scopes,
                processes: serving.processes,
                work: machine.workSource,
                engine: machine.engineLink.narrowed { $0 },
                mergeStops: machine.mergeStops,
                background: given.background
            ),
            MoveService(mover: machine.mover, sessions: machine.sessionMover),
            HostCheckService(platform: platform, started: Date()),
            PlaceService(keeper: serving.placeKeeper),
        ]
        services += addressedServices()
        let setups = Dictionary(
            uniqueKeysWithValues: given.adapters.all.compactMap { adapter in
                adapter.setup.map { (adapter.kind, $0.service()) }
            }
        )
        if !setups.isEmpty {
            services.append(AgentSetupGroup(group: AgentSetupCall.group, setups: setups))
        }
        if let gitAccess = given.gitAccess { services.append(GitAccessService(access: gitAccess)) }
        if given.refusesDevices { services.append(RefusedDevicesService()) }
        services += EngineConnections.services(
            for: given.role,
            replica: given.replica,
            processes: platform.processes,
            link: machine.engineLink
        )
        if let automations = given.automations.parts, let store = serving.tools.automations.store {
            let trashed = TrashedFiles(places: automations.places, log: automations.log)
            services.append(
                AutomationService(
                    parts: automations,
                    store: store,
                    trashed: trashed,
                    follower: platform.follower,
                    watches: Watches()
                )
            )
            services.append(
                InboxService(
                    parts: automations,
                    trashed: trashed,
                    addresses: serving.addresses,
                    engine: machine.engineLink.narrowed { $0 }
                )
            )
        }
        services += askServices()
        if let languageServers = given.languageServers, let indexes = machine.indexes {
            services.append(
                LanguageServerService(
                    setup: languageServers,
                    processes: platform.processes,
                    runs: machine.serverRuns,
                    indexes: indexes,
                    places: serving.projectPlaces
                )
            )
        }
        return Dictionary(uniqueKeysWithValues: services.map { ($0.group, $0) })
    }

    private func addressedServices() -> [any CallService] {
        let confinedGit = CLIGitClient(
            runner: ConfinedGitRunner(base: given.platform.processes),
            log: given.platform.log
        )
        return [
            ProjectsService(
                projects: serving.projects,
                addresses: serving.addresses,
                agentWorktrees: AgentWorktrees(
                    addresses: serving.addresses,
                    places: folders.places,
                    git: confinedGit,
                    occupancy: serving.processes,
                    agentFiles: serving.agentFiles,
                    copyNames: given.adapters.registry.copyMaker?.subagentCopies,
                    engine: machine.engineLink.narrowed { $0 },
                    log: given.platform.log
                ),
                preferences: folders.preferences,
                notes: machine.reviewNotes,
                engine: machine.engineLink.narrowed { $0 }
            ),
            ChangesService(
                reader: ChangesReader(
                    addresses: serving.addresses,
                    git: confinedGit,
                    deleter: serving.deleter
                ),
                log: given.platform.log
            ),
            ConversationsService(
                lists: ConversationLists(self),
                sessions: machine.sessions,
                beats: machine.agentBeats,
                watcher: given.platform.watcher
            ),
        ]
    }

    private func askServices() -> [any CallService] {
        guard let parts = given.ask else { return [] }
        let storage = given.storage
        return [
            AskService(
                parts: parts,
                folders: AskFolders(in: storage.folder),
                conversations: ProjectFileStore(
                    folder: storage.folder(named: AskConversationsFile.folderName),
                    log: given.platform.log
                ),
                runs: AskRuns(stopLimit: parts.stopGrace + parts.killWait)
            )
        ]
    }
}

extension ConversationLists {
    fileprivate init(_ parts: EngineAssembly) {
        self.init(
            addresses: parts.serving.addresses,
            sessions: parts.machine.sessions,
            agents: parts.given.adapters.registry,
            scratch: parts.given.adapters.scratch,
            engine: parts.machine.engineLink.narrowed { $0 },
            log: parts.given.platform.log
        )
    }
}

extension AgentBeginnings {
    fileprivate init(_ parts: EngineAssembly) {
        self.init(
            lists: ConversationLists(parts),
            places: parts.folders.places,
            machine: parts.given.role.machine,
            files: parts.given.platform.terminals.pastes,
            engine: parts.machine.engineLink.narrowed { $0 }
        )
    }
}
