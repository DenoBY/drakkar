import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import os

/// Composition root: creates services and stores, opens windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "dev.drakkar", category: "app")
    private var store: AppStore?
    private var coordinator: WindowCoordinator?
    private var badge: ObservationLoop?
    private var filesProvider: FilesWorkAreaProvider?
    private var review: ReviewCoordinator?
    /// Hooks later parts of the app fill; the menu and windows call through them.
    let hooks = WindowHooks()
    /// Commit, branch actions, the Git log and commit diffs.
    private let git = GitFeature(
        services: GitScreenServices(details: CLIGitClient(runner: SystemProcessRunner()), files: SystemFileReader())
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resources = Self.ghosttyResources() else {
            log.fault("Ghostty resources not found")
            return
        }
        let folder = Self.supportFolder()
        let settingsStore = FileSettingsStore(folder: folder)
        let terminalApp: TerminalApp
        do {
            terminalApp = try TerminalApp(
                configuration: TerminalConfiguration(settings: Settings()),
                resourcesDirectory: resources
            )
        } catch {
            log.fault("Terminal failed to start: \(String(describing: error), privacy: .public)")
            return
        }
        NSApp.mainMenu = MainMenu.make()
        if let harness = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS"],
            Harnesses.show(harness, terminalApp: terminalApp)
        {
            NSApp.activate()
            return
        }
        let store = AppStore(services: Self.makeServices(folder: folder, settings: settingsStore))
        git.install(in: hooks)
        let pool = TerminalPool(app: terminalApp, store: store)
        hooks.sessions = SessionsMode()
        let coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
        installFiles()
        let review = ReviewCoordinator(center: ReviewCenter(services: Self.makeReviewServices()), pool: pool)
        review.install(in: hooks)
        self.review = review
        hooks.openSettings = { _ in
            // Settings is a later task; the file is the place to change them until then.
            NSWorkspace.shared.open(folder.file("settings.json"))
        }
        self.store = store
        self.coordinator = coordinator
        coordinator.start()
        followDockBadge(store)
        let launchDirectory = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        Task {
            await store.start(launchDirectory: launchDirectory)
            // Terminal fonts and behaviour follow Settings once they are loaded.
            do {
                try terminalApp.update(configuration: TerminalConfiguration(settings: store.settings))
            } catch {
                Logger(subsystem: "dev.drakkar", category: "terminal")
                    .error("Terminal settings not applied: \(String(describing: error), privacy: .public)")
            }
        }
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store?.isActive = true
        store?.refreshNotifications()
    }

    func applicationDidResignActive(_ notification: Notification) {
        store?.isActive = false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        Task {
            // Editor tabs first: unsaved edits are saved, or the user says what to do with them.
            if let files = filesProvider, !(await files.prepareToQuit()) {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await store.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, store?.windows.isEmpty == true { coordinator?.openFolder() }
        return true
    }

    // MARK: - Menu commands handled by the app

    @objc func openFolder(_ sender: Any?) {
        coordinator?.openFolder()
    }

    @objc func openSettings(_ sender: Any?) {
        hooks.openSettings?(nil)
    }

    // MARK: - Composition

    /// The Files mode: tree, editor with language servers, Open file and Find in files.
    private func installFiles() {
        let locator = LanguageServerLocator.standard()
        let provider = FilesWorkAreaProvider(
            services: FilesServices(
                files: SystemProjectFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(repositoryRoot: root.path(percentEncoded: false), locator: locator)
                }
            ),
            hooks: hooks
        )
        provider.install()
        filesProvider = provider
    }

    private static func makeServices(folder: AppSupportFolder, settings: FileSettingsStore) -> StoreServices {
        let runner = SystemProcessRunner()
        let git = CLIGitClient(runner: runner)
        let watcher = SystemFileWatcher()
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return StoreServices(
            git: git,
            worktrees: GitWorktreeManager(git: git, runner: runner, shell: shell),
            claudeLocator: LoginShellClaudeLocator(runner: runner),
            hookServer: LocalHookServer(),
            sessions: ClaudeSessionStore(home: ClaudeHome(), watcher: watcher),
            settings: settings,
            appState: FileAppStateStore(folder: folder),
            notifier: UserNotifier(),
            fileWatcher: watcher,
            files: SystemFileProbe(),
            writeHookSettings: { endpoint in try HookSettings.write(for: endpoint, in: folder) }
        )
    }

    private static func makeReviewServices() -> ReviewServices {
        ReviewServices(github: CLIGitHubClient(runner: SystemProcessRunner()), readFile: readFile)
    }

    /// Contents of a file in a working copy, `nil` when there is none; read off the main actor.
    @concurrent nonisolated static func readFile(_ url: URL) async throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try Data(contentsOf: url)
    }

    /// `~/Library/Application Support/Drakkar`, or `DRAKKAR_SUPPORT_DIR` for test runs that must not
    /// touch the real settings and saved windows.
    private static func supportFolder() -> AppSupportFolder {
        guard let custom = ProcessInfo.processInfo.environment["DRAKKAR_SUPPORT_DIR"],
            let url = URL(absolutePath: custom, isDirectory: true)
        else { return .standard() }
        return AppSupportFolder(url: url)
    }

    private func followDockBadge(_ store: AppStore) {
        badge = ObservationLoop {
            let count = store.pendingNotifications
            NSApp.dockTile.badgeLabel = store.settings.dockBadge && count > 0 ? "\(count)" : nil
        }
    }

    /// `Contents/Resources/ghostty` in the bundle, `Vendor/ghostty-resources/ghostty` in `swift run`.
    private static func ghosttyResources() -> URL? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("ghostty")
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/ghostty-resources/ghostty")
        return [bundled, source].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
