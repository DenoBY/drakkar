#if DEBUG
import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarHostDarwin
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The project window on a real demo repository with the Git screens open (commit, branch
/// actions, the log and a commit in Review), for comparing screenshots.
///
/// Run with `DRAKKAR_HARNESS=git`, `DRAKKAR_DEMO_ROOT=<folder with the demo repositories>`,
/// `DRAKKAR_SUPPORT_DIR=<scratch settings folder>` and `DRAKKAR_HARNESS_STATE=<state>`: commit,
/// commit-workspace (in the first workspace), commit-tree (one file in and one out), amend,
/// firstcommit, firstcommit-run, push, push-keys (↓ pressed 7 times in its commits), push-run, push-update, update, update-run, branch, branch-named,
/// checkout, checkout-query, log, log-filtered, log-none, log-branches, log-users, log-dates, log-paths (each filter's
/// popover open), log-range (Select… of the dates pressed), log-range-set (the dates popover of a range picked), log-resized, log-toggled, log-scrolled, log-review, log-filemenu,
/// log-difftab (a file of the newest commit opened in a tab of its own beside a shell, `session.py` when it has one),
/// log-difftab-gone (a tab of a file of a commit the repository does not have);
/// commit-abort and log-abort press Abort in the bar of a stopped merge or rebase, for a demo repository with one;
/// commit-skip and log-skip press Skip there; commit-resolve-<kind> clicks Resolve… of a conflict no edit of the file
/// resolves (deleted, binary, link, submodule, folder), for a demo repository with a merge stopped on each, and
/// commit-resolve-delete, -replace and -keepfile then press Delete, Accept main and Keep file, which ask when the
/// demo changed the file or put untracked files in the folder after the stop; commit-fail presses Commit and branch-fail Create for fix-hooks, for a
/// demo repository whose pre-commit and post-checkout hooks print a long output and fail.
@MainActor
final class GitHarness {
    private let store: AppStore
    private let coordinator: WindowCoordinator
    private let feature: GitFeature
    private let hooks = WindowHooks()
    private let state: String
    private let root: URL

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-git-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "commit"
        let folder = AppSupportFolder(
            url: URL(filePath: environment["DRAKKAR_SUPPORT_DIR"] ?? NSTemporaryDirectory() + "drakkar-git-support")
        )
        let runner = SystemProcessRunner()
        // What a conflict's choice removes goes to a Trash in the demo folder, never the user's.
        let trash = FileFlowStore.trash(into: root.appending(path: "Trash", directoryHint: .isDirectory))
        let appState = FileAppStateStore(folder: folder)
        let homes = SandboxHomes(root: root)
        let (thisMac, thisMacHooks) = HarnessMac.make(
            folder: folder,
            trash: trash,
            storage: ThisMacHost.storage(in: folder),
            claude: homes.claude,
            home: homes.home
        )
        let git = HostGitClient(client: thisMac.client)
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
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
                        locator: LoginShellAgentLocator.claude(runner: runner),
                        writeHookFiles: { endpoint, _ in
                            ClaudeLaunchFiles(
                                settings: try ClaudeParts.writeAgentFiles(for: endpoint, in: folder, shim: nil).settings
                            )
                        }
                    )
                ]),
                hookServer: LocalHookServer(receiver: thisMacHooks),
                sessions: HostSessionStore(client: thisMac.client),
                settings: FileSettingsStore(folder: folder),
                appState: appState,
                notifier: SilentNotifier(),
                fileWatcher: watcher,
                folderWatcher: HostFolderWatcher(client: thisMac.client),
                files: ThisMacHost.fileProbe(of: thisMac.client),
                agentFiles: HostAgentFiles(client: thisMac.client),
                inventory: HostWorktrees(client: thisMac.client),
                occupancy: HostWorktrees(client: thisMac.client),
                preferences: HostProjectPreferences(client: thisMac.client),
                commandLines: DarwinProcessTable(),
                leftBehind: HostWorktrees(client: thisMac.client),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: thisMac,
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        feature = GitFeature(
            services: GitScreenServices(details: git, files: HostProjectFiles(client: thisMac.client)),
            hooks: hooks
        )
        coordinator = WindowCoordinator(
            store: store,
            pool: TerminalPool(app: terminalApp, store: store, files: LocalMacFiles()),
            hooks: hooks
        )
        var parts = WindowParts.none
        parts.git = feature
        parts.tabContent = feature.tabContent
        parts.windows = coordinator
        hooks.install(parts)
    }

    /// Opens the window and returns the harness, which the caller keeps alive.
    func shown() -> GitHarness {
        coordinator.start()
        Task { await build() }
        return self
    }

    private func build() async {
        await store.start(launchDirectory: nil)
        if state.hasPrefix("firstcommit") {
            guard let notes = await store.open(root.appending(path: "notes", directoryHint: .isDirectory)) else {
                return
            }
            await settle()
            await firstCommit(notes)
            return
        }
        guard let project = await store.open(root.appending(path: "drakkar", directoryHint: .isDirectory)) else {
            return
        }
        await settle()
        await apply(state, to: project)
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(800))
    }

    /// Buttons pressed after a state's screen opened, in order.
    private static let presses: [String: [String]] = [
        "push-run": ["Push "], "push-update": ["Push ", "Update and push"], "update-run": ["Update"],
        "commit-abort": ["Abort"], "log-abort": ["Abort"], "commit-skip": ["Skip"], "log-skip": ["Skip"],
        "commit-fail": ["Commit "], "branch-fail": ["Create"],
        "commit-resolve-delete": ["Delete"], "commit-resolve-replace": ["Accept main"],
        "commit-resolve-keepfile": ["Keep file"],
    ]

    /// The file whose Resolve… a `commit-resolve-…` state clicks.
    private static let resolved: [String: String] = [
        "commit-resolve-deleted": "helper.py", "commit-resolve-delete": "helper.py",
        "commit-resolve-binary": "Drakkar.icns", "commit-resolve-replace": "Drakkar.icns",
        "commit-resolve-link": "SETUP.md", "commit-resolve-submodule": "lib",
        "commit-resolve-folder": "config~HEAD", "commit-resolve-keepfile": "config~HEAD",
    ]

    private func apply(_ state: String, to project: ProjectStore) async {
        switch state.split(separator: "-").first.map(String.init) ?? state {
        case "commit", "amend":
            await showCommit(project, state: state)
        case "push":
            await feature.showPush(project)
            if state == "push-keys" { await pressDown(times: 7) }
        case "update":
            await feature.showUpdate(project)
        case "branch":
            let branch = await feature.showNewBranch(project)
            branch?.name = ["branch-named": "worktree-ssh-keys", "branch-fail": "fix-hooks"][state] ?? ""
        case "checkout":
            let checkout = await feature.showCheckout(project)
            await settle()
            checkout?.query = state == "checkout-query" ? "feat" : ""
        case "log":
            await showLog(project, state: state)
        default:
            break
        }
        for title in Self.presses[state] ?? [] {
            await settle()
            press(prefix: title)
        }
    }

    /// The Commit window: `commit`, `commit-workspace`, `commit-tree`, `amend`, and Resolve… clicked for
    /// `commit-resolve-…`.
    private func showCommit(_ project: ProjectStore, state: String) async {
        let message =
            "feat(daemon): own one pty per session\n\nTabs reattach after the app restarts; the daemon keeps\n"
            + "the shells and replays their output."
        let copy = state == "commit-workspace" ? project.workspaces.first ?? project.main : project.main
        let commit = await feature.showCommit(
            project,
            request: CommitRequest(copy: copy, allFiles: false, message: message) { _ in }
        )
        commit?.setAmending(state == "amend")
        if state == "commit-tree", let commit {
            // One changed file out and one untracked file in: dashed boxes on their folders.
            commit.toggle(commit.selectedPath.map { [$0] } ?? [])
            commit.toggle(Array(commit.unversioned.prefix(1).map(\.path)))
        }
        if let file = Self.resolved[state] {
            await settle()
            clickResolve(of: file)
        }
    }

    /// The Git log: `log`, `log-filtered` (branch and author), `log-none` (filters that match nothing),
    /// `log-review` (the newest commit in Review at its first file), `log-filemenu` (the menu of the newest
    /// commit's first folder in its files tree), the filters' popovers, `log-range` and `log-range-set` (the Date
    /// filter's range by Select… and with a range picked).
    private func showLog(_ project: ProjectStore, state: String) async {
        let log = feature.log(of: project)
        project.viewState.toggleGitLog()
        await settle()
        switch state {
        case "log-filtered":
            log.filters.branches = [LogBranch(ref: "main")]
            log.filters.author = "K.Novak"
        case "log-none":
            log.filters.author = "K.Novak"
            log.filters.paths = ["docs/"]
        case "log-branches", "log-users", "log-dates", "log-paths", "log-range", "log-range-set":
            await showFilter(log: log)
        case "log-review":
            guard let commit = log.commits.first else { return }
            log.select(commit.hash)
            await settle()
            feature.openInReview(project, commit: commit, path: log.selectedFiles.first?.path)
        case "log-difftab", "log-difftab-gone":
            await openCommitFile(project, log: log, gone: state == "log-difftab-gone")
        case "log-filemenu":
            await showFileMenu(log: log)
        case "log-resized", "log-toggled", "log-scrolled":
            await resizePanels(project, state: state)
        default:
            break
        }
    }

    /// The menu of the newest commit's first folder in its files tree.
    private func showFileMenu(log: GitLogStore) async {
        guard let commit = log.commits.first else { return }
        log.select(commit.hash)
        await settle()
        let files = log.selectedFiles.map { ReviewFile(path: $0.path, kind: $0.kind, additions: 0, deletions: 0) }
        guard let first = ReviewTree.rows(files).first?.path else { return }
        views(of: ChangedFilesTree.self, in: NSApp.windows.first(where: \.isVisible)?.contentView).first?
            .showMenu(forRow: first)
    }

    /// Opens a file of the newest commit in a tab of its own, as a click on it in the commit's files does; with
    /// `gone`, a file of a commit the repository does not have, the Git log closed.
    private func openCommitFile(_ project: ProjectStore, log: GitLogStore, gone: Bool) async {
        project.tabState.newTab(.shell)
        guard !gone else {
            project.viewState.toggleGitLog()
            let hash = "a41c9e2" + String(repeating: "0", count: 33)
            project.tabState.openCommitFile(
                CommitFileTab(hash: hash, path: "daemon/session.py", subject: "feat(daemon): ring buffer per session")
            )
            return
        }
        guard let commit = log.commits.first else { return }
        log.select(commit.hash)
        await settle()
        let files = log.selectedFiles.map(\.path)
        guard let path = files.first(where: { $0.hasSuffix("session.py") }) ?? files.first else { return }
        feature.openFile(project, commit: commit, path: log.repositoryPath(of: path, in: commit))
    }

    /// The sizes a drag of the sidebar's and the Git log's edges leaves (`log-resized`); with `log-toggled`, both panels
    /// are then hidden (⌘B, ⌘9) and shown again, and must come back at the dragged sizes.
    /// `log-scrolled`: a short Git log, its lists scrolled to their ends.
    private func resizePanels(_ project: ProjectStore, state: String) async {
        guard state != "log-scrolled" else {
            store.panels.resizeGitLog(to: 200)
            await scrollLists()
            return
        }
        store.panels.resizeSidebar(to: 360)
        store.panels.resizeGitLog(to: 480)
        guard state == "log-toggled" else { return }
        await settle()
        project.viewState.toggleSidebar()
        project.viewState.toggleGitLog()
        await settle()
        project.viewState.toggleSidebar()
        project.viewState.toggleGitLog()
    }

    /// New workspace in a repository without commits, then Commit all files… as its dialog does.
    private func firstCommit(_ project: ProjectStore) async {
        await project.creations.newWorkspace(agent: .shell)
        await settle()
        hooks.perform(
            .commit(
                project,
                CommitRequest(copy: project.main, allFiles: true, message: "Initial commit") { committed in
                    Task { @MainActor in
                        if committed {
                            await project.creations.firstCommitDone()
                        } else {
                            project.creations.cancelFirstCommit()
                        }
                    }
                }
            )
        )
        guard state == "firstcommit-run" else { return }
        await settle()
        press(prefix: "Commit ")
    }

    /// Scrolls the lists of the Git log to their ends, and shows their scrollers: the knob must leave no
    /// trace at its first place, and the branch tree must stay as wide as its clip view.
    private func scrollLists() async {
        let scrolls = views(of: ChromeScrollView.self, in: NSApp.windows.first(where: \.isVisible)?.contentView)
        for scroll in scrolls {
            let maxY = max((scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height, 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            scroll.reflectScrolledClipView(scroll.contentView)
            (scroll.verticalScroller as? ChromeScroller)?.noteUserScrolled()
        }
    }

    /// Sends ↓ to whatever has the keyboard, `times` times, once the screen settled.
    private func pressDown(times: Int) async {
        await settle()
        guard let window = NSApp.windows.first(where: \.isVisible) else { return }
        for _ in 0..<times {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 125
            )
            if let event { window.firstResponder?.keyDown(with: event) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Clicks Resolve… on the row of the Commit window that names `file`, wherever the list is scrolled.
    private func clickResolve(of file: String) {
        guard let window = NSApp.windows.first(where: \.isVisible) else { return }
        for label in views(of: NSTextField.self, in: window.contentView) where label.stringValue == "Resolve…" {
            guard let row = label.superview,
                views(of: NSTextField.self, in: row).contains(where: { $0.stringValue == file })
            else { continue }
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: label.convert(NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
            if let event { row.mouseDown(with: event) }
            return
        }
    }

    /// Presses the first enabled button of the window whose title starts with `prefix`.
    private func press(prefix: String) {
        press { view in
            guard let button = view as? ChromeButton else { return false }
            return button.title.hasPrefix(prefix) && button.isEnabled
        }
    }

    /// Opens the popover of the state's filter; for the Date filter's range, on a range picked three days back or by
    /// Select… without one.
    private func showFilter(log: GitLogStore) async {
        if state == "log-range-set" {
            let today = Calendar.current.startOfDay(for: Date())
            log.filters.date = .range(from: today.addingTimeInterval(-3 * 86_400), to: today)
            await settle()
        }
        let chips = ["log-branches": "Branch", "log-users": "User", "log-paths": "Paths"]
        let chip = chips[state] ?? "Date"
        press(where: { ($0 as? FilterChip)?.name == chip && !$0.isHiddenOrHasHiddenAncestor })
        guard state == "log-range" else { return }
        await settle()
        pressElement("Select…")
    }

    /// Presses the first accessibility element of the window's views labelled `label`, as VoiceOver would.
    private func pressElement(_ label: String) {
        var stack = NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
        while let view = stack.popLast() {
            let elements = (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            if let element = elements.first(where: { $0.accessibilityLabel() == label }) {
                _ = element.accessibilityPerformPress()
                return
            }
            stack += view.subviews
        }
    }

    /// Presses the first view of the window that `matches`, as VoiceOver would.
    private func press(where matches: (NSView) -> Bool) {
        guard let content = NSApp.windows.first(where: \.isVisible)?.contentView else { return }
        var stack: [NSView] = [content]
        while let view = stack.popLast() {
            if matches(view) {
                _ = view.accessibilityPerformPress()
                return
            }
            stack += view.subviews
        }
    }
}
#endif
