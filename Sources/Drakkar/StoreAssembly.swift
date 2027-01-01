import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import DrakkarUI

enum StoreAssembly {
    struct Launched {
        let store: AppStore
        let host: LocalHost
        let hooks: EngineHooks
        let agents: [AgentKind: any AgentParts]
        /// The terminals of the sessions on servers in panes.
        let serverTerminals: AttachedTerminals
        let paneTerminals: PaneTerminalSources
    }

    static func launch(
        environment: LaunchEnvironment,
        settingsStore: FileSettingsStore,
        keepAwake: KeepAwake,
        sounds: NotificationSoundPlayer
    ) -> Launched {
        let folder = environment.folder
        // Before anything writes state.json: until both parts are in the host's files, it is their only copy.
        let appState = FileAppStateStore(folder: folder, keepsFile: !ThisMacHost.takeFromAppState(in: folder))
        let removedServers = FileMachineList.removedHosts(in: folder)
        let locator = environment.languageServerLocator
        // One for the app: the engine's agents, the window and the automations' files reach the same Keychain moves.
        let connections = ConnectionServices(
            folder: folder,
            keychain: environment.connectionsKeychain,
            client: MCPClient(clientVersion: AppBuild.version),
            processes: SystemProcessRunner(),
            proxy: { [settingsStore, proxyKeychain = environment.proxyKeychain.refusingDialogs()] in
                await MacAgentProxy.proxy(settings: settingsStore.load(), keychain: proxyKeychain)
            }
        )
        let agents = AgentAssembly.app(environment)
        let paneTerminals = PaneTerminalSources()
        let (host, hooks) = ThisMacEngine.launch(
            environment: environment,
            settingsStore: settingsStore,
            keepAwake: keepAwake,
            connections: connections,
            agents: agents,
            terminals: DirectTerminals(pastes: .ofMac(home: environment.home), source: paneTerminals.source)
        )
        var services = services(
            environment: environment,
            agents: agents,
            settings: settingsStore,
            sounds: sounds,
            appState: appState,
            thisMac: (host.client, hooks),
            connections: connections
        )
        let serverTerminals = AttachedTerminals(helper: AttachedTerminals.bundledHelper, directory: environment.home)
        services.serverParts = { server in ServerPlaceParts.parts(of: server, locator: locator) }
        services.serverTerminals = serverTerminals
        let machineCache = FileMachineCache(folder: folder)
        services.machineCache = machineCache
        Task { for server in removedServers { await machineCache.forget(server) } }
        return Launched(
            store: AppStore(
                services: services,
                thisMac: host,
                screenHold: PowerAssertionHold(keeping: .screen, log: { DrakkarLog(.system).error($0) }),
                sinceLastInput: environment.sinceLastInput,
                nextInput: environment.nextInput,
                commandShortcut: Keymap.keys(ofNamed:in:)
            ),
            host: host,
            hooks: hooks,
            agents: agents,
            serverTerminals: serverTerminals,
            paneTerminals: paneTerminals
        )
    }

    private static let shellLog = DrakkarLog(.terminal)

    private static func services(  // swiftlint:disable:this function_parameter_count - parts made once in launch
        environment: LaunchEnvironment,
        agents: [AgentKind: any AgentParts],
        settings: FileSettingsStore,
        sounds: NotificationSoundPlayer,
        appState: FileAppStateStore,
        thisMac: (client: HostClient, hooks: EngineHooks),
        connections: ConnectionServices
    ) -> StoreServices {
        let (client, hooks) = thisMac
        let git = HostGitClient(client: client)
        let folder = environment.folder
        let runner = SystemProcessRunner()
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
        let integration = ShellIntegration(folder: folder)
        let integrationReady = installed(integration)
        let play = environment.playSound { sounds.play($0) }
        let playSound: @Sendable (NotificationSound) -> Void = { sound in
            Task { @MainActor in play(sound) }
        }
        let adapters = AgentAdapterSet(agents.values.map { $0.adapter(shim: integration) })
        let automations = self.automations(
            thisMac: client,
            environment: environment,
            runner: runner,
            connections: connections
        )
        var services = StoreServices(
            git: MachineGit(git: git, workspaceSettings: HostWorkspaceSettings(client: client)),
            worktrees: environment.worktrees(
                git: git,
                workspaceSettings: HostWorkspaceSettings(client: client),
                maker: HostWorkspaceMaker(client: client),
                scripts: HostWorkspaceMaker(client: client),
                remover: HostWorkspaceMaker(client: client)
            ),
            adapters: adapters,
            hookServer: LocalHookServer(receiver: hooks),
            sessions: HostSessionStore(client: client, failed: ThisMacHost.failed),
            settings: settings,
            appState: appState,
            notifier: environment.notifier(playSound: playSound),
            fileWatcher: watcher,
            folderWatcher: HostFolderWatcher(client: client),
            files: ThisMacHost.fileProbe(of: client),
            agentFiles: HostAgentFiles(client: client),
            environment: ProcessInfo.processInfo.environment,
            playSound: playSound,
            // Without its .zshenv, a zsh pointed at the folder would skip the user's rc files.
            shellIntegration: integrationReady ? integration : nil,
            inventory: HostWorktrees(client: client),
            occupancy: HostWorktrees(client: client),
            flowStore: FileFlowStore(
                folder: folder,
                watcher: watcher,
                oldFlows: agents.values.lazy.compactMap(\.oldFlows).first,
                trash: environment.flowTrash
            ),
            flowPlugins: MacFlowPlugins(folder: folder),
            backlog: HostBacklogStorage(client: client, failed: ThisMacHost.failed),
            preferences: HostProjectPreferences(client: client, failed: ThisMacHost.failed),
            commandLines: DarwinProcessTable(),
            leftBehind: HostWorktrees(client: client),
            asksFirstWorkspaceSetup: true,
            workspaceRuns: HostWorkspaceRunLog(client: client, failed: ThisMacHost.failed),
            supportFolder: folder.url,
            agents: adapters.agents.registry,
            createFolder: { try FolderMaker().make(at: $0) },
            automations: automations
        )
        services.connectionsSource = KeychainConnectionsSource(config: connections.config)
        services.agentProxy = AgentProxyServices(
            keychain: environment.proxyKeychain,
            settings: agents.compactMapValues(\.proxySettings),
            check: { [definitions = adapters.agents] proxy, agents in
                await MacAgentProxy.check(proxy, for: agents.compactMap { definitions[$0] }, runner: runner)
            },
            environment: services.environment
        )
        services.thisMacMoveAgents = agents.compactMapValues(\.moveAgent)
        return services
    }

    private static func installed(_ integration: ShellIntegration) -> Bool {
        do {
            try integration.installShellFiles()
            return true
        } catch {
            shellLog.error("Shell integration files not written", error: error)
            return false
        }
    }

    private static func automations(
        thisMac client: HostClient,
        environment: LaunchEnvironment,
        runner: SystemProcessRunner,
        connections: ConnectionServices
    ) -> AutomationServices {
        let folder = environment.folder
        let isFromApp = BackgroundCommands.isFromApp
        let usesStandardFolder = folder.isStandard
        let agent = AutomationLaunchAgent(
            bundleID: Bundle.main.bundleIdentifier ?? "dev.drakkar",
            launchAgents: environment.home.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory),
            program: BackgroundCommands.program,
            control: SystemLaunchControl(processes: runner)
        )
        return AutomationAssembly.services(
            folder: folder,
            thisMac: client,
            home: environment.home,
            connections: connections,
            job: AutomationAssembly.Job(
                agent: agent,
                program: BackgroundCommands.program,
                processes: runner,
                ownsJob: isFromApp && usesStandardFolder,
                isFromApp: isFromApp,
                usesStandardFolder: usesStandardFolder
            ),
            openInBrowser: environment.openInBrowser { url in await MainActor.run { NSWorkspace.shared.open(url) } }
        )
    }

    /// Review's services: the files of working copies and their rollback on the host of their machine.
    static func reviewServices(thisMac client: HostClient) -> ReviewServices {
        let files = HostProjectFiles(client: client, failed: ThisMacHost.failed)
        let blocks = HostBlockRollbacker(client: client)
        return ReviewServices(
            trash: { try await files.serving($1).trash($0) },
            readFile: { try await files.serving($1).contents(of: $0) },
            fileSize: { try await files.serving($1).size(of: $0) },
            rollBackBlocks: { try await blocks.rollBack($0) },
            details: HostGitClient(client: client),
            notes: HostReviewNotesStore(client: client, failed: ThisMacHost.failed)
        )
    }

    static func fileServices(
        locator: LanguageServerLocator,
        files: HostProjectFiles,
        machine: HostLanguageServers
    ) -> FilesServices {
        FilesServices(
            files: files,
            languageServers: { root in
                LanguageServerPool(
                    repositoryRoot: root.path(percentEncoded: false),
                    locator: locator,
                    machine: machine,
                    files: files
                )
            }
        )
    }

    static func projectList(of mac: Launched, environment: LaunchEnvironment) -> WelcomeStore {
        let store = mac.store
        return WelcomeStore(
            app: store,
            finder: HostProjectFinder(
                client: mac.host.client,
                worktreesRoot: { @MainActor [store, environment] in
                    store.settings.worktreesRoot(home: environment.home)
                },
                failed: ThisMacHost.failed
            ),
            home: environment.home
        )
    }
}
