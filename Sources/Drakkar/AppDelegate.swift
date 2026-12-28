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
    /// This Drakkar's hold on its data folder, kept until it quits; `nil` in a harness.
    private var hold: SupportFolderHold?
    /// Folders asked for before the windows were restored: the command line, Finder, a later launch.
    private(set) var requestedFolders: [URL] = []
    /// True once the saved windows are restored: folders asked for from then on open at once.
    private(set) var launched = false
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
    private var settingsFollowers: SettingsFollowers?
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
        if harness == nil {
            requestedFolders += LaunchArguments.paths(
                in: CommandLine.arguments,
                currentDirectory: Self.currentDirectory
            )
            let hold = SupportFolderHold(folder: folder, delegate: self)
            self.hold = hold
            guard hold.claim() else { return }
        }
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
        if harness == nil, !AppUpdates.isLocalBuild(AppBuild.version) { sparkle = SparkleUpdater() }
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
            let tried = ProcessInfo.processInfo.environment["DRAKKAR_TRIED_AGENTS"]?.split(separator: ",") ?? []
            AgentKind.tried.withLock { $0 = tried.compactMap { AgentKind(rawValue: String($0)) } }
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
            let hold = SupportFolderHold(folder: run.environment.folder, delegate: self)
            self.hold = hold
            hold.hold(lock)
            // Before the shell environment is read: the resolving shell and every pane inherit it.
            // swiftlint:disable:next process_environment - a scenario, before anything starts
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
                        keychain: environment.connectionsKeychain,
                        idleLimit: environment.idleLimit,
                        relay: environment.scenarioRelay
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
        let locator = environment.languageServerLocator
        let mac = StoreAssembly.launch(
            environment: environment,
            settingsStore: settingsStore,
            keepAwake: keepAwake,
            sounds: sounds
        )
        let (store, thisMac) = (mac.store, mac.host)
        thisMacEngine = mac.hooks.engine
        serverTerminals = mac.serverTerminals
        let thisMacGit = HostGitClient(client: thisMac.client)
        let thisMacFiles = HostProjectFiles(client: thisMac.client, failed: ThisMacHost.failed)
        let git = GitFeature(
            services: GitScreenServices(details: thisMacGit, files: thisMacFiles),
            hooks: hooks,
            dialogGrace: environment.dialogGrace
        )
        self.git = git
        let pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        mac.paneTerminals.panes = pool
        let sessions = SessionsMode()
        let welcome = StoreAssembly.projectList(of: mac, environment: environment)
        let coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks, projectList: welcome)
        let servers = ServerWiring.make(
            store: store,
            build: AppBuild.build,
            environment: environment,
            agents: mac.agents,
            git: thisMacGit,
            show: { form in MachineCard.show(form, app: store) }
        )
        self.servers = servers
        if let broker = servers?.broker { Task { await mac.serverTerminals.use(broker) } }
        let machines = servers?.machines
        sessions.machines = machines?.marks
        let places = machines == nil ? nil : servers?.places
        places?.windows = hooks
        let machineSheets = places.map { MachineSheets(places: $0) }
        let thisMacServers = HostLanguageServers(client: thisMac.client)
        let files = FilesWorkAreaProvider(
            services: StoreAssembly.fileServices(locator: locator, files: thisMacFiles, machine: thisMacServers),
            videoCopies: videoCopies,
            hooks: hooks
        )
        filesProvider = files
        machines?.windows = self
        store.appNotices.machineRestarts = self
        store.agentRuns.paneTerminals = pool
        let reviews = ReviewCenter(services: StoreAssembly.reviewServices(thisMac: thisMac.client), app: store)
        store.reviews = reviews
        let review = ReviewCoordinator(center: reviews, pool: pool, hooks: hooks)
        self.review = review
        let (updater, version) = environment.updater(sparkle: sparkle, version: AppBuild.version)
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
            settingsActions: settingsActions(in: environment, windows: coordinator),
            version: version
        )
        screens.settingsModel.useThisMac(of: environment)
        hooks.install(
            WindowParts(
                review: review,
                git: git,
                sessions: sessions,
                files: files,
                backlog: BacklogMode(hooks: hooks),
                tabContent: git.tabContent.merging(review.tabContent) { git, _ in git },
                windows: coordinator,
                app: self,
                machines: machines?.marks,
                machineSheets: machineSheets,
                machineBell: machines?.bell,
                places: places
            )
        )
        coordinator.welcome = welcomeWindow(
            WelcomeWindowController(
                welcome: welcome,
                app: store,
                version: version,
                openFolder: { [weak coordinator] in coordinator?.openFolder() },
                openSettings: { [weak screens] in screens?.openSettings(page: nil) },
                machines: machines?.model
            ),
            of: welcome,
            in: coordinator,
            sheets: machineSheets
        )
        screens.settingsModel.machines = machines?.model
        settingsFollowers = SettingsFollowers(app: store, settings: screens.settingsModel, servers: servers)
        self.store = store
        self.coordinator = coordinator
        self.screens = screens
        self.updates = updates
        coordinator.start()
        coordinator.scratch?.machine = servers?.scratch.model
        followDockBadge(store)
        restore(store, in: environment, servers: servers, screens: screens, updates: updates)
        hooks.activateApp()
        return LaunchedApp(
            store: store,
            pool: pool,
            terminalApp: terminalApp,
            coordinator: coordinator,
            files: filesProvider,
            thisMac: mac.hooks
        )
    }

    private func settingsActions(
        in environment: LaunchEnvironment,
        windows coordinator: WindowCoordinator
    ) -> SettingsAppActions {
        SettingsAppActions(
            installInTerminal: { [weak coordinator] command in coordinator?.installInTerminal(command) },
            showInstallPane: { [weak coordinator] in coordinator?.showInstallPane() },
            playSound: environment.playSound { [sounds] in sounds.play($0) },
            remedy: { [weak coordinator] remedy, agent in coordinator?.run(remedy, of: agent) }
        )
    }

    private func welcomeWindow(
        _ window: WelcomeWindowController,
        of welcome: WelcomeStore,
        in coordinator: WindowCoordinator,
        sheets: MachineSheets?
    ) -> WelcomeWindowController {
        window.onOpenOnServer = sheets?.openFolder
        window.onWorkspaceSettings = { [weak welcome, weak coordinator] root in
            Task {
                guard let project = await welcome?.projectForSettings(root) else { return }
                // The window of a project that was just opened appears on the next observation pass.
                await Task.yield()
                coordinator?.openWorkspaceSettings(for: project)
            }
        }
        return window
    }

    private func restore(
        _ store: AppStore,
        in environment: LaunchEnvironment,
        servers: ServerWiring?,
        screens: AppScreens,
        updates: AppUpdates
    ) {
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
            // A first run that went straight to a project showed no Welcome, which looks for the sessions.
            if store.agentPrograms.awaitsMainAgent { await coordinator?.welcome?.refresh() }
        }
    }

    /// Stops the launch at data a newer Drakkar wrote, before anything reads or writes the data; only the folder's
    /// lock and the run's mark in the log come first.
    ///
    /// It shows the window that updates Drakkar instead; otherwise it records this version as the last launched. A
    /// build from source does neither.
    ///
    /// - Returns: True when the launch stopped.
    private func stopsForNewerData(_ environment: LaunchEnvironment) -> Bool {
        let (updater, version) = environment.updater(sparkle: sparkle, version: AppBuild.version)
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
        hold?.giveWay()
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
        hold?.endRun()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store != nil else { return .terminateNow }
        // Edits in Workspace settings first, then the questions of the whole app.
        let decision =
            screens?.quit.confirm(asking: coordinator?.quitQuestions ?? []) { [weak self] quit in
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
        Task { [filesProvider, updates, services, quitFinished, hold] in
            // Editor tabs first: unsaved edits are saved, or the user says what to do with them.
            if let files = filesProvider, !(await files.prepareToQuit()) {
                updates?.restartRefused()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await services.stop()
            if let quitFinished {
                // Saved and stopped as at a quit: the run ended cleanly, though the process goes on.
                hold?.endRun()
                quitFinished()
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
    }

    /// What quitting stops, in order: the app's own services around the store's part.
    private func quitServices() -> ServiceGroup {
        let (store, updates, hold, servers, serverTerminals) = (store, updates, hold, servers, serverTerminals)
        let engine = thisMacEngine
        let stop = ServiceGroup.Wait.ownWork
        let machineStop = ServiceGroup.Wait.processes
        return ServiceGroup(
            [
                // A launch from now on must not hand its folders to a Drakkar that is going away; it waits for the
                // folder instead.
                ServiceGroup.Entry("the launch channel", waits: stop) { await hold?.stopListening() },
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

    /// `url` with `~` for the home folder, as Settings shows the settings file.
    private static func displayPath(_ url: URL) -> String {
        PathKey.tilde(url, home: .homeDirectory)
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
        case .remedy(let remedy, let agent):
            coordinator?.run(remedy, of: agent)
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

extension AppDelegate: SupportFolderHoldDelegate {
    func startHere(on folder: AppSupportFolder) {
        start(folder: folder, harness: nil)
    }

    func handle(_ request: LaunchRequest) {
        let folders = request.folders.compactMap { URL(absolutePath: $0, isDirectory: true) }
        guard launched else {
            requestedFolders += folders
            hooks.activateApp()
            return
        }
        open(folders)
    }
}
