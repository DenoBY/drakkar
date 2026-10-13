import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The Files mode on a real repository, in the states the Files boards draw.
///
/// Run with `DRAKKAR_HARNESS=files`, `DRAKKAR_DEMO_ROOT=<a git repository with a
/// .worktrees/fix-reattach worktree>`, `DRAKKAR_SUPPORT_DIR=<scratch folder>` and
/// `DRAKKAR_HARNESS_STATE=<state>`: editor, notabs, changes, scrolled, lsp, quick, find, findbar, conflict, diff,
/// gitlog, gitlog-nosidebar.
@MainActor
final class FilesHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let hooks = WindowHooks()
    private let provider: FilesWorkAreaProvider
    private let gitFeature: GitFeature
    private let root: URL
    private let state: String

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-files-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "editor"
        let support = AppSupportFolder(
            url: URL(filePath: environment["DRAKKAR_SUPPORT_DIR"] ?? NSTemporaryDirectory() + "drakkar-files-support")
        )
        let runner = SystemProcessRunner()
        let git = CLIGitClient(runner: runner)
        let watcher = SystemFileWatcher()
        let services = StoreServices(
            git: git,
            worktrees: GitWorktreeManager(git: git, runner: runner, shell: "/bin/zsh"),
            claudeLocator: LoginShellClaudeLocator(runner: runner),
            hookServer: LocalHookServer(),
            sessions: ClaudeSessionStore(home: ClaudeHome(), watcher: watcher),
            settings: FileSettingsStore(folder: support),
            appState: FileAppStateStore(folder: support),
            notifier: UserNotifier(),
            fileWatcher: watcher,
            files: SystemFileProbe(),
            writeHookSettings: { endpoint in try HookSettings.write(for: endpoint, in: support) }
        )
        store = AppStore(services: services)
        let pool = TerminalPool(app: terminalApp, store: store)
        let locator = LanguageServerLocator.standard()
        provider = FilesWorkAreaProvider(
            services: FilesServices(
                files: SystemProjectFiles(runner: runner),
                languageServers: { root in
                    LanguageServerPool(repositoryRoot: root.path(percentEncoded: false), locator: locator)
                }
            ),
            hooks: hooks
        )
        provider.install()
        gitFeature = GitFeature(services: GitScreenServices(details: git, files: SystemFileReader()))
        gitFeature.install(in: hooks)
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks)
    }

    /// Creates the harness and shows its window.
    static func open(terminalApp: TerminalApp) -> FilesHarness {
        let harness = FilesHarness(terminalApp: terminalApp)
        harness.show()
        return harness
    }

    func show() {
        coordinator.start()
        Task { await build() }
    }

    private func build() async {
        await store.start(launchDirectory: nil)
        let project = await store.open(root)
        await settle(1.0)
        project.show(.files)
        let files = provider.store(for: project)
        let worktree = project.workspaces.first { $0.folderName == "fix-reattach" }?.path ?? project.main.path
        await settle(0.5)
        guard state != "notabs" else { return }
        if state.hasPrefix("gitlog") { project.toggleGitLog() }
        if state == "gitlog-nosidebar" { project.toggleSidebar() }
        files.open("daemon/conn.py", in: worktree)
        files.open("daemon/session.py", in: worktree)
        files.open("README.md", in: project.main.path)
        if let conn = files.tabs.first { files.activate(conn) }
        await settle(1.0)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        window.makeKeyAndOrderFront(nil)
        await apply(files: files, project: project, window: window)
    }

    private func apply(files: FilesStore, project: ProjectStore, window: NSWindow) async {
        switch state {
        case "changes":
            files.filter = .changes
        case "quick":
            hooks.openFile?(project)
            await settle(0.3)
            type("conn", in: window)
        case "find":
            files.search.query = TextQuery("reconnect")
            hooks.findInFiles?(project)
        case "findbar":
            button(titled: "Find", in: window.contentView)?.onPress?()
            await settle(0.2)
            type("reconnect", in: window)
            await settle(0.2)
            button(titled: "Find", in: window.contentView)?.onPress?()
        case "scrolled", "lsp":
            await moveCaret(files: files, window: window)
        case "deleted":
            await deleteUnderEdits(files: files)
        case "conflict", "diff":
            await makeConflict(files: files)
            if state == "diff", let active = files.active { files.compareWithDisk(active) }
        default:
            break
        }
    }

    /// Puts the caret inside a class (`scrolled`), or types where completion opens (`lsp`).
    private func moveCaret(files: FilesStore, window: NSWindow) async {
        guard let document = files.active else { return }
        guard state == "lsp" else {
            files.open(document.path, in: document.copy, at: .line(60, column: 8, length: 0))
            return
        }
        await settle(4)
        files.open(document.path, in: document.copy, at: .line(32, column: 28, length: 0))
        await settle(0.3)
        type("\n            self.reco", in: window)
    }

    /// Types into the buffer, then deletes the file on disk, as an agent's `rm` would.
    private func deleteUnderEdits(files: FilesStore) async {
        guard let document = files.active else { return }
        files.edited(document, text: document.buffer + "# mine\n")
        try? FileManager.default.removeItem(at: document.url)
        await settle(1.5)
    }

    /// Types into the buffer, then lets "the agent" change the same file on disk.
    private func makeConflict(files: FilesStore) async {
        guard let document = files.active else { return }
        let mine = document.buffer.replacingOccurrences(
            of: "            self.reconnect()\n",
            with: "            self.reconnect()  # mine\n"
        )
        files.edited(document, text: mine)
        let theirs = document.buffer
            .replacingOccurrences(of: "'drakkar-daemon']", with: "*settings.daemon_argv]")
            .replacingOccurrences(
                of: "            self.reconnect()  # mine\n",
                with: "            self.reconnect(replay=True)\n"
            )
        try? Data(theirs.utf8).write(to: document.url)
        await settle(1.5)
    }

    private func settle(_ seconds: Double = 0.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func type(_ text: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.insertText(
            text,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private func button(titled title: String, in view: NSView?) -> ChromeButton? {
        guard let view else { return nil }
        if let button = view as? ChromeButton, button.title == title, !button.isHiddenOrHasHiddenAncestor {
            return button
        }
        for child in view.subviews {
            if let found = button(titled: title, in: child) { return found }
        }
        return nil
    }
}
