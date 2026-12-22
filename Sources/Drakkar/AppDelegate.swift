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
import DrakkarTerminal
import DrakkarUI

/// Composition root: creates services and stores, opens windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = DrakkarLog(.app)
    private var store: AppStore?
    private var coordinator: WindowCoordinator?
    private var badge: ObservationLoop?
    private var filesProvider: FilesWorkAreaProvider?
    /// The copies of servers' videos the Files players play.
    private let videoCopies = TemporaryVideos()
    private var screens: AppScreens?
    private var updates: AppUpdates?
    /// Sparkle, for a build with a version outside a harness: a build from source is never updated.
    private var sparkle: SparkleUpdater?
    /// The only window of a launch that stopped at the data of a newer Drakkar.
    private var updateRequired: UpdateRequiredWindow?
    private var review: ReviewCoordinator?
    /// This Drakkar's hold on its data folder, kept until it quits.
    private var instance: InstanceLock?
    /// The mark of this run, ended at a clean quit (``AppLog/beginRun(of:)``).
    private var runMarker: RunMarker?
    private var channel: InstanceChannel?
    /// Folders asked for before the windows were restored: the command line, Finder, a later launch.
    private var requestedFolders: [URL] = []
    /// True once the saved windows are restored: folders asked for from then on open at once.
    private(set) var launched = false
    /// The Drakkar this launch hands over to and gives way to while it quits.
    private var handingOver: NSRunningApplication?
    /// Requested folders still opening: Welcome waits for them.
    private var openingRequests = 0
    /// Whether the app activates once the user came to it, set while a launch for a task keeps it behind.
    private var activatesAppOnceActive: Bool?
    #if DEBUG
        /// Keeps a scenario run out of App Nap for as long as it runs.
        private var scenarioActivity: NSObjectProtocol?
    #endif
    /// The way from the menu and windows to the parts of the app, installed once `launch` made them all.
    let hooks = WindowHooks()
    /// Plays notification sounds, and the one picked in Settings › Notifications.
    private let sounds = NotificationSoundPlayer()
    /// Commit, branch actions and the Git log; made with the stores, on this Mac's git.
    private var git: GitFeature?
    /// The servers of the machine list, their screens and their ssh.
    private var servers: ServerWiring?
    /// The terminals of the sessions on servers in panes.
    private var serverTerminals: AttachedTerminals?
    /// This Mac's host, which the quit stops once the machines let go of it.
    private var thisMacEngine: HostEngine?
    /// Why this Mac is kept awake now, for Settings › General.
    private var settingsAwake: SettingsAwake?
    private var connectionsSync: SettingsConnectionsSync?
    private var automationMachines: SettingsAutomationMachines?
    /// Set by a scenario that launches the app again: a quit saves and stops everything as ever, then runs this
    /// instead of ending the process, which the scenario ends itself once its report is written.
    var quitFinished: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.launched()
        // Before libghostty spawns anything: terminals inherit this process environment.
        SessionEnvironment.scrubProcess()
        let folder = Self.supportFolder()
        #if DEBUG
            let harness = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS"]
        #else
            // Harnesses and scenarios are not in a release build: the variable must not skip the folder's lock.
            let harness: String? = nil
        #endif
        // A harness keeps its state in scratch folders and may run beside the user's Drakkar.
        if harness == nil, !holdSupportFolder(folder) { return }
        start(folder: folder, harness: harness)
    }

    /// Starts the menu and the terminal, then a harness or the app itself.
    private func start(folder: AppSupportFolder, harness: String?) {
        BundledFonts.register()
        Task { [videoCopies] in await videoCopies.removeLeftovers() }
        guard let resources = Self.ghosttyResources() else {
            log.fault("Ghostty resources not found")
            TerminalStartAlert.showAndQuit(.resourcesMissing)
            return
        }
        if harness == nil, !AppUpdates.isLocalBuild(Self.version) { sparkle = SparkleUpdater() }
        var checksForUpdates = sparkle != nil
        #if DEBUG
            // A scenario may play an update with a stand-in updater.
            if harness == ScenarioRun.harness { checksForUpdates = true }
        #endif
        NSApp.mainMenu = MainMenu.make(checksForUpdates: checksForUpdates)
        #if DEBUG
            if harness == ScenarioRun.harness {
                runScenario(resources: resources)
                return
            }
            if let harness {
                guard let terminalApp = startTerminal(resources: resources, drawsCoveredWindows: true) else { return }
                Self.scaleInterface(fontSize: nil)
                // A harness that did not open quits: the app itself would run on the user's real state.
                guard Harnesses.show(harness, terminalApp: terminalApp) else {
                    NSApp.terminate(nil)
                    return
                }
                NSApp.activate()
                return
            }
        #endif
        let environment = LaunchEnvironment.user(folder: folder)
        if stopsForNewerData(environment) { return }
        let settingsStore = FileSettingsStore(folder: folder)
        Task {
            // Before any service, terminal or language server starts: children inherit this environment.
            await ShellEnvironment.load()
            guard let terminalApp = startTerminal(resources: resources, drawsCoveredWindows: false) else { return }
            let settings = await settingsStore.load()
            // Before any window or model is built: they read the interface sizes as they are made.
            Self.scaleInterface(fontSize: settings.interfaceFontSize)
            launch(
                terminalApp: terminalApp,
                settingsStore: settingsStore,
                keepAwake: settings.keepAwakeWhileWorking,
                environment: environment
            )
        }
    }

    /// Starts libghostty, or shows why it cannot start and quits.
    ///
    /// Call it after the last change to this process's environment: libghostty keeps reading the environment block
    /// `ghostty_init` found, and `setenv` frees that block when the variables outgrow it.
    ///
    /// - Parameters:
    ///   - resources: Ghostty's resources folder.
    ///   - drawsCoveredWindows: True for scenarios and harnesses, which run behind the user's apps.
    /// - Returns: The terminal app; `nil` when it did not start.
    private func startTerminal(resources: URL, drawsCoveredWindows: Bool) -> TerminalApp? {
        do {
            let terminalApp = try TerminalApp(
                configuration: TerminalConfiguration(settings: Settings()),
                resourcesDirectory: resources
            )
            terminalApp.drawsCoveredWindows = drawsCoveredWindows
            return terminalApp
        } catch {
            log.fault("Terminal failed to start", error: error)
            TerminalStartAlert.showAndQuit(.engine(error))
            return nil
        }
    }

    #if DEBUG
        /// Runs the end-to-end scenario `DRAKKAR_SCENARIO` on the app as
        /// ``launch(terminalApp:settingsStore:environment:)`` builds it, everything under the scenario's root; exits
        /// with 1 when it cannot run.
        ///
        /// It holds its own data folder under the scenario's root and listens there for later launches, as
        /// the user's launch does: it never meets the user's Drakkar.
        private func runScenario(resources: URL) {
            // The FAIL line says why; a run that did not start must not look like a pass.
            guard let run = ScenarioRun.requested(), let lock = run.holdFolder() else { ScenarioRun.quit(1) }
            // Never active and under the user's windows, the run would go into App Nap once they cover it whole: its
            // timers then fire tens of seconds late, and a step's wait outlasts its own limit many times over.
            scenarioActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Scenario run"
            )
            if !run.environment.activatesApp {
                hooks.activatesApp = false
                ScenarioActivation.watchRequests()
                ScenarioWindowLevels.keepBehind()
            }
            // The scenario's own log file, beside its data: the user's stays the user's.
            AppLog.install(folder: run.environment.folder)
            hold(lock, folder: run.environment.folder)
            // Before the shell environment is read: the resolving shell and every pane inherit it.
            for (name, value) in run.environment.processVariables { setenv(name, value, 1) }
            if stopsForNewerData(run.environment), let window = updateRequired?.window {
                let played = run.environment.playedUpdates?.updater as? PlayedUpdater
                let app = ScenarioApp(delegate: self, updateRequired: window, playedUpdater: played)
                Task { await run.perform(on: app) }
                return
            }
            Task {
                await ShellEnvironment.load()
                guard let terminalApp = startTerminal(resources: resources, drawsCoveredWindows: true) else { return }
                let environment = run.environment
                let settingsStore = FileSettingsStore(folder: environment.folder)
                let saved = await settingsStore.load()
                Self.scaleInterface(fontSize: run.scenario.interfaceFontSize ?? saved.interfaceFontSize)
                let app = launch(
                    terminalApp: terminalApp,
                    settingsStore: settingsStore,
                    keepAwake: saved.keepAwakeWhileWorking,
                    environment: environment
                )
                let played = environment.playedUpdates?.updater as? PlayedUpdater
                await run.perform(
                    on: ScenarioApp(
                        delegate: self,
                        launched: app,
                        playedUpdater: played,
                        browser: environment.browser,
                        keychain: environment.connectionsKeychain
                    )
                )
            }
        }
    #endif

    /// Draws the interface of this run at `fontSize`, or at `DRAKKAR_INTERFACE_FONT_SIZE` in a debug
    /// build, so harnesses can show any size; a harness without the variable draws at the base size.
    private static func scaleInterface(fontSize: Double?) {
        #if DEBUG
            if let raw = ProcessInfo.processInfo.environment["DRAKKAR_INTERFACE_FONT_SIZE"], let size = Double(raw) {
                InterfaceScale.set(fontSize: size)
                return
            }
        #endif
        if let fontSize { InterfaceScale.set(fontSize: fontSize) }
    }

    /// Creates the stores and windows and restores the saved projects.
    ///
    /// - Returns: The stores and terminals it made, which a scenario drives.
    @discardableResult
    private func launch(
        terminalApp: TerminalApp,
        settingsStore: FileSettingsStore,
        keepAwake: Bool,
        environment: LaunchEnvironment
    ) -> LaunchedApp {
        let folder = environment.folder
        keepBehindIfWokenForTask(folder: folder)
        let build = Self.build
        // Before anything writes state.json: until both parts are in the host's files, it is their only copy.
        let appState = FileAppStateStore(folder: folder, keepsFile: !ThisMacHost.takeFromAppState(in: folder))
        let locator = environment.languageServerLocator
        // One for the app: the engine's agents, the window and the automations' files reach the same Keychain moves.
        let connections = ConnectionServices(
            folder: folder,
            keychain: environment.connectionsKeychain,
            client: MCPClient(clientVersion: Self.version),
            processes: SystemProcessRunner()
        )
        let (thisMac, thisMacHooks) = Self.makeThisMacEngine(
            hostId: HostID(rawValue: FileMachineList.thisMacId(in: folder)),
            build: build,
            trash: environment.gitTrash,
            storage: ThisMacHost.storage(in: folder),
            claude: environment.claudeFolders,
            home: environment.home,
            languageServers: Self.languageServerSetup(locator),
            // From the start: this Mac's agents keep it awake before the windows send the setting.
            keepAwake: keepAwake,
            connections: MacConnectionsBook(
                services: connections,
                folder: folder,
                removesLeftValues: folder.isStandard
            ),
            automations: MacAutomationParts.make(
                folder: folder,
                connections: connections.config,
                trash: environment.flowTrash,
                banners: { _ in },
                settings: { [settingsStore] in await settingsStore.load() },
                proxyKeychain: environment.proxyKeychain.refusingDialogs(),
                headlessClaude: environment.headlessClaude
            ),
            ask: MacAskParts.make(
                settings: { [settingsStore] in await settingsStore.load() },
                proxyKeychain: environment.proxyKeychain.refusingDialogs(),
                claude: environment.claudeFolders,
                headlessClaude: environment.headlessClaude
            )
        )
        thisMacEngine = thisMacHooks.engine
        let thisMacGit = HostGitClient(client: thisMac.client)
        let thisMacFiles = HostProjectFiles(client: thisMac.client, failed: ThisMacHost.failed)
        let thisMacClaude = ThisMacClaude(environment: environment)
        var services = Self.makeServices(
            environment: environment,
            claude: thisMacClaude,
            settings: settingsStore,
            sounds: sounds,
            appState: appState,
            thisMac: (thisMac.client, thisMacHooks),
            connections: connections
        )
        let serverTerminals = AttachedTerminals(helper: AttachedTerminals.bundledHelper, directory: environment.home)
        services.serverParts = { server in ServerPlaceParts.parts(of: server, locator: locator) }
        services.serverTerminals = serverTerminals
        services.machineCache = FileMachineCache(folder: folder)
        self.serverTerminals = serverTerminals
        let store = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        let git = GitFeature(
            services: GitScreenServices(details: thisMacGit, files: thisMacFiles),
            hooks: hooks,
            dialogGrace: environment.dialogGrace
        )
        self.git = git
        let pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        let sessions = SessionsMode()
        let welcome = WelcomeStore(
            app: store,
            finder: HostProjectFinder(
                client: thisMac.client,
                worktreesRoot: { @MainActor [store, environment] in
                    store.settings.worktreesRoot(home: environment.home)
                },
                failed: ThisMacHost.failed
            ),
            home: environment.home
        )
        let coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks, projectList: welcome)
        let servers = ServerWiring.make(
            store: store,
            build: build,
            environment: environment,
            thisMacClaude: thisMacClaude,
            git: thisMacGit
        ) { form in
            let card = MachineCard.of(form)
            // The app may have gone behind meanwhile, as ssh takes its time: then the card goes over Settings while
            // the user works there, as its notices do, else over the front window, where the user finds it on coming
            // back, rather than nowhere.
            let settings =
                store.appWindows.isSettingsInFront
                ? NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController } : nil
            let front = NSApp.orderedWindows.first { $0.isVisible && !($0 is NSPanel) }
            guard let window = NSApp.keyWindow ?? settings ?? front ?? NSApp.mainWindow else { return card }
            if NSApp.keyWindow == nil {
                let kind = window.windowController.map { "\(type(of: $0))" } ?? "\(type(of: window))"
                DrakkarLog(.machines)
                    .notice("A card of the machines goes over \(kind): the app is behind")
            }
            card.show(in: window)
            return card
        }
        self.servers = servers
        if let broker = servers?.broker { Task { await serverTerminals.use(broker) } }
        let machines = servers?.machines
        sessions.machines = machines?.marks
        let places = machines == nil ? nil : servers?.places
        var machineSheets: MachineSheets?
        if let places {
            places.windows = hooks
            machineSheets = MachineSheets(
                moveTargets: { [weak places] project, workspace in
                    places?.moveTargets(of: workspace, in: project) ?? []
                },
                move: { [weak places] project, workspace, machine in
                    places?.moveSheet(of: workspace, in: project, to: machine)
                },
                runningMove: { [weak places] path in places?.runningMove(of: path) },
                openFolder: { [weak places] machine in places?.openFolder(on: machine) }
            )
        }
        let thisMacServers = HostLanguageServers(client: thisMac.client)
        let files = makeFiles(locator: locator, files: thisMacFiles, machine: thisMacServers)
        machines?.windows = self
        store.appNotices.machineRestarts = self
        store.agentRuns.paneTerminals = pool
        let reviews = ReviewCenter(services: Self.makeReviewServices(thisMac: thisMac.client), app: store)
        store.reviews = reviews
        let review = ReviewCoordinator(center: reviews, pool: pool, hooks: hooks)
        self.review = review
        let (updater, version) = environment.updater(sparkle: sparkle, version: Self.version)
        let updates = AppUpdates(updater: updater, currentVersion: version, app: store)
        store.appNotices.updates = updates
        let screens = AppScreens(
            store: store,
            updates: updates,
            terminalApp: terminalApp,
            languages: LanguageServersStore(
                scanner: SystemLanguageServerScanner(locator: locator, machine: thisMacServers)
            ),
            settingsPath: Self.displayPath(folder.file("settings.json")),
            settingsActions: SettingsAppActions(
                installInTerminal: { [weak coordinator] command in coordinator?.installInTerminal(command) },
                showInstallPane: { [weak coordinator] in coordinator?.showInstallPane() },
                playSound: environment.playSound { [sounds] in sounds.play($0) }
            ),
            version: version
        )
        #if DEBUG
            screens.settingsModel.shownPath = environment.officialLook?.shown
        #endif
        screens.settingsModel.shells = InstalledShells.onThisMac()
        screens.settingsModel.flowsFolder = folder.url.appending(
            path: FileFlowStore.folderName,
            directoryHint: .isDirectory
        )
        screens.settingsModel.automationsFolder = folder.url.appending(path: "automations", directoryHint: .isDirectory)
        hooks.install(
            WindowParts(
                review: review,
                git: git,
                sessions: sessions,
                files: files,
                reviewMode: review.mode,
                backlog: BacklogMode(hooks: hooks),
                tabContent: git.tabContent,
                windows: coordinator,
                app: self,
                machines: machines?.marks,
                machineSheets: machineSheets,
                machineBell: machines?.bell,
                places: places
            )
        )
        coordinator.welcome = WelcomeWindowController(
            welcome: welcome,
            app: store,
            version: version,
            openFolder: { [weak coordinator] in coordinator?.openFolder() },
            openSettings: { [weak screens] in screens?.openSettings(page: nil) },
            machines: machines?.model
        )
        coordinator.welcome?.onOpenOnServer = machineSheets?.openFolder
        screens.settingsModel.machines = machines?.model
        let settingsAwake = SettingsAwake(app: store, settings: screens.settingsModel)
        settingsAwake.start()
        self.settingsAwake = settingsAwake
        if let machines, let runner = store.connectionsSync {
            let connectionsSync = SettingsConnectionsSync(
                machines: machines,
                runner: runner,
                settings: screens.settingsModel
            ) { [weak store] root in
                let url = URL(filePath: root, directoryHint: .isDirectory)
                return store?.knownProjects.knownProject(at: url)?.name ?? url.lastPathComponent
            }
            connectionsSync.start()
            self.connectionsSync = connectionsSync
        }
        if let machines {
            let automationMachines = SettingsAutomationMachines(
                app: store,
                machines: machines,
                settings: screens.settingsModel
            ) { [weak places = servers?.places] machine, project in
                places?.openShell(on: machine, project: project) ?? false
            }
            automationMachines.start()
            self.automationMachines = automationMachines
        }
        coordinator.welcome?.onWorkspaceSettings = { [weak welcome, weak coordinator] root in
            Task {
                guard let project = await welcome?.projectForSettings(root) else { return }
                // The window of a project that was just opened appears on the next observation pass.
                await Task.yield()
                coordinator?.openWorkspaceSettings(for: project)
            }
        }
        self.store = store
        self.coordinator = coordinator
        self.screens = screens
        self.updates = updates
        coordinator.start()
        coordinator.scratch?.machine = servers?.scratch.model
        followDockBadge(store)
        let launchDirectory = requestedFolders.isEmpty ? Self.currentDirectory : nil
        Task {
            // Before any server connects: the masters an earlier run left signed in go first.
            await servers?.closeLeftBehind()
            // The terminals restored with the windows must start with the user's cursor and fonts,
            // and the shell features they launch with stay with them; `start()` applies them at once.
            await store.start(launchDirectory: launchDirectory, settingsLoaded: { screens.start() })
            launched = true
            let folders = requestedFolders
            requestedFolders = []
            if !folders.isEmpty { await openRequested(folders, in: store) }
            if environment.checksForUpdates { updates.start() }
        }
        hooks.activateApp()
        return LaunchedApp(
            store: store,
            pool: pool,
            terminalApp: terminalApp,
            coordinator: coordinator,
            files: filesProvider,
            thisMac: thisMacHooks
        )
    }

    /// Stops the launch at data a newer Drakkar wrote, before anything reads or writes the data; only the folder's
    /// lock and the run's mark in the log come first.
    ///
    /// It shows the window that updates Drakkar instead; otherwise it records this version as the last launched. A
    /// build from source does neither.
    ///
    /// - Returns: True when the launch stopped.
    private func stopsForNewerData(_ environment: LaunchEnvironment) -> Bool {
        let (updater, version) = environment.updater(sparkle: sparkle, version: Self.version)
        let last = LastDrakkar(folder: environment.folder)
        guard last.stopsLaunch(of: version) else {
            last.record(version)
            return false
        }
        log.notice("A newer Drakkar's data: the launch stops", detail: version)
        Self.scaleInterface(fontSize: nil)
        let window = UpdateRequiredWindow(
            model: UpdateRequired(updater: updater, currentVersion: version),
            dataPath: Self.displayPath(environment.folder.url)
        )
        window.show(activating: environment.activatesApp)
        updateRequired = window
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Keeps the app from taking the screen after a background program woke it with `open -g` for a task, until the
    /// user comes to it.
    private func keepBehindIfWokenForTask(folder: AppSupportFolder) {
        let wokenForTask = AutomationRequestFolder(folder: folder.url).pending().contains { request in
            if case .startTask = request.action { return true }
            return false
        }
        guard wokenForTask else { return }
        activatesAppOnceActive = hooks.activatesApp
        hooks.activatesApp = false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Launch Services makes a launch from Finder or the Dock active only after it finished launching.
        if let handingOver { NSApp.yieldActivation(to: handingOver) }
        if let activatesAppOnceActive {
            hooks.activatesApp = activatesAppOnceActive
            self.activatesAppOnceActive = nil
        }
        store?.appWindows.isActive = true
        store?.appNotices.refreshNotifications()
    }

    func applicationDidResignActive(_ notification: Notification) {
        store?.appWindows.isActive = false
    }

    func applicationWillTerminate(_ notification: Notification) {
        log.notice("Drakkar quits")
        runMarker?.end()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store != nil else { return .terminateNow }
        // Edits in Workspace settings first, then the questions of the whole app.
        let decision =
            screens?.confirmQuit(asking: coordinator?.quitQuestions ?? []) { [weak self] quit in
                if quit {
                    self?.finish(sender)
                } else {
                    self?.updates?.restartRefused()
                    sender.reply(toApplicationShouldTerminate: false)
                }
            } ?? .quit
        switch decision {
        case .stay:
            updates?.restartRefused()
            return .terminateCancel
        case .quit:
            finish(sender)
            return .terminateLater
        case .asking:
            return .terminateLater
        }
    }

    /// Saves editor tabs and the state, then lets the app quit.
    private func finish(_ sender: NSApplication) {
        let services = quitServices()
        Task { [filesProvider, updates, services, quitFinished, runMarker] in
            // Editor tabs first: unsaved edits are saved, or the user says what to do with them.
            if let files = filesProvider, !(await files.prepareToQuit()) {
                updates?.restartRefused()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await services.stop()
            if let quitFinished {
                // Saved and stopped as at a quit: the run ended cleanly, though the process goes on.
                runMarker?.end()
                quitFinished()
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
    }

    /// What quitting stops, in order: the app's own services around the store's part.
    private func quitServices() -> ServiceGroup {
        let (store, updates, channel, servers, serverTerminals) = (store, updates, channel, servers, serverTerminals)
        let engine = thisMacEngine
        let stop = ServiceGroup.Wait.ownWork
        let machineStop = ServiceGroup.Wait.processes
        return ServiceGroup(
            [
                // A launch from now on must not hand its folders to a Drakkar that is going away; it waits for the
                // folder instead.
                ServiceGroup.Entry("the launch channel", waits: stop) { channel?.stop() },
                ServiceGroup.Entry("updates", waits: stop) { await updates?.stop() },
                ServiceGroup.Entry("the machine screens", waits: machineStop) { await servers?.stop() },
            ]
                + (store?.quitServices ?? [])
                + [
                    // Each step of its own has its limit; a write of the user's data waits to its end.
                    // It stops the connections' servers of the panes' agents too.
                    ServiceGroup.Entry("this Mac's engine", waits: .toEnd) { await engine?.stop() },
                    ServiceGroup.Entry("the servers' terminals", waits: machineStop) { await serverTerminals?.stop() },
                    ServiceGroup.Entry("the servers' ssh", waits: machineStop) { await servers?.leave() },
                ]
        )
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        let folders = urls.filter(\.isFileURL)
        guard launched else {
            requestedFolders += folders
            return
        }
        open(folders)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // macOS counts the Scratch window as a visible one, though no project can be opened from it.
        let hasNoOtherWindow = !flag || store?.scratch.isShown == true
        if hasNoOtherWindow, openingRequests == 0, store?.appWindows.windows.isEmpty == true {
            coordinator?.showWelcome()
        }
        return true
    }

    // MARK: - Menu commands handled by the app

    @objc func openFolder(_ sender: Any?) {
        coordinator?.openFolder()
    }

    @objc func openSettings(_ sender: Any?) {
        hooks.perform(.openSettings(page: nil))
    }

    @objc func showAbout(_ sender: Any?) {
        screens?.showAbout()
    }

    /// Opens the update window on a check, or on the update in hand.
    @objc func checkForUpdates(_ sender: Any?) {
        updates?.checkForUpdates()
    }

    /// Shows or hides the Scratch window (⌘J), from every window of the app.
    @objc func toggleScratch(_ sender: Any?) {
        store?.scratch.toggle()
    }

    // MARK: - One Drakkar per data folder

    /// Takes the data folder for this Drakkar; when another one holds it, hands that one the folders
    /// of this launch, brings it forward and quits.
    ///
    /// - Returns: `false` when this launch quits.
    private func holdSupportFolder(_ folder: AppSupportFolder) -> Bool {
        requestedFolders += LaunchArguments.paths(in: CommandLine.arguments, currentDirectory: Self.currentDirectory)
        let claim: InstanceLock.Claim
        do {
            claim = try InstanceLock.claim(folder)
        } catch {
            // Better a second Drakkar than none at all.
            log.error("Data folder not held", error: error)
            return true
        }
        switch claim {
        case .owner(let lock):
            hold(lock, folder: folder)
            return true
        case .taken(let pid):
            handOver(to: pid, folder: folder)
            return false
        }
    }

    private func hold(_ lock: InstanceLock, folder: AppSupportFolder) {
        instance = lock
        // Only the Drakkar that holds the folder marks its run: a launch that hands over would find the holder's.
        runMarker = AppLog.beginRun(of: folder)
        listenForLaunches(in: folder, holding: lock)
    }

    private func handOver(to pid: pid_t?, folder: AppSupportFolder) {
        log.notice("Data folder held by pid \(pid ?? 0); handing this launch over")
        let running = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        handingOver = running
        // macOS brings an app forward only when the active one gives way to it.
        if let running, NSApp.isActive { NSApp.yieldActivation(to: running) }
        let request = LaunchRequest(folders: requestedFolders.map { $0.path(percentEncoded: false) })
        Task {
            var claimed: InstanceLock?
            do {
                try await InstanceChannel.send(request, to: folder, waitingUpTo: .seconds(5))
            } catch {
                log.error("Launch not handed over", error: error)
                // A holder that was quitting has let the folder go by now: this launch carries on.
                if case .owner(let lock)? = try? InstanceLock.claim(folder) { claimed = lock }
            }
            let holderRunning = running.map { !$0.isTerminated } ?? false
            switch LaunchHandover.next(holderRunning: holderRunning, claimedFolder: claimed != nil) {
            case .startHere:
                guard let claimed else { break }
                handingOver = nil
                hold(claimed, folder: folder)
                start(folder: folder, harness: nil)
                return
            case .bringForwardAndQuit:
                if let running { await bringForward(running, folders: request.folders) }
            case .quit:
                break
            }
            NSApp.terminate(nil)
        }
    }

    /// Brings `running` forward through Launch Services, which does so even for a launch that never was
    /// active, such as one from a terminal. `activate()`, the holder's own included, is only a request,
    /// which macOS grants only while this launch is active and gives way to it (``handOver(to:folder:)``).
    ///
    /// Should the holder quit just before, Launch Services starts a Drakkar in its place: with this
    /// launch's environment and `folders` it runs as this launch would have, on the same data folder.
    private func bringForward(_ running: NSRunningApplication, folders: [String]) async {
        guard !running.isTerminated else { return }
        guard let bundle = LaunchHandover.bundleToOpen(holderBundle: running.bundleURL) else {
            if !running.activate() { log.notice("Running Drakkar not brought forward") }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // Another copy of Drakkar that runs holds another data folder.
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = folders
        configuration.environment = ProcessInfo.processInfo.environment
        do {
            _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        } catch {
            log.error("Running Drakkar not brought forward", error: error)
        }
    }

    private func listenForLaunches(in folder: AppSupportFolder, holding lock: InstanceLock) {
        let channel: InstanceChannel
        do {
            channel = try InstanceChannel.listen(in: folder, holding: lock)
        } catch {
            log.error("Later launches not heard", error: error)
            return
        }
        self.channel = channel
        Task { [weak self, requests = channel.requests] in
            for await request in requests {
                self?.handle(request)
            }
        }
    }

    private func handle(_ request: LaunchRequest) {
        let folders = request.folders.compactMap { URL(absolutePath: $0, isDirectory: true) }
        guard launched else {
            requestedFolders += folders
            hooks.activateApp()
            return
        }
        open(folders)
    }

    /// Opens `folders` as projects and brings the app forward; with nothing opened and no window,
    /// Welcome comes forward, as on a Dock click.
    private func open(_ folders: [URL]) {
        hooks.activateApp()
        guard let store else { return }
        Task { await openRequested(folders, in: store) }
    }

    private func openRequested(_ folders: [URL], in store: AppStore) async {
        openingRequests += 1
        await store.openRequested(folders)
        openingRequests -= 1
        if openingRequests == 0, store.appWindows.windows.isEmpty { coordinator?.showWelcome() }
    }

    // MARK: - Composition

    /// The files: the tree of the Files panel, the editor of file tabs with language servers, Open file and Find in files.
    private func makeFiles(
        locator: LanguageServerLocator,
        files: HostProjectFiles,
        machine: HostLanguageServers
    ) -> FilesWorkAreaProvider {
        let provider = FilesWorkAreaProvider(
            services: FilesServices(
                files: files,
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: locator,
                        machine: machine,
                        files: files
                    )
                }
            ),
            videoCopies: videoCopies,
            hooks: hooks
        )
        filesProvider = provider
        return provider
    }

    private nonisolated static let shellLog = DrakkarLog(.terminal)

    private static func makeServices(  // swiftlint:disable:this function_parameter_count - parts made once in launch
        environment: LaunchEnvironment,
        claude thisMacClaude: ThisMacClaude,
        settings: FileSettingsStore,
        sounds: NotificationSoundPlayer,
        appState: FileAppStateStore,
        thisMac: (client: HostClient, hooks: EngineHooks),
        connections: ConnectionServices
    ) -> StoreServices {
        let (client, hooks) = thisMac
        let git = HostGitClient(client: client)
        let folder = environment.folder
        let home = environment.home
        // A scenario's claude typed in a shell is its stand-in, whatever claude is on PATH.
        let shellClaude = environment.fakeClaude
        let runner = thisMacClaude.runner
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
        let integration = ShellIntegration(folder: folder)
        let integrationReady: Bool
        do {
            try integration.installShellFiles()
            integrationReady = true
        } catch {
            integrationReady = false
            shellLog.error("Shell integration files not written", error: error)
        }
        let play = environment.playSound { sounds.play($0) }
        let playSound: @Sendable (NotificationSound) -> Void = { sound in
            Task { @MainActor in play(sound) }
        }
        let claudeLocator = thisMacClaude.locator
        let adapters = AgentAdapterSet([
            ClaudeAdapter(
                locator: claudeLocator,
                writeHookFiles: { endpoint, env in
                    try ThisMacHost.writeAgentFiles(
                        for: endpoint,
                        in: folder,
                        shim: integration,
                        home: home,
                        claude: shellClaude,
                        env: env
                    )
                },
                userSettings: { ClaudeSettingsEnvironment.variables(environment: $0) }
            )
        ])
        let automations = makeAutomationServices(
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
            environment: thisMacClaude.agentEnvironment,
            playSound: playSound,
            // Without its .zshenv, a zsh pointed at the folder would skip the user's rc files.
            shellIntegration: integrationReady ? integration : nil,
            inventory: HostWorktrees(client: client),
            occupancy: HostWorktrees(client: client),
            flowStore: FileFlowStore(folder: folder, watcher: watcher, trash: environment.flowTrash),
            flowPlugins: ClaudeFlowPlugins(folder: folder) { await hooks.engine.useFlowHookURL($0) },
            flowImports: FlowPluginImporter(folder: folder, git: git, claudeHome: environment.claudeFolders.root),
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
        let claudeHome = environment.claudeFolders
        services.agentProxy = AgentProxyServices(
            keychain: environment.proxyKeychain,
            claudeFolder: claudeHome.root,
            readClaudeSettings: { await claudeHome.settingsData() },
            check: { await MacAgentProxy.check($0, probe: .claude, runner: runner) },
            environment: services.environment
        )
        // A move to or from this Mac checks and updates the claude its agents start, its download through This Mac's
        // proxy.
        services.thisMacMoveAgent = { kind, path, proxy in
            guard kind == .claude else { return nil }
            return LocalClaude(thisMacClaude.installation(configuredPath: path, proxy: proxy))
        }
        return services
    }

    /// This Mac's host: its engine runs in the app on the macOS platform and is reached in memory.
    ///
    /// - Parameters:
    ///   - hostId: This Mac's id, the same on every launch of the app (`machines.json`); a harness's own otherwise.
    ///   - build: The app's build, which the host runs too.
    ///   - trash: Where the host's git moves what a conflict's choice removes: the Finder's Trash, or a
    ///     scenario's own.
    ///   - storage: Where the host keeps the projects' backlogs, Review's notes and preferences.
    ///   - claude: The folder of Claude Code whose sessions and running processes the host reads.
    ///   - home: The home folder the agents' rules of where their copies live start from.
    ///   - languageServers: Where the host finds the editors' language servers.
    ///   - ask: What answers questions about the code of this Mac's copies; `nil` for none.
    /// - Returns: The host, for ``AppStore``.
    static func makeThisMac(
        hostId: HostID = HostID(rawValue: UUID().uuidString),
        build: String = build,
        trash: @escaping DarwinPlatform.Trash,
        storage: HostStorage,
        claude: ClaudeFolders,
        home: URL,
        languageServers: LanguageServerSetup = languageServerSetup(.standard()),
        ask: AskParts? = nil
    ) -> LocalHost {
        makeThisMacEngine(
            hostId: hostId,
            build: build,
            trash: trash,
            storage: storage,
            claude: claude,
            home: home,
            languageServers: languageServers,
            ask: ask
        ).host
    }

    /// This Mac's host: its engine runs in the app on the macOS platform and is reached in memory.
    ///
    /// - Parameters:
    ///   - hostId: This Mac's id, the same on every launch of the app (`machines.json`); a harness's own otherwise.
    ///   - build: The app's build, which the host runs too.
    ///   - trash: Where the host's git moves what a conflict's choice removes: the Finder's Trash, or a
    ///     scenario's own.
    ///   - storage: Where the host keeps the projects' backlogs, Review's notes and preferences.
    ///   - claude: The folder of Claude Code whose sessions and running processes the host reads.
    ///   - home: The home folder the agents' rules of where their copies live start from.
    ///   - languageServers: Where the host finds the editors' language servers.
    ///   - keepAwake: The user's setting: keep this Mac awake while its agents and automation runs work.
    ///   - connections: The connections its agents reach; `nil` for none.
    ///   - automations: The automations whose files the host serves; `nil` for none.
    ///   - ask: What answers questions about the code of this Mac's copies; `nil` for none.
    /// - Returns: The host, for ``AppStore``, and the receiver of its agents' hooks, for the hook server.
    static func makeThisMacEngine(
        hostId: HostID = HostID(rawValue: UUID().uuidString),
        build: String = build,
        trash: @escaping DarwinPlatform.Trash,
        storage: HostStorage,
        claude: ClaudeFolders,
        home: URL,
        languageServers: LanguageServerSetup = languageServerSetup(.standard()),
        keepAwake: Bool = false,
        connections: (any ConnectionsBook)? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts? = nil
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let identity = HostEngine.Identity(hostId: hostId, build: build, version: version)
        let platform = DarwinPlatform(processes: SystemProcessRunner(), trash: trash, lid: MacLidState())
        let agent = ClaudeHostAdapter(folders: claude)
        let engine = HostEngine.userMac(
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: HostAgentAdapters([agent]),
            home: home,
            languageServers: languageServers,
            connections: connections,
            automations: automations,
            ask: ask,
            // In the app's data folder, the projects' folders named by the app's FlowSlug, as its windows name them.
            flowPlugins: storage.folder.map {
                FlowPluginSetup(root: agent.flowPluginRoot(in: $0), name: ClaudeFlowPlugins.folderName)
            },
            // The ids of the lines and sets its windows' agents add, as the windows name them.
            flowFold: FlowSlug.folded,
            keepAwake: keepAwake
        )
        engine.background.follow { await engine.followLid() }
        let host = LocalHost(
            hostId: identity.hostId,
            build: build,
            connect: { await engine.connectInMemory() }
        )
        return (host, EngineHooks(engine: engine))
    }

    /// Where this Mac's host finds the editors' language servers: the user's shell `PATH` and the folders a Dock
    /// launch lacks, the home and caches of `locator`.
    static func languageServerSetup(_ locator: LanguageServerLocator) -> LanguageServerSetup {
        LanguageServerSetup(
            home: locator.homeDirectory,
            cacheFolder: locator.cacheDirectory,
            environment: { SessionEnvironment.current },
            runtimePaths: LanguageServerSetup.macRuntimePaths,
            kegOnlyRoots: LanguageServerSetup.macKegOnlyRoots,
            processId: ProcessInfo.processInfo.processIdentifier
        )
    }

    private static func makeAutomationServices(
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

    /// The version stamped by `Scripts/package_app.sh`; `0.0.0` in `swift run`.
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// This build of the app, the one its servers' host matches: as `Scripts/package_app.sh` stamped it, or for
    /// `swift run` its version and the date of its executable.
    private static var build: String { HostBuildName.app() }

    /// `url` with `~` for the home folder, as Settings shows the settings file.
    private static func displayPath(_ url: URL) -> String {
        PathKey.tilde(url, home: .homeDirectory)
    }

    /// Review's services: the files of working copies and their rollback on the host of their machine.
    static func makeReviewServices(thisMac client: HostClient) -> ReviewServices {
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

    private static var currentDirectory: URL {
        URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    }

    /// `~/Library/Application Support/Drakkar`, or `DRAKKAR_SUPPORT_DIR` for test runs that must not
    /// touch the real settings and saved windows.
    private static func supportFolder() -> AppSupportFolder {
        .current(environment: ProcessInfo.processInfo.environment)
    }

    private func followDockBadge(_ store: AppStore) {
        badge = ObservationLoop {
            let count = store.appNotices.pendingNotifications
            NSApp.dockTile.badgeLabel = store.settings.dockBadge && count > 0 ? "\(count)" : nil
        }
    }

    /// `Contents/Resources/ghostty` in the bundle, `Vendor/ghostty-resources/ghostty` in a debug `swift run`.
    private static func ghosttyResources() -> URL? {
        var candidates = [Bundle.main.resourceURL?.appendingPathComponent("ghostty")]
        #if DEBUG
            // The build machine's checkout: a release app must never find resources outside itself.
            candidates.append(
                URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Vendor/ghostty-resources/ghostty")
            )
        #endif
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// Check for Updates… is grey until the updater runs.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(checkForUpdates(_:)) else { return true }
        return updates?.isAvailable == true
    }
}

extension AppDelegate: AppPerformer {
    func perform(_ action: AppAction) {
        switch action {
        case .openSettings(let page):
            screens?.openSettings(page: page)
        case .showFlow(let flow, let line):
            screens?.openSettings(page: SettingsPage.flows.rawValue, flow: (flow, line))
        case .installInTerminal(let project, let command):
            coordinator?.installInTerminal(command, in: project)
        }
    }
}

extension AppDelegate: MachineWindows {
    func openInTab(_ command: String) {
        coordinator?.typeInNewTab(command)
    }

    func showWelcome() {
        coordinator?.showWelcome()
    }

    func showMachines() {
        screens?.openSettings(page: SettingsPage.machines.rawValue)
    }
}

extension AppDelegate: MachineRestartDelegate {
    func sessionsEnded(withMachine host: HostID, panes: [(store: ProjectStore, tab: TabModel)], at: Date) {
        guard let store else { return }
        MachineNews.tellRestart(of: host, panes: panes, at: at, in: store)
    }
}
