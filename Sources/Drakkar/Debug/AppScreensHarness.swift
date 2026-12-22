#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// Welcome, the first run and Settings in their states, listed below, for comparing screenshots.
///
/// Run with `DRAKKAR_HARNESS=app` and `DRAKKAR_HARNESS_STATE=<state>`: firstrun, firstrun-missing,
/// welcome, rename, newgroup, renamegroup, search, notices, notices-flows (claude's flow changes), notices-update
/// (a newer Drakkar downloaded; -available: found, not downloaded; -failed: its background download stopped),
/// settings-general-update-<state> (``HarnessUpdater``; -off: the switch off, nothing checked),
/// settings-<page> (general, appearance, terminal,
/// agents, scratch, notifications, git, languages, keymap), settings-notifications-denied (macOS notifications
/// turned off for Drakkar), settings-select, settings-recording,
/// settings-key-search (the shortcuts filtered by the keys in `DRAKKAR_HARNESS_QUERY`, ⌘K without it),
/// settings-search (the query in
/// `DRAKKAR_HARNESS_QUERY`, `font` without it),
/// settings-flows (Mine, the default);
/// over Strict review: settings-flows-skill (its release-notes skill, SKILL.md open), -skill-file (its
/// scripts/collect.sh open), -role (Worker), -command (Worker's "when it finishes"), -finish (the
/// Reviewer's check before finishing), -check (swift test, waiting for Allow), -check-tool (the plan
/// check before approval), -when (that check's When menu), -hook (PreCompact; -event: its Event menu), -sets (the Swift set),
/// -set-off (that set off, a line of it selected), -plugin (team-conventions), -plugin-allow (its update
/// waiting for Allow, expanded), -plugin-item (its commits skill), -unread (its copy with a broken
/// `plugin.json`), -menu (the flow menu), -add (+ Add with a line of the set selected), -projects
/// (Projects…), -history (History, no earlier versions), -line-menu, -set-menu, -file-menu (the
/// right-click menus of the plan check, the Swift set and the collect.sh tab), -undo (after
/// collect.sh was deleted), -rename-line (the release-notes skill's name typed in, its key hint under it);
/// settings-connections and its states (``ConnectionsHarnessFixture``);
/// settings-flows-delete,
/// -delete-set, -rename, -git, -allow (the Flows dialogs over Strict review). A file deleted goes to
/// a Trash inside the harness's folder.
/// settings-automations (Morning logs, General; the page's sample automations in
/// `AutomationsHarnessFixture`), -skill, -skill-file, -file-menu, -data, -run-first, -run-after, -folder, -rename,
/// -new-file, -new-file-error, -auto-menu, -skill-menu, -new, -tools, -tools-folders, -tools-bound, -tools-start,
/// -missing, -tools-missing (a secret not in Connections, on General and on Tools),
/// -tools-start-no-project, -warn,
/// -no-connections, -runs, -runs-tasks, -run-open, -waiting, -waiting-outside, -waiting-file, -allowed, -notice,
/// -mode-menu, -open, -off, -empty, -login-items.
/// settings-installing (Languages after Install in terminal on Java, with a `lsp.json` that changes
/// Ruby's command). settings-git opens throwaway repositories named like `~/Projects` ones; nothing of the
/// real support folder or projects is read or written. machines-* and settings-machines-*: the machine screens
/// (``MachinesHarnessFixture``); settings-automations-where*, settings-connections-sync*, settings-general-awake*:
/// Settings with servers (``RemoteSettingsHarness``); settings-proxy* and the proxy of the machine screens
/// (``ProxyHarnessFixture``).
@MainActor
final class AppScreensHarness {
    private static let log = DrakkarLog(.app)
    private let state: String
    private let folder: AppSupportFolder
    private let homes: SandboxHomes
    private let store: AppStore
    private let welcome: WelcomeStore
    private let screens: AppScreens
    /// Settings › General's update line in the state ``HarnessUpdater`` plays.
    private let updates: AppUpdates
    private let connections: ConnectionsHarnessFixture?
    private var window: WelcomeWindowController?
    /// What Settings › Automations runs on, on its own states only.
    private let automations: AutomationServices?
    /// The connections of the automations' pages, which the fixture writes as the user would have.
    private let automationConnections: ConnectionServices?
    /// The sample machines of the machine states (``MachinesHarnessFixture``).
    private var machines: MachinesModel?
    private var machineCard: MachineCard?
    private var connectModel: ConnectServerModel?
    private var setupModel: MachineSetupModel?
    /// The agents' proxy of the proxy states (``ProxyHarnessFixture``).
    private var agentProxy: SampleAgentProxy?
    private let connector = SampleConnector()
    private let setting = SampleSetting()

    init(terminalApp: TerminalApp) {
        state = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_STATE"] ?? "welcome"
        let url = URL(
            filePath: NSTemporaryDirectory() + "drakkar-app-harness-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        folder = AppSupportFolder(url: url)
        let runner = SystemProcessRunner()
        let appState = FileAppStateStore(folder: folder)
        homes = SandboxHomes(root: url)
        let languageServers = LanguageServerLocator(
            environment: SessionEnvironment.current,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
            userConfigPath: folder.file("lsp.json").path(percentEncoded: false),
            cacheDirectory: folder.file("lsp").path(percentEncoded: false)
        )
        let trash = FileFlowStore.trash(into: url.appending(path: "Trash", directoryHint: .isDirectory))
        let connections =
            state.hasPrefix("settings-connections")
            ? ConnectionsHarnessFixture(
                state: state,
                folder: folder,
                home: homes.home,
                runner: runner
            )
            : nil
        self.connections = connections
        var automations: AutomationServices?
        var automationConnections: ConnectionServices?
        // The window reads and changes the connections through this Mac's host, as the app's does.
        var book: MacConnectionsBook? = connections?.book
        if state.hasPrefix("settings-automations") {
            let made = AutomationsHarnessFixture.connections(of: folder)
            automationConnections = made
            automations = AutomationsHarnessFixture.services(
                folder: folder,
                connections: made,
                trash: url.appending(path: "Trash", directoryHint: .isDirectory),
                turnedOff: state == "settings-automations-login-items"
            )
            book = MacConnectionsBook(services: made, folder: folder, removesLeftValues: false)
        }
        self.automations = automations
        self.automationConnections = automationConnections
        let (thisMac, thisMacHooks) = HarnessMac.make(
            folder: folder,
            trash: trash,
            storage: ThisMacHost.storage(in: folder),
            claude: homes.claude,
            home: homes.home,
            languageServers: ThisMacEngine.languageServerSetup(languageServers),
            connections: book
        )
        let thisMacServers = HostLanguageServers(client: thisMac.client)
        let git = HostGitClient(client: thisMac.client)
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
        let locator: any AgentLocator =
            state == "firstrun-missing" ? MissingClaude() : LoginShellClaudeLocator(runner: runner)
        store = AppStore(
            services: StoreServices(
                git: MachineGit(git: git, workspaceSettings: HostWorkspaceSettings(client: thisMac.client)),
                worktrees: homes.worktrees(
                    git: git,
                    workspaceSettings: HostWorkspaceSettings(client: thisMac.client),
                    maker: HostWorkspaceMaker(client: thisMac.client),
                    scripts: HostWorkspaceMaker(client: thisMac.client),
                    remover: HostWorkspaceMaker(client: thisMac.client)
                ),
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: locator,
                        writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/dev/null")) }
                    )
                ]),
                hookServer: LocalHookServer(receiver: thisMacHooks),
                sessions: HostSessionStore(client: thisMac.client),
                settings: FileSettingsStore(folder: folder),
                appState: appState,
                notifier: state == "settings-notifications-denied"
                    ? DeniedNotifier() as any Notifier : SilentNotifier(),
                fileWatcher: watcher,
                folderWatcher: HostFolderWatcher(client: thisMac.client),
                files: ThisMacHost.fileProbe(of: thisMac.client),
                agentFiles: HostAgentFiles(client: thisMac.client),
                // Import reads only the harness's home: a variable pointing elsewhere would reach the user's settings.
                environment: connections == nil ? ProcessInfo.processInfo.environment : [:],
                inventory: HostWorktrees(client: thisMac.client),
                occupancy: HostWorktrees(client: thisMac.client),
                flowStore: FileFlowStore(
                    folder: folder,
                    watcher: watcher,
                    trash: FileFlowStore.trash(into: url.appending(path: "Trash", directoryHint: .isDirectory))
                ),
                flowImports: FlowPluginImporter(folder: folder, git: git, claudeHome: homes.claude.root),
                preferences: HostProjectPreferences(client: thisMac.client),
                commandLines: DarwinProcessTable(),
                leftBehind: HostWorktrees(client: thisMac.client),
                createFolder: { try FolderMaker().make(at: $0) },
                automations: connections?.services ?? automations
            ),
            thisMac: thisMac,
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        welcome = WelcomeStore(app: store, finder: HostProjectFinder(client: thisMac.client))
        let updates = AppUpdates(
            updater: HarnessUpdater(state: state),
            currentVersion: HarnessUpdater.version(for: state),
            app: store
        )
        store.appNotices.updates = updates
        self.updates = updates
        screens = AppScreens(
            store: store,
            updates: updates,
            terminalApp: terminalApp,
            languages: LanguageServersStore(
                scanner: SystemLanguageServerScanner(locator: languageServers, machine: thisMacServers)
            ),
            settingsPath: "~/Library/Application Support/Drakkar/settings.json",
            settingsActions: SettingsAppActions(
                installInTerminal: { _ in nil },
                showInstallPane: {},
                playSound: { _ in }
            ),
            version: "0.1.0"
        )
        screens.settingsModel.shells = InstalledShells.onThisMac()
        screens.settingsModel.flowsFolder = folder.file(FileFlowStore.folderName)
        screens.settingsModel.automationsFolder = folder.url.appending(path: "automations", directoryHint: .isDirectory)
    }

    private var flowsFolder: URL { folder.file(FileFlowStore.folderName) }

    private var pluginCopy: FlowsHarnessFixture.PluginCopy {
        switch state {
        case "settings-flows-unread": .broken
        case "settings-flows-plugin-allow": .updated
        default: .allowed
        }
    }

    func shown() -> Self {
        writeFixture()
        Task { await build() }
        return self
    }

    private func writeFixture() {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder.url, withIntermediateDirectories: true)
        // The run's Interface font size, so the Settings text, which follows the setting, matches the rest.
        let size = #""interfaceFontSize":\#(InterfaceScale.fontSize(InterfaceScale.baseFontSize))"#
        let settings = Data(
            (state.hasPrefix("settings-flows")
                ? #"{"onStart":"welcome","defaultFlow":"mine",\#(size)}"#
                : state == "settings-general-awake-off"
                    ? #"{"onStart":"welcome","keepAwakeWhileWorking":false,\#(size)}"#
                    : state == "settings-general-update-off"
                        ? #"{"onStart":"welcome","checkForUpdates":false,\#(size)}"#
                        : #"{"onStart":"welcome",\#(size)}"#).utf8
        )
        if state.hasPrefix("settings-flows") {
            FlowsHarnessFixture.write(into: flowsFolder, plugin: pluginCopy)
        }
        manager.createFile(atPath: folder.file("settings.json").path(percentEncoded: false), contents: settings)
        guard !state.hasPrefix("firstrun") else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Projects",
            directoryHint: .isDirectory
        )
        let names = ["drakkar", "kitty", "Primrose", "mannequin-core", "apex_lap", "url-checker"]
        let folders = names.map { home.appending(path: $0, directoryHint: .isDirectory) }
        let groups = ["Drakkar", "Drakkar", "Clients", "Clients", "Clients", nil]
        let kitty = folders[1]
        let tabs = [
            TabLayout(content: .pane(PaneState(kind: .shell, directory: kitty))),
            TabLayout(
                title: "fix-reattach",
                content: .split(
                    SplitLayout(
                        axis: .sideBySide,
                        first: .pane(PaneState(kind: .claude, directory: kitty, sessionID: "demo")),
                        second: .pane(PaneState(kind: .shell, directory: kitty))
                    )
                )
            ),
        ]
        let appState = AppState(
            projects: state.hasPrefix("settings-automations")
                ? AutomationsHarnessFixture.projects(in: folder)
                : zip(folders, groups).map { Project(root: $0, group: $1) }
                    // Welcome with servers lists a project that lives only on dev-1.
                    + (state.hasPrefix("machines-welcome") ? [MachinesHarnessFixture.backend] : []),
            groups: [
                ProjectGroup(name: "Drakkar"),
                ProjectGroup(name: "Clients", isCollapsed: state != "search" && !state.hasPrefix("machines")),
            ],
            windows: [
                WindowLayout(projects: [
                    ProjectLayout(root: kitty, workspaces: [WorkspaceLayout(path: kitty, tabs: tabs)])
                ])
            ]
        )
        try? FileAppStateStore.write(appState, in: folder)
    }

    private func writeAutomations() async {
        guard let automations, let automationConnections else { return }
        do {
            try await AutomationsHarnessFixture.write(
                state: state,
                services: automations,
                connections: automationConnections.config
            )
        } catch {
            Self.log.error("Automations fixture not written", error: error)
        }
    }

    /// With servers, Open folder asks for the machine: its picker is not drawn here.
    private func offerServers(in controller: WelcomeWindowController) {
        guard machines?.hasServers == true else { return }
        controller.onOpenOnServer = { _ in nil }
    }

    private func build() async {
        await writeAutomations()
        await store.start(launchDirectory: nil)
        screens.start()
        updates.start()
        makeMachines()
        RemoteSettingsHarness.install(state, in: screens.settingsModel)
        ConnectionSignInsHarness.install(state, in: screens.settingsModel)
        if state.hasPrefix("settings") {
            await prepareSettings()
            showSettings()
            return
        }
        let controller = WelcomeWindowController(
            welcome: welcome,
            app: store,
            version: "0.1.0",
            openFolder: {},
            openSettings: { [weak self] in self?.screens.openSettings(page: nil) },
            machines: machines
        )
        offerServers(in: controller)
        window = controller
        controller.present()
        if let window = controller.window { showMachineCard(in: window) }
        let home = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Projects",
            directoryHint: .isDirectory
        )
        let kitty = home.appending(path: "kitty", directoryHint: .isDirectory)
        switch state {
        case "welcome":
            welcome.toggleExpanded(kitty)
        case "rename":
            welcome.toggleExpanded(kitty)
            welcome.beginRename(home.appending(path: "drakkar", directoryHint: .isDirectory))
        case "newgroup":
            welcome.beginNewGroup(.project(home.appending(path: "url-checker", directoryHint: .isDirectory)))
        case "renamegroup":
            welcome.beginRenameGroup("Clients")
        case "search":
            welcome.query = "p"
        case "notices":
            showNotices(in: controller.window)
        case "notices-flows":
            showFlowNotices(in: controller.window)
        default:
            showUpdateNotice()
        }
    }

    /// The sample machines for Welcome and Settings › Machines, on the machine states only.
    private func makeMachines() {
        guard state.hasPrefix("machines") || state.hasPrefix("settings-machines") || state.hasPrefix("settings-proxy")
        else { return }
        let projects = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Projects",
            directoryHint: .isDirectory
        )
        machines = MachinesHarnessFixture.machines(for: state, projects: projects)
        screens.settingsModel.machines = machines
        guard SampleAgentProxy.covers(state) else { return }
        let proxy = SampleAgentProxy(state: state)
        agentProxy = proxy
        screens.settingsModel.agentProxy = proxy
        screens.settingsModel.proxyPage.selected = ProxyHarnessFixture.selected(in: state)
    }

    /// Shows Connect a server or the setup of a server over Welcome, for their states.
    private func showMachineCard(in window: NSWindow) {
        let card: MachineCard
        if state.hasPrefix("machines-connect") {
            let model = MachinesHarnessFixture.connect(for: state, connector: connector)
            connectModel = model
            card = .connectServer(model)
        } else if state.hasPrefix("machines-reconnect") {
            let model = MachinesHarnessFixture.reconnect(for: state, connector: connector)
            connectModel = model
            card = .connectServer(model)
        } else if state.hasPrefix("machines-setup-loading") {
            card = .setup(MachinesHarnessFixture.opening(for: state))
        } else if state.hasPrefix("machines-setup") {
            let model = MachinesHarnessFixture.setup(for: ProxyHarnessFixture.setupState(state), setting: setting)
            ProxyHarnessFixture.dress(model, state: state, source: agentProxy)
            setupModel = model
            card = .setup(model)
        } else {
            return
        }
        machineCard = card
        card.show(in: window)
    }

    /// Opens the projects the PROJECTS list shows, or settles the flows; nothing is written into projects.
    private func prepareSettings() async {
        await connections?.settle(store, page: screens.settingsModel.connectionsPage)
        let projects = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Projects")
        if state == "settings-git" {
            // Throwaway repositories under the real names: opened projects get Drakkar's sweeps of
            // agents' copies and branches, which must not reach the user's own repositories.
            let demo = folder.url.appending(path: "Projects", directoryHint: .isDirectory)
            for name in ["drakkar", "kitty"] {
                let repository = demo.appending(path: name, directoryHint: .isDirectory)
                await Self.makeRepository(at: repository)
                await store.open(repository)
            }
        }
        if state.hasPrefix("settings-flows") {
            await FlowsHarnessFixture.settle(store, projects: projects, plugin: pluginCopy)
        }
        if state == "settings-flows-set-off" {
            await turnSwiftOff()
        }
        if state == "settings-flows-event" {
            await hookAnEventShownWithoutScrolling()
        }
        if state == "settings-automations-folder" {
            let shop = folder.url.appending(path: "Projects/shop", directoryHint: .isDirectory)
            for name in ["web", "admin"] {
                await Self.makeRepository(at: shop.appending(path: name, directoryHint: .isDirectory))
            }
            await store.open(shop)
        }
    }

    /// Creates an empty repository with one commit at `folder`.
    private static func makeRepository(at folder: URL) async {
        let request = ProcessRequest(
            executable: "/bin/zsh",
            arguments: [
                "-c",
                "git init -q -b main && git -c user.name=Demo -c user.email=demo@drakkar.dev commit -q --allow-empty -m Start",
            ],
            currentDirectory: folder
        )
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let result = try await SystemProcessRunner().run(request)
            if result.status != 0 {
                log.error("Demo repository not made", detail: String(bytes: result.stderr, encoding: .utf8))
            }
        } catch {
            log.error("Demo repository not made", error: error)
        }
    }

    /// Notices in the Welcome window's stack, held as under the pointer so they stay while the harness runs:
    /// short and long texts, with and without links.
    private func showNotices(in window: NSWindow?) {
        let source = NoticeSource(projectName: "drakkar", tabTitle: "main")
        let notices: [NoticeContent] = [
            .languageServer(
                .notInstalled(
                    name: "sourcekit-lsp",
                    message: "sourcekit-lsp not installed — it ships with Xcode: xcode-select --install"
                )
            ),
            .gitAction(
                GitActionReport(
                    title: "Updated main · your changes stay in stash 4f9e2c1",
                    detail: "They conflict with the update: the clashing files have conflict markers.",
                    keptStash: "4f9e2c1a7b3d5e6f8091a2b3c4d5e6f708192a3b"
                )
            ),
            .message(
                NoticeMessage(
                    .done,
                    title: "Updated main: 3 commits, 5 files",
                    detail: "Rebased onto origin/main · your 2 commits moved on top"
                )
            ),
        ]
        showHeld(notices, from: source)
    }

    /// The notice of a newer Drakkar in the Welcome window's stack: downloaded, on notices-update-available found, on
    /// notices-update-failed a background download that stopped.
    private func showUpdateNotice() {
        guard state.hasPrefix("notices-update") else { return }
        let offer = UpdateSample.offer("0.2.0")
        let kind: UpdateNotice.Kind =
            switch state {
            case "notices-update-available": .available
            case "notices-update-failed": .downloadFailed(reason: "The download stopped: the connection was lost.")
            default: .ready
            }
        showHeld([.update(UpdateNotice(kind, offer: offer))], from: .app)
    }

    /// The flow notices claude's flow tools raise, in the Welcome window's stack.
    ///
    /// A check waiting for Allow, a change and a follow-up; no agent made them, so there is no change to
    /// revert and no Undo.
    private func showFlowNotices(in window: NSWindow?) {
        let source = NoticeSource(projectName: "drakkar", tabTitle: "fix-reattach", agent: .claude)
        let check = FlowLine(
            id: "tests",
            title: "swift test",
            kind: .finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command("swift test")))
        )
        let notices = [
            FlowNotice(
                windowID: UUID(),
                agent: .claude,
                title: "claude added a check · swift test",
                detail: "claude in drakkar · fix-reattach",
                flow: "strict-review",
                line: check.id,
                allowing: check
            ),
            FlowNotice(
                windowID: UUID(),
                agent: .claude,
                title: "claude changed a role · Reviewer",
                detail: "claude in drakkar · fix-reattach",
                flow: "strict-review",
                line: "reviewer"
            ),
            FlowNotice(
                windowID: UUID(),
                agent: .claude,
                title: "Couldn’t allow: it changed since it was shown",
                detail: "look at it again",
                flow: "strict-review",
                isProblem: true
            ),
        ]
        showHeld(notices.map { .flow([$0]) }, from: source)
    }

    /// Posts `notices` to the Welcome window's stack as the app in front, oldest first, and holds the stack
    /// as the pointer over it does, so none of them leaves.
    private func showHeld(_ notices: [NoticeContent], from source: NoticeSource) {
        store.appWindows.isActive = true
        let center = store.noticeCenter
        for content in notices {
            center.post(content, category: nil, from: source, in: .welcome)
        }
        center.hold(.welcome)
    }

    private func hookAnEventShownWithoutScrolling() async {
        let flows = store.flows
        guard var line = flows.flow("strict-review")?.line("precompact"), case .rawHook(var hook) = line.kind else {
            return
        }
        hook.event = "PreToolUse"
        line.kind = .rawHook(hook)
        try? await flows.saveLine(line, in: "strict-review", approvedByUser: true)
    }

    /// The Swift set of Strict review off, and its swift format line too.
    private func turnSwiftOff() async {
        let flows = store.flows
        guard var set = flows.flow("strict-review")?.set("swift"),
            var format = flows.flow("strict-review")?.line("format")
        else { return }
        set.enabled = false
        format.enabled = false
        try? await flows.saveSet(set, in: "strict-review")
        try? await flows.saveLine(format, in: "strict-review", approvedByUser: true)
    }

    /// What a state of Settings › Flows selects in Strict review, the file open and the menu shown.
    private struct FlowsShot {
        var selection: FlowSelection
        /// A menu by its `SettingsModel.openMenu` id.
        var menu: String?
        /// The row whose right-click menu shows, by its accessibility label.
        var rowMenu: String?
    }

    private static let flowsShots: [String: FlowsShot] = [
        "settings-flows-skill": FlowsShot(selection: .line("release-notes")),
        "settings-flows-skill-file": FlowsShot(selection: .file(line: "release-notes", path: "scripts/collect.sh")),
        "settings-flows-role": FlowsShot(selection: .line("worker")),
        "settings-flows-command": FlowsShot(selection: .line("worker-done")),
        "settings-flows-finish": FlowsShot(selection: .line("review")),
        "settings-flows-check": FlowsShot(selection: .line("tests")),
        "settings-flows-check-tool": FlowsShot(selection: .line("plan-gate")),
        "settings-flows-when": FlowsShot(selection: .line("plan-gate"), menu: "flows.select.when"),
        "settings-flows-hook": FlowsShot(selection: .line("precompact")),
        "settings-flows-event": FlowsShot(selection: .line("precompact"), menu: "flows.select.event"),
        "settings-flows-sets": FlowsShot(selection: .set("swift")),
        "settings-flows-set-off": FlowsShot(selection: .line("swift")),
        "settings-flows-plugin": FlowsShot(selection: .plugin("team")),
        "settings-flows-plugin-allow": FlowsShot(selection: .plugin("team")),
        "settings-flows-plugin-item": FlowsShot(selection: .pluginItem(plugin: "team", item: "skill:commits")),
        "settings-flows-unread": FlowsShot(selection: .plugin("team")),
        "settings-flows-menu": FlowsShot(selection: .line("release-notes"), menu: "flows.flow"),
        "settings-flows-add": FlowsShot(selection: .line("swift"), menu: "flows.add"),
        "settings-flows-projects": FlowsShot(selection: .line("release-notes"), menu: "flows.projects"),
        "settings-flows-history": FlowsShot(selection: .line("release-notes"), menu: "flows.history"),
        "settings-flows-line-menu": FlowsShot(
            selection: .line("plan-gate"),
            rowMenu: "Menu for Plan check before approval"
        ),
        "settings-flows-set-menu": FlowsShot(selection: .set("swift"), rowMenu: "Menu for Swift"),
        "settings-flows-file-menu": FlowsShot(
            selection: .file(line: "release-notes", path: "scripts/collect.sh"),
            rowMenu: "Menu for scripts/collect.sh"
        ),
        "settings-flows-undo": FlowsShot(selection: .file(line: "release-notes", path: "scripts/collect.sh")),
        "settings-flows-rename-line": FlowsShot(selection: .line("release-notes")),
    ]

    /// Settings › Flows in the state named, the flows of ``FlowsHarnessFixture``.
    private func showFlowsSettings() {
        let model = screens.settingsModel
        let page = model.flowsPage
        screens.openSettings(page: "flows")
        guard let shot = Self.flowsShots[state] else {
            showFlowsDialog()
            return
        }
        if state == "settings-flows-plugin-allow" {
            // Shown from one of its entries, the plugin stays expanded once it is selected.
            page.show(.pluginItem(plugin: "team", item: "skill:commits"), in: "strict-review")
        }
        page.show(shot.selection, in: "strict-review")
        model.openMenu = shot.menu
        if let label = shot.rowMenu { Task { await showRowMenu(label) } }
        if state == "settings-flows-rename-line" { Task { await focusField(showing: "release-notes") } }
        if state == "settings-flows-undo" {
            Task { [store] in
                try? await page.delete(shot.selection, in: "strict-review", flows: store.flows)
                // Held as under the pointer: its Undo notice stays for the picture.
                store.noticeCenter.hold(.settings)
            }
        }
    }

    /// Settings › Automations in the state named.
    private func showAutomationsSettings() {
        let model = screens.settingsModel
        screens.openSettings(page: "automations")
        if state == "settings-automations-mode-menu" { model.openMenu = "automations.mode" }
        if state == "settings-automations-empty" { return }
        Task {
            await AutomationsHarnessFixture.show(state: state, store: store, page: model.automationsPage) { label in
                Task { await self.showRowMenu(label) }
            }
            if let slug = RemoteSettingsHarness.selected(in: state) { model.automationsPage.select(slug: slug) }
            if let menu = RemoteSettingsHarness.menu(in: state) { model.openMenu = menu }
        }
    }

    /// Puts the keyboard in the text field showing `text` once the page shows it.
    private func focusField(showing text: String) async {
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            for window in NSApp.windows {
                if let field = Self.textFields(in: window.contentView).first(where: { $0.stringValue == text }) {
                    window.makeFirstResponder(field)
                    return
                }
            }
        }
    }

    private static func textFields(in view: NSView?) -> [NSTextField] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }

    /// Opens the right-click menu of the row or tab labelled `label`, the rightmost of them, once the
    /// page shows it: the menu opens as VoiceOver's Show Menu opens it.
    private func showRowMenu(_ label: String) async {
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(100))
            let views = NSApp.windows.flatMap { Self.rowMenus(in: $0.contentView, label: label) }
            let rightmost = views.max {
                $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
            }
            if let rightmost, rightmost.accessibilityPerformShowMenu() { return }
        }
    }

    private static func rowMenus(in view: NSView?, label: String) -> [FlowRowMenuView] {
        guard let view else { return [] }
        let own = (view as? FlowRowMenuView).map { $0.label == label ? [$0] : [] } ?? []
        return own + view.subviews.flatMap { rowMenus(in: $0, label: label) }
    }

    /// A Flows dialog over Strict review, for the dialog states.
    private func showFlowsDialog() {
        let dialogs = ["delete", "delete-set", "rename", "git", "allow"].map { "settings-flows-" + $0 }
        guard dialogs.contains(state) else { return }
        let model = screens.settingsModel
        model.flowsPage.show(.line("release-notes"), in: "strict-review")
        switch state {
        case "settings-flows-delete":
            model.flowsPage.deletingFlow = "strict-review"
        case "settings-flows-delete-set":
            model.flowsPage.deletingSet = FlowSetRef(flow: "strict-review", set: "swift")
        case "settings-flows-rename":
            model.flowsPage.newName = "Strict review"
            model.flowsPage.renamingFlow = "strict-review"
        case "settings-flows-git":
            model.flowsPage.gitImportFlow = "strict-review"
        case "settings-flows-allow":
            // The plugin copy is read once the flows are up.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                let flows = self.store.flows
                guard let flow = flows.flow("strict-review"),
                    let plugin = flows.pluginStatuses(of: flow)["team"]?.plugin
                else { return }
                model.flowsPage.ask(FlowPluginQuestion(flow: flow.slug, plugin: plugin))
            }
        default:
            break
        }
    }

    /// Shows the states of the pages that have fixtures and parts of their own; false for the others.
    private func showSettingsPageOfItsOwn() -> Bool {
        if let connections {
            screens.openSettings(page: "connections")
            connections.present(on: screens.settingsModel)
        } else if state.hasPrefix("settings-flows") {
            showFlowsSettings()
        } else if state.hasPrefix("settings-automations") {
            showAutomationsSettings()
        } else {
            return false
        }
        return true
    }

    private func showSettings() {
        let page = state.split(separator: "-").dropFirst().first.map(String.init)
        let model = screens.settingsModel
        guard !showSettingsPageOfItsOwn() else { return }
        switch state {
        case "settings-select":
            screens.openSettings(page: "appearance")
            model.openMenu = "font"
        case "settings-recording":
            screens.openSettings(page: "keymap")
            model.recording = "commit"
        case "settings-key-search":
            screens.openSettings(page: "keymap")
            let keys = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_QUERY"] ?? "⌘K"
            if let shortcut = Shortcut(keys) { model.pressInKeySearch(shortcut) }
        case "settings-search":
            screens.openSettings(page: "general")
            model.query = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_QUERY"] ?? "font"
        case "settings-installing":
            let config = #"{"servers": {"ruby": {"command": ["bundle", "exec", "ruby-lsp"]}}}"#
            FileManager.default.createFile(
                atPath: folder.file("lsp.json").path(percentEncoded: false),
                contents: Data(config.utf8)
            )
            screens.openSettings(page: "languages")
            model.languages.installing = LanguageServersStore.InstallNote(language: "java", project: "drakkar")
        default:
            screens.openSettings(page: page)
        }
    }
}

/// Finds no claude, as on a Mac without Claude Code.
struct MissingClaude: AgentLocator {
    let lookupDescription = LoginShellClaudeLocator.lookupDescription()
    func locate(configuredPath: String?) async -> AgentLocation { .notFound(configuredPath: nil) }
    func forget() async {}
}

/// Posts nothing, as macOS does for an app whose notifications are turned off in System Settings.
private struct DeniedNotifier: Notifier {
    var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { false }
    func permission() async -> NotificationPermission { .denied }
    func post(_ notification: BannerNotification) async {}
    func clear(tabID: String) async {}
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { $0.yield(0) } }
}
#endif
