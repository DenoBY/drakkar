import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation
import os

/// Welcome, the first run and Settings in the states the boards draw, for comparing screenshots.
///
/// Run with `DRAKKAR_HARNESS=app` and `DRAKKAR_HARNESS_STATE=<state>`: firstrun, firstrun-missing,
/// welcome, rename, newgroup, renamegroup, search, notices, notices-flows (claude's flow changes),
/// settings-<page> (general, appearance, terminal,
/// agents, git, languages, keymap), settings-select, settings-recording, settings-search (the query in
/// `DRAKKAR_HARNESS_QUERY`, `font` without it),
/// settings-statusline (Agents with the Drakkar status line chosen), settings-flows (Mine, the default),
/// settings-flows-strict, settings-flows-open (Strict review with Reviewer open), settings-flows-hook
/// (its PreCompact hook open), settings-flows-skill (its release-notes skill folder open),
/// settings-flows-command (its Worker's "when it finishes" command open), settings-flows-check (its
/// plan check before approving a plan open), settings-flows-when (that check's When menu shown),
/// settings-flows-sets (Strict review with its Swift set expanded), settings-flows-set-open (that set
/// open, its ⋯ menu shown), settings-flows-plugin (its team-conventions plugin expanded),
/// settings-flows-unread (that plugin's copy with a broken `plugin.json`),
/// settings-flows-add (the + Add menu), settings-flows-projects (Projects…),
/// settings-flows-claude (after ✻ Edit with claude), settings-flows-import (the Import menu),
/// settings-flows-delete, -delete-set, -rename, -git, -allow (the Flows dialogs over Strict review),
/// settings-installing (Languages after Install in terminal on Java, with a `lsp.json` that changes
/// Ruby's command). settings-git opens throwaway repositories named like `~/Projects` ones; nothing of the
/// real support folder or projects is read or written.
@MainActor
final class AppScreensHarness {
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private let state: String
    private let folder: AppSupportFolder
    private let homes: SandboxHomes
    private let store: AppStore
    private let welcome: WelcomeStore
    private let screens: AppScreens
    private var window: WelcomeWindowController?

    init(terminalApp: TerminalApp) {
        state = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_STATE"] ?? "welcome"
        let url = URL(
            filePath: NSTemporaryDirectory() + "drakkar-app-harness-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        folder = AppSupportFolder(url: url)
        let runner = SystemProcessRunner()
        let git = CLIGitClient(runner: runner)
        let watcher = SystemFileWatcher()
        let locator: any ClaudeLocator =
            state == "firstrun-missing" ? MissingClaude() : LoginShellClaudeLocator(runner: runner)
        homes = SandboxHomes(root: url)
        store = AppStore(
            services: StoreServices(
                git: git,
                worktrees: homes.worktrees(git: git, runner: runner, shell: "/bin/zsh"),
                claudeLocator: locator,
                hookServer: LocalHookServer(),
                sessions: ClaudeSessionStore(home: homes.claude, watcher: watcher),
                settings: FileSettingsStore(folder: folder),
                appState: FileAppStateStore(folder: folder),
                notifier: SilentNotifier(),
                fileWatcher: watcher,
                files: SystemFileProbe(),
                writeHookSettings: { _ in HookFiles(settings: URL(filePath: "/dev/null")) },
                inventory: homes.inventory(git: git),
                ownStatusLine: homes.ownStatusLine,
                flowStore: FileFlowStore(folder: folder, watcher: watcher),
                flowImports: FlowPluginImporter(folder: folder, git: git, claudeHome: homes.claude.root)
            )
        )
        welcome = WelcomeStore(app: store, finder: ClaudeProjectScanner(home: ClaudeHome()))
        let updates = UpdateChecker(
            feed: GitHubReleaseFeed(repository: "DenoBY/drakkar"),
            currentVersion: "0.1.0",
            app: store
        )
        screens = AppScreens(
            store: store,
            updates: updates,
            terminalApp: terminalApp,
            languages: LanguageServersStore(
                scanner: SystemLanguageServerScanner(
                    locator: LanguageServerLocator(
                        environment: SessionEnvironment.current,
                        homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
                        userConfigPath: folder.file("lsp.json").path(percentEncoded: false),
                        cacheDirectory: folder.file("lsp").path(percentEncoded: false)
                    )
                )
            ),
            settingsPath: "~/Library/Application Support/Drakkar/settings.json",
            version: "0.1.0"
        )
        screens.settingsModel.flowsFolder = folder.file(FileFlowStore.folderName)
    }

    private var flowsFolder: URL { folder.file(FileFlowStore.folderName) }

    func shown() -> Self {
        writeFixture()
        Task { await build() }
        return self
    }

    private func writeFixture() {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let settings = Data(
            (state == "settings-statusline"
                ? #"{"onStart":"welcome","claudeStatusLine":"drakkar"}"#
                : state.hasPrefix("settings-flows")
                    ? #"{"onStart":"welcome","defaultFlow":"mine"}"# : #"{"onStart":"welcome"}"#).utf8
        )
        if state == "settings-statusline" {
            // The user's own statusLine, so Mine can be picked as the board draws it.
            try? manager.createDirectory(at: homes.claude.root, withIntermediateDirectories: true)
            let own = #"{"statusLine":{"type":"command","command":"~/.claude/statusline.sh"}}"#
            manager.createFile(atPath: homes.claude.settingsFile.path(percentEncoded: false), contents: Data(own.utf8))
        }
        if state.hasPrefix("settings-flows") {
            FlowsHarnessFixture.write(into: flowsFolder, brokenPlugin: state == "settings-flows-unread")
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
            projects: zip(folders, groups).map { Project(root: $0, group: $1) },
            groups: [ProjectGroup(name: "Drakkar"), ProjectGroup(name: "Clients", isCollapsed: state != "search")],
            windows: [
                WindowLayout(projects: [
                    ProjectLayout(root: kitty, workspaces: [WorkspaceLayout(path: kitty, tabs: tabs)])
                ])
            ]
        )
        if let data = try? JSONEncoder().encode(appState) {
            manager.createFile(atPath: folder.file("state.json").path(percentEncoded: false), contents: data)
        }
    }

    private func build() async {
        await store.start(launchDirectory: nil)
        screens.start()
        if state.hasPrefix("settings") {
            await prepareSettings()
            showSettings()
            return
        }
        let controller = WelcomeWindowController(
            welcome: welcome,
            version: "0.1.0",
            openFolder: {},
            openSettings: { [weak self] in self?.screens.openSettings(page: nil) }
        )
        window = controller
        controller.present()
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
            break
        }
    }

    /// Opens the projects the PROJECTS list shows, or settles the flows; nothing is written into projects.
    private func prepareSettings() async {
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
            await FlowsHarnessFixture.settle(store, projects: projects)
        }
        if state == "settings-flows-claude" {
            screens.settingsModel.flowsPage.agentOpened = FlowsPageState.AgentTab(
                flow: "mine",
                agent: .claude,
                project: "drakkar",
                tabID: UUID()
            )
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
                log.error("Demo repository: \(String(bytes: result.stderr, encoding: .utf8) ?? "", privacy: .public)")
            }
        } catch {
            log.error("Demo repository: \(String(describing: error), privacy: .public)")
        }
    }

    /// Notices with links, stacked up the window, that stay until closed: short and long details.
    private func showNotices(in window: NSWindow?) {
        guard let window else { return }
        let notices = [
            NoticeView.serverNotInstalled(
                "pyright",
                message: "pyright-langserver not installed — run: brew install pyright",
                installInTerminal: { _ in }
            ),
            NoticeView.serverNotInstalled(
                "intelephense",
                message: "intelephense not installed — run: npm install -g intelephense"
            ),
            NoticeView.serverNotInstalled(
                "sourcekit-lsp",
                message: "sourcekit-lsp not installed — it ships with Xcode: xcode-select --install"
            ),
            NoticeView(
                dot: .done,
                title: "Updated main: 3 commits, 5 files",
                detail: "Rebased onto origin/main · your 2 commits moved on top, stash kept",
                actionTitle: "View commits"
            ),
            NoticeView(
                dot: .done,
                title: "Initialized git in drakkar",
                detail: "Branch main · nothing committed yet",
                actionTitle: "Commit…"
            ),
        ]
        for notice in notices.reversed() { notice.show(in: window, lifetime: .seconds(3600)) }
    }

    /// The flow notices of `Settings.dc.html` (picture 2), as claude's flow tools raise them.
    private func showFlowNotices(in window: NSWindow?) {
        guard let window else { return }
        let links = { (allow: Bool) in
            (allow ? [NoticeLink("Allow") {}] : []) + [NoticeLink("Show") {}, NoticeLink("Undo") {}]
        }
        let notices = [
            NoticeView(
                mark: .agent(AgentKind.claude.mark),
                title: "claude added a check · swift test",
                detail: "claude in drakkar · fix-reattach",
                links: links(true)
            ),
            NoticeView(
                mark: .agent(AgentKind.claude.mark),
                title: "claude changed a role · Reviewer",
                detail: "claude in drakkar · main",
                links: links(false)
            ),
            NoticeView(
                mark: .agent(AgentKind.claude.mark),
                title: "claude created a flow · Docs only",
                detail: "claude in drakkar · main",
                links: links(false)
            ),
            NoticeView(
                mark: .agent(AgentKind.claude.mark),
                title: "Couldn’t allow: it changed since it was shown",
                detail: "look at it again",
                links: [NoticeLink("Show") {}]
            ),
        ]
        for notice in notices.reversed() { notice.show(in: window, lifetime: .seconds(3600)) }
    }

    /// Settings › Flows in the state named, the flows of ``FlowsHarnessFixture``.
    private func showFlowsSettings() {
        let model = screens.settingsModel
        screens.openSettings(page: "flows")
        switch state {
        case "settings-flows-strict", "settings-flows-open", "settings-flows-hook", "settings-flows-skill",
            "settings-flows-command", "settings-flows-check", "settings-flows-when":
            model.flowsPage.flow = "strict-review"
            let opened = [
                "settings-flows-open": "reviewer", "settings-flows-hook": "precompact",
                "settings-flows-command": "worker-done", "settings-flows-check": "plan-gate",
                "settings-flows-when": "plan-gate",
            ]
            if let line = opened[state] ?? (state == "settings-flows-skill" ? "release-notes" : nil) {
                model.flowsPage.open(line)
            }
            if state == "settings-flows-when" {
                model.openMenu = "flows.select.When"
            }
        case "settings-flows-sets", "settings-flows-set-open", "settings-flows-plugin", "settings-flows-unread":
            model.flowsPage.flow = "strict-review"
            if state == "settings-flows-plugin" {
                model.flowsPage.toggleExpanded("plugin:team", in: "strict-review")
            } else {
                model.flowsPage.toggleExpanded("swift", in: "strict-review")
            }
            if state == "settings-flows-set-open" {
                model.flowsPage.openSet("swift", in: "strict-review")
                model.openMenu = "flows.block.swift"
            }
        case "settings-flows-add", "settings-flows-import":
            model.openMenu = state == "settings-flows-add" ? "flows.add" : "flows.import"
        case "settings-flows-projects":
            model.openMenu = "flows.projects"
        default:
            showFlowsDialog()
        }
    }

    /// A Flows dialog over Strict review, for the dialog states.
    private func showFlowsDialog() {
        let dialogs = ["delete", "delete-set", "rename", "git", "allow"].map { "settings-flows-" + $0 }
        guard dialogs.contains(state) else { return }
        let model = screens.settingsModel
        model.flowsPage.flow = "strict-review"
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

    private func showSettings() {
        let page = state.split(separator: "-").dropFirst().first.map(String.init)
        let model = screens.settingsModel
        if state.hasPrefix("settings-flows") {
            showFlowsSettings()
            return
        }
        switch state {
        case "settings-select":
            screens.openSettings(page: "appearance")
            model.openMenu = "font"
        case "settings-recording":
            screens.openSettings(page: "keymap")
            model.recording = "commit"
        case "settings-statusline":
            screens.openSettings(page: "agents")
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

private struct MissingClaude: ClaudeLocator {
    func locate(configuredPath: String?) async -> ClaudeLocation { .notFound(configuredPath: nil) }
    func forget() async {}
}

private struct SilentNotifier: Notifier {
    var activations: AsyncStream<String> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { false }
    func post(_ notification: AgentNotification) async {}
    func clear(tabID: String) async {}
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { $0.yield(0) } }
}
