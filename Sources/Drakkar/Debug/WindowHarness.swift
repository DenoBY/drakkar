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
import Synchronization

/// The project window on made-up projects, in the states listed below, for comparing screenshots.
///
/// Run with `DRAKKAR_HARNESS=window`, `DRAKKAR_DEMO_ROOT=<folder for the demo projects>`, `DRAKKAR_FAKE_CLAUDE=<script
/// standing in for claude>` and `DRAKKAR_HARNESS_STATE=<state>`: main, inbox (the Inbox with its sample results),
/// close, closepane (Close the pane? over a shell
/// running `npm run dev`), closepane-live (⌘W on real shells, see `closeLivePanes`), closetab, closetab-two,
/// closeothers (see `askToCloseTabs`), ctxrow, ctxmain, ctxtab, newtab, wsmenu, split, branch, rename, nw, nwtaken,
/// nwname, nw-machines (-menu, -dev, -only: ``MachinesHarnessFixture``), created, exited (ring-buffer's claude
/// exited with 1), exited-clean (the same with 0), notfound, wserror,
/// nogit, nogit-init, firstcommit, multi, multi-nw, multi-add, multi-added, multi-branch, multi-log, multi-runsetup,
/// multi-setupfailed (a folder of several repositories, see `multiRepo(in:)`),
/// gitlog, gitlog-sessions, gitlog-files, gitlog-nosidebar, resized, resized-files, picker, picker-search,
/// picker-empty, picker-long, notices, notices-history (the history open under the bell: missed rows with rings, a
/// joined ×2, an Undo with its time left, the lost hook server pinned on top), tabdrag (the main checkout's claude tab
/// dragged over a shell tab), ctxpane, movetab, moveto, dragstart, dragnew, dragtab, dragother, dropleft, dropswap,
/// drophover, dropopened, worktrees (agents' copies, a missing workspace and EXTERNAL, closed), worktrees-open (the
/// same, every group open), worktrees-many (thirty copies under docs-update, two of them with work; main holds one tab
/// of claude and a shell, docs-update two tabs), worktrees-cleanup (the same with Clean up's confirmation open),
/// wssettings, wssettings-oneline (a one-line setup), wssettings-repo, wssettings-agent (claude saved setup, teardown
/// and the copy list with `save_workspace_settings` while the sheet was open: the box with Allow), wssettings-visible
/// (wssettings with a `CLAUDE.local.md` git neither tracks nor ignores: Ignore on this Mac), wssettings-project (the
/// settings in `.drakkar/workspace/workspace.json`), wssettings-moveback (the same with This Mac pressed: Move settings
/// back to this Mac?), setupquestion (⌘N in a project never set up with an ignored `vendor/`: Set up workspaces for
/// drakkar?), notices-wssetup (claude's `create_workspaces` in that project, then its `save_workspace_settings`: both
/// notices), runsetup, runsetup-full (the same with a full setup in the file), setupskipped, setupfailed,
/// wssettings-full (wssettings with a full setup), fullsetup-menu (ring-buffer's row menu with Run full setup),
/// fullsetup-menu-off (ws-4's after its setup failed: Run full setup off, "setup failed"), fullsetup-menu-stop
/// (ring-buffer's while its full setup runs: Stop full setup), fullsetupfailed (ring-buffer's full setup exited with 1:
/// the strip under its claude), synced (Workspace settings of a project that keeps `CLAUDE.md` and `.claude/` out of
/// git, with a copied `Vendor/`), synced-docs (the same with `docs/` synced), synced-notignored (the same with
/// `notes/`, which git sees, copied: Ignore on this Mac under it), synced-add (both presets removed, the menu of Add
/// file or folder open), synced-project (the list in `.drakkar/workspace/workspace.json`, read-only), shareddb-dialog
/// and shareddb-strip (a `.env` that names a database, no setup), rowmenu (docs-update's tab closed, its row clicked:
/// the New items) and rowmenu-main (the same for the main checkout), context
/// (status line updates: ring-buffer's claude at 81% of its context, fix-reattach's at 58%, docs-update's at 7%),
/// notstarted (fix-reattach's shell marked as refused by libghostty once its terminal is up), tabs-many (eleven tabs
/// and nine projects that do not fit, fix-reattach active, the ▾ list of the tabs open), tabs-many-projects (the same
/// with the ▾ list of the projects open), tabs-many-closed (the same with no list open), terminal-find (⌘F in
/// fix-reattach's shell after long output) and terminal-scroller (the same shell, the pointer over its scroller),
/// tabrows (main's tabs listed: its first claude at 81% waiting on one agent, a claude at 53% working and a shell), for
/// the narrow sidebars of `DRAKKAR_HARNESS_SIDEBAR`, tabrows-copies (the same with the first claude's copies open under
/// its tab, one of them +327 −31), tabrows-mixed (tabrows with two more claude tabs, one asking and one done),
/// tabtitles (main's tabs by every kind of title: a rename, Claude Code's, a first prompt, two new sessions, a shell
/// running `npm run dev` and one at its prompt), tabtitles-menu (the same with the menu of a tab's row open) and
/// tabtitles-rename (the same with that row's name in its field), onetab (YOUR BRANCH clean with its one claude tab
/// folded into its row at 61%, ring-buffer's claude at 81%, fix-reattach's at 58%) and onetab-dirty (the same with
/// the main checkout uncommitted).
/// `DRAKKAR_HARNESS_SIDEBAR=<points>` sets the sidebar's width. remote-*: the window
/// with servers (``RemoteScreensHarness``).
/// notices-missed and notices-problem: notices-history with the history closed, the bell orange, or red with the
/// lost hook server.
@MainActor
final class WindowHarness {
    private let store: AppStore
    private let welcome: WelcomeStore
    private let coordinator: WindowCoordinator
    private let demo: DemoServices
    private let state: String
    /// True for the states with thirty copies under docs-update.
    private let manyCopies: Bool
    private let root: URL
    private let pool: TerminalPool
    /// The Git screens of the states that show them: the root's branch menu and its Git log.
    private let gitFeature: GitFeature?
    private let backlog: BacklogMode
    /// The servers of the remote states (``RemoteScreensHarness``).
    private let remote: RemoteScreensHarness?
    /// The machines New workspace offers in the nw-machines states.
    private let places: HarnessProjectPlaces?

    init(terminalApp: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        root = URL(filePath: environment["DRAKKAR_DEMO_ROOT"] ?? NSTemporaryDirectory() + "drakkar-demo")
        state = environment["DRAKKAR_HARNESS_STATE"] ?? "main"
        manyCopies = state == "worktrees-many" || state == "worktrees-cleanup"
        let claude = URL(filePath: environment["DRAKKAR_FAKE_CLAUDE"] ?? "/usr/bin/true")
        let homes = SandboxHomes(root: root)
        let trash = FileFlowStore.trash(into: root.appending(path: "Trash", directoryHint: .isDirectory))
        let thisMac = HarnessMac.make(
            folder: AppSupportFolder(url: root.appending(path: "host", directoryHint: .isDirectory)),
            trash: trash,
            storage: .inMemory,
            claude: homes.claude,
            home: homes.home
        ).host
        demo = DemoServices(
            root: root,
            claude: claude,
            thisMac: thisMac.client,
            withCopies: state.hasPrefix("worktrees") || state == "tabrows-copies",
            manyCopies: manyCopies,
            realCommandLines: state == "closepane-live",
            asksFirstWorkspaceSetup: state == "setupquestion",
            visibleToGit: Self.visibleToGit(in: state),
            cleanMain: state == "onetab",
            backlog: BacklogHarness.storage(for: state),
            losesHookServer: state == "notices-history" || state == "notices-problem"
        )
        var services = demo.services
        if state == "inbox" || state.hasPrefix("remote-inbox") {
            services.automations = InboxHarnessServices.make(root: root)
        }
        // The "+" menu with servers lists the projects that live only on them.
        if state == "remote-picker" { services.appState = DemoAppState(projects: RemoteScreensHarness.serverProjects) }
        store = AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        if let width = environment["DRAKKAR_HARNESS_SIDEBAR"].flatMap(Double.init) {
            store.panels.resizeSidebar(to: width)
        }
        welcome = WelcomeStore(app: store, finder: DemoFinder(root: root), home: root)
        pool = TerminalPool(app: terminalApp, store: store, files: LocalMacFiles())
        let hooks = WindowHooks()
        backlog = BacklogMode(hooks: hooks)
        remote = state.hasPrefix("remote") ? RemoteScreensHarness(state: state) : nil
        places = state.hasPrefix("nw-machines") ? HarnessProjectPlaces(state: state) : nil
        if state == "multi-branch" || state == "multi-log" {
            gitFeature = GitFeature(
                services: GitScreenServices(details: DemoGitDetails(), files: DemoFileReader()),
                hooks: hooks
            )
        } else {
            gitFeature = nil
        }
        coordinator = WindowCoordinator(store: store, pool: pool, hooks: hooks, projectList: welcome)
        var parts = WindowParts.none
        parts.backlog = backlog
        parts.places = places
        parts.git = gitFeature
        parts.tabContent = gitFeature?.tabContent ?? [:]
        parts.windows = coordinator
        remote?.add(to: &parts)
        hooks.install(parts)
    }

    /// The files git neither tracks nor ignores in `state`, until Ignore on this Mac.
    private static func visibleToGit(in state: String) -> Set<String> {
        switch state {
        case "wssettings-visible": ["CLAUDE.local.md"]
        case "synced-notignored": ["notes"]
        case _ where state.hasPrefix("multi-wssettings-waits"): [".env", ".env.local", ".env.testing"]
        default: []
        }
    }

    func show() {
        coordinator.start()
        Task { await build() }
    }

    private func path(_ name: String) -> URL {
        root.appending(path: name, directoryHint: .isDirectory)
    }

    private func build() async {
        for folder in [
            "drakkar/.worktrees/fix-reattach", "drakkar/.worktrees/ring-buffer", "drakkar/.worktrees/docs-update",
            "backend", "meridian", "notes",
        ] {
            try? FileManager.default.createDirectory(at: path(folder), withIntermediateDirectories: true)
        }
        await store.start(launchDirectory: nil)
        guard let drakkar = await store.open(path("drakkar")) else { return }
        let window = store.appWindows.window(of: drakkar)
        await store.open(path("backend"), in: window)
        await store.open(path("meridian"), in: window)
        if state.hasPrefix("nogit") || state == "firstcommit" {
            guard let notes = await store.open(path("notes"), in: window) else { return }
            notes.tabState.newTab(.claude)
            store.appWindows.select(notes)
            await settle()
            injectStatus(notes)
            await nogit(notes)
            return
        }
        if state.hasPrefix("multi") {
            await multiRepo(in: window)
            return
        }
        prepareWorkspaceFiles()
        // The project read its settings before they were written, and the demo's folder tells it of no change.
        await drakkar.settings.reload()
        store.appWindows.select(drakkar)
        await fillDrakkar(drakkar)
        await settle()
        if state == "notices", let main = drakkar.tabs.first { drakkar.tabState.activate(main) }
        injectStatus(drakkar)
        await settle()
        if state.hasPrefix("picker") {
            await showPicker(drakkar)
            return
        }
        if let remote {
            await showRemote(remote, drakkar)
            return
        }
        if await showSetup(drakkar) { return }
        await apply(state, to: drakkar)
    }

    // MARK: - Project picker

    /// Opens the recent projects and closes them again, each in its group: Welcome lists them, not open.
    private func listRecentProjects(in window: WindowModel) async {
        let more = state == "picker-long" ? Self.moreRecentProjects.map { ($0, String?.none) } : []
        for (folder, group) in more + Self.recentProjects {
            try? FileManager.default.createDirectory(at: path(folder), withIntermediateDirectories: true)
            guard let project = await store.open(path(folder), in: window) else { continue }
            store.appWindows.closeProject(project)
            if let group { store.knownProjects.moveKnownProject(project.project.root, toGroup: group) }
        }
    }

    /// Projects of the Welcome list that are not open, in their groups, as the project picker lists them.
    private static let recentProjects: [(path: String, group: String?)] = [
        ("ml", nil), (".config/kitty-config", nil), ("clients/landing", "Clients"), ("clients/shop-web", "Clients"),
    ]
    /// More of them for the long list that scrolls.
    private static let moreRecentProjects = [
        "api-gateway", "billing", "dotfiles", "infra", "mobile-app", "notes-site", "scripts", "website",
    ]

    /// The picker under "+": shop-api open in a second window, recent projects on Welcome.
    private func showPicker(_ drakkar: ProjectStore) async {
        guard let window = store.appWindows.window(of: drakkar) else { return }
        await listRecentProjects(in: window)
        try? FileManager.default.createDirectory(at: path("clients/shop-api"), withIntermediateDirectories: true)
        guard let shop = await store.open(path("clients/shop-api"), in: window) else { return }
        store.knownProjects.moveKnownProject(shop.project.root, toGroup: "Clients")
        let frame = window.frame.map { WindowGeometry(x: $0.x + 80, y: $0.y - 80, width: $0.width, height: $0.height) }
        store.appWindows.detach(shop, frame: frame)
        store.appWindows.select(drakkar)
        await settle()
        guard let nsWindow = NSApp.windows.first(where: { $0.title == "drakkar" }),
            let controller = nsWindow.windowController as? ProjectWindowController
        else { return }
        controller.openProjectPicker(nil)
        await settle()
        switch state {
        case "picker-search": typeName("clients", in: nsWindow)
        case "picker-empty": typeName("zebra", in: nsWindow)
        case "picker-long":
            let list = views(of: NSScrollView.self, in: nsWindow.contentView).last
            if let document = list?.documentView { document.scroll(NSPoint(x: 0, y: document.frame.height)) }
        default: break
        }
    }

    private func fillDrakkar(_ project: ProjectStore) async {
        let shell = project.tabs.first
        if state.hasPrefix("onetab") {
            let claude = project.mainTabs.first { $0.agentPane != nil } ?? project.tabState.newTab(.claude)
            for tab in project.mainTabs where tab !== claude { project.tabState.requestClose(tab) }
        } else if manyCopies {
            let tab = shell ?? project.tabState.newTab(.claude)
            project.tabState.split(.sideBySide, kind: tab.agentPane == nil ? .claude : .shell, in: tab)
        } else {
            if let shell { project.tabState.split(.sideBySide, kind: .shell, in: shell) }
            project.tabState.newTab(.claude)
        }
        for name in ["fix-reattach", "ring-buffer", "docs-update"] {
            guard let workspace = project.workspaces.first(where: { $0.folderName == name }) else { continue }
            project.tabState.open(workspace)
            await settle(0.4)
        }
        // A workspace gets a second tab only by moving a pane out of its first.
        if manyCopies, let docs = project.workspaces.first(where: { $0.folderName == "docs-update" }),
            let tab = project.tabState.tab(for: docs),
            let pane = project.tabState.split(.sideBySide, kind: .shell, in: tab)
        {
            project.tabState.move(pane, to: .newTabAfter(tab.id))
        }
        if let fix = project.workspaces.first(where: { $0.folderName == "fix-reattach" }),
            let tab = project.tabState.tab(for: fix)
        {
            project.tabState.activate(tab)
            project.tabState.split(.sideBySide, kind: .shell, in: tab)
            project.tabState.split(.stacked, kind: .shell, in: tab)
            if let first = tab.orderedPanes.first { tab.focusedPaneID = first.id }
        }
    }

    /// Sends the hook events that put the agents in their statuses: fix-reattach waits for a
    /// permission, docs-update is done, the rest work.
    ///
    /// Drakkar counts as in the background meanwhile, so the agents raise no notices in the window;
    /// only the notices state draws them.
    private func injectStatus(_ project: ProjectStore) {
        store.appWindows.isActive = state == "notices"
        defer { store.appWindows.isActive = true }
        for tab in project.tabs {
            guard let pane = tab.agentPane else { continue }
            let name = project.workspace(of: tab).folderName
            let session = pane.sessionID ?? UUID().uuidString
            func send(_ event: ClaudeHookEvent.Name, tool: String? = nil) {
                store.handle(ClaudeHookEvent(name: event, sessionID: session, agentID: pane.agentID, toolName: tool))
            }
            send(.sessionStart)
            send(.userPromptSubmit)
            switch name {
            case "fix-reattach": send(.permissionRequest, tool: "Bash: python3 -m pytest")
            case "docs-update": send(.stop)
            default: if manyCopies, project.workspace(of: tab).isMain { send(.stop) }
            }
            if let percent = contextPercent(of: name, isMain: project.workspace(of: tab).isMain) {
                let context = AgentUsage.Context(
                    usedTokens: percent * 10_000,
                    windowSize: 1_000_000,
                    percent: percent
                )
                store.agentRuns.noteUsage(
                    AgentUsage(model: "Opus 5.5", context: context),
                    by: .claude,
                    ofAgent: pane.agentID
                )
            }
        }
        if state != "notices" { project.markAllSeen() }
    }

    /// The share of its context window the agent of the copy `name` reports in the states that show meters.
    private func contextPercent(of name: String, isMain: Bool) -> Int? {
        switch state {
        case "context": ["ring-buffer": 81, "fix-reattach": 58, "docs-update": 7][name]
        case _ where state.hasPrefix("onetab"): isMain ? 61 : ["ring-buffer": 81, "fix-reattach": 58][name]
        default: nil
        }
    }

    private func apply(_ state: String, to project: ProjectStore) async {
        // These need no key window: the harness may run behind the apps the user works in.
        if changeTabs(state, project: project) { return }
        if state.hasPrefix("rowmenu") {
            showRowMenu(state == "rowmenu" ? "docs-update" : nil, project: project)
            return
        }
        if state.hasPrefix("worktrees") {
            await showWorktrees(project, open: state != "worktrees")
            return
        }
        let scripted: [String: @MainActor (ProjectStore) async -> Void] = [
            "tabdrag": dragTab, "closepane-live": closeLivePanes, "notstarted": markShellNotStarted,
            "tabs-many": showManyTabs, "tabs-many-projects": showManyTabs, "tabs-many-closed": showManyTabs,
            "terminal-find": showTerminalFind, "terminal-scroller": showTerminalFind,
            "notices-history": showNoticeHistory, "notices-missed": showNoticeHistory,
            "notices-problem": showNoticeHistory, "tabrows": showTabRows, "tabrows-copies": showTabRows,
            "tabrows-mixed": showTabRows, "tabtitles": showTabTitles, "tabtitles-menu": showTabTitles,
            "tabtitles-rename": showTabTitles,
        ]
        if let script = scripted[state] {
            await script(project)
            return
        }
        if state == "closepane" {
            project.tabState.newTab(.shell)
            project.tabState.requestCloseFocusedPane(.program(pid: 1))
            return
        }
        if state.hasPrefix("closetab") || state == "closeothers" {
            askToCloseTabs(project)
            return
        }
        let anyController = NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
        if let controller = anyController, let window = controller.window,
            await movePane(state, project: project, controller: controller, window: window)
        {
            return
        }
        // Behind the user's apps no window is in front; the menus open in the project window all the same.
        guard let controller = coordinator.frontController ?? anyController, let window = controller.window else {
            return
        }
        if openMenu(state, project: project, controller: controller, window: window) { return }
        if state.hasPrefix("backlog") {
            await BacklogHarness.show(state, project: project, mode: backlog, window: window)
            return
        }
        await runFlow(state, project: project, controller: controller, window: window)
    }

    /// The questions of × on a tab with programs: closetab (a shell running `npm run dev`),
    /// closetab-two (a split tab running `npm run dev` and `vim notes.md`) and closeothers (Close other
    /// tabs from fix-reattach: the main checkout's shell runs `npm run dev`, docs-update's `vim notes.md`).
    private func askToCloseTabs(_ project: ProjectStore) {
        switch state {
        case "closetab":
            let tab = project.tabState.newTab(.shell)
            guard let pane = tab.focusedPane else { return }
            project.tabState.requestClose(tab, foregrounds: [pane.id: .program(pid: DemoCommandLines.npm)])
        case "closetab-two":
            let tab = project.tabState.newTab(.shell)
            guard let left = tab.focusedPane, let right = project.tabState.split(.sideBySide, kind: .shell, in: tab)
            else {
                return
            }
            let foregrounds: [UUID: PaneForeground] = [
                left.id: .program(pid: DemoCommandLines.npm), right.id: .program(pid: DemoCommandLines.vim),
            ]
            project.tabState.requestClose(tab, foregrounds: foregrounds)
        default:
            let tab = { (name: String) in
                project.workspaces.first { $0.folderName == name }.flatMap(project.tabState.tab(for:))
            }
            guard let fix = tab("fix-reattach"), let docs = tab("docs-update"),
                let shell = project.tabState.newTab(.shell).focusedPane,
                let vim = project.tabState.split(.sideBySide, kind: .shell, in: docs)
            else { return }
            let foregrounds: [UUID: PaneForeground] = [
                shell.id: .program(pid: DemoCommandLines.npm), vim.id: .program(pid: DemoCommandLines.vim),
            ]
            project.tabState.closeOtherTabs(than: fix, foregrounds: foregrounds)
        }
    }

    /// The main checkout's claude tab dragged most of the way over a shell tab, which slid aside.
    private func dragTab(_ project: ProjectStore) async {
        if project.mainTabs.count < 2 { project.tabState.newTab(.shell) }
        guard let claude = project.mainTabs.first else { return }
        project.tabState.activate(claude)
        await settle()
        for window in NSApp.windows {
            for area in views(of: WorkspacesArea.self, in: window.contentView) where !area.isHiddenOrHasHiddenAncestor {
                area.tabStrip.previewTabDrag(of: claude, by: 80)
            }
        }
    }

    /// Lists the tabs of the active workspace with their context meters and background work.
    private func showTabRows(_ project: ProjectStore) async {
        func report(_ percent: Int, for pane: PaneModel) {
            let context = AgentUsage.Context(usedTokens: percent * 10_000, windowSize: 1_000_000, percent: percent)
            store.agentRuns.noteUsage(
                AgentUsage(model: "Opus 5.5", context: context),
                by: .claude,
                ofAgent: pane.agentID
            )
        }
        func send(
            _ pane: PaneModel,
            _ event: ClaudeHookEvent.Name,
            subagent: String? = nil,
            running: Set<String>? = nil
        ) {
            store.handle(
                ClaudeHookEvent(
                    name: event,
                    sessionID: pane.sessionID ?? "session",
                    agentID: pane.agentID,
                    subagentID: subagent,
                    backgroundAgents: running
                )
            )
        }
        let waiting = project.tabs.first { project.workspace(of: $0).isMain && $0.agentPane != nil }
        if let waiting { project.tabState.activate(waiting) }
        let working = project.tabState.newTab(.claude)
        _ = project.tabState.newTab(.shell)
        let mixed =
            state == "tabrows-mixed" ? [project.tabState.newTab(.claude), project.tabState.newTab(.claude)] : []
        try? await Task.sleep(for: .seconds(1))
        for (index, tab) in mixed.enumerated() {
            guard let pane = tab.agentPane else { continue }
            send(pane, .sessionStart)
            send(pane, .userPromptSubmit)
            send(pane, index == 0 ? .permissionRequest : .stop)
        }
        if let pane = waiting?.agentPane {
            if state == "tabrows-copies" {
                store.handle(
                    ClaudeHookEvent(
                        name: .sessionStart,
                        sessionID: DemoWorktreeCopies.tabSession,
                        agentID: pane.agentID,
                        source: "resume"
                    )
                )
            }
            send(pane, .userPromptSubmit)
            send(pane, .subagentStart, subagent: "a1")
            send(pane, .stop, running: ["a1"])
            report(81, for: pane)
        }
        if let pane = working.agentPane {
            send(pane, .sessionStart)
            send(pane, .userPromptSubmit)
            report(53, for: pane)
        }
        if let waiting { project.tabState.activate(waiting) }
        project.markAllSeen()
        guard state == "tabrows-copies" else { return }
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        for window in NSApp.windows {
            for sidebar in views(of: WorkspacesSidebar.self, in: window.contentView) { sidebar.openWorktreeGroups() }
        }
    }

    /// Main's tabs by every kind of title, with the menu of the first prompt's row or its rename for the states that
    /// show them.
    private func showTabTitles(_ project: ProjectStore) async {
        func prompt(_ pane: PaneModel?, _ text: String, title: String? = nil) {
            guard let pane else { return }
            let session = pane.sessionID ?? UUID().uuidString
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
            store.handle(
                ClaudeHookEvent(
                    name: .userPromptSubmit,
                    sessionID: session,
                    agentID: pane.agentID,
                    sessionTitle: title,
                    prompt: text
                )
            )
        }
        let renamed = project.tabs.first { project.workspace(of: $0).isMain && $0.agentPane != nil }
        let titled = project.tabState.newTab(.claude)
        let prompted = project.tabState.newTab(.claude)
        _ = (project.tabState.newTab(.claude), project.tabState.newTab(.claude))
        let running = project.tabState.newTab(.shell)
        _ = project.tabState.newTab(.shell)
        try? await Task.sleep(for: .seconds(1.5))
        if let renamed { project.tabState.rename(renamed, to: "api docs") }
        prompt(titled.agentPane, "Fix the replay", title: "Fix reattach replay after daemon refactor")
        prompt(
            prompted.agentPane,
            "@daemon/conn.py Add ring buffer for scrollback lines\nso reattach replays the screen"
        )
        // As zsh titles the tab with the command it runs, past its prompt's own title.
        running.focusedPane?.terminalTitle = "npm run dev"
        project.tabState.activate(prompted)
        project.markAllSeen()
        let controller = NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
        guard state != "tabtitles", let window = controller?.window else { return }
        await settle(0.5)
        if state == "tabtitles-rename" {
            project.viewState.beginRename(.tabRow(prompted.id))
            return
        }
        let title = project.tabState.title(of: prompted)
        let row = views(of: TabRowView.self, in: window.contentView).first { row in
            views(of: NSTextField.self, in: row).contains { $0.stringValue == title }
        }
        guard let row else { return }
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let event = NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
        if let event { row.rightMouseDown(with: event) }
    }

    /// Strips that scroll: shell tabs after the
    /// workspaces and projects after meridian until neither fits, fix-reattach active.
    private func showManyTabs(_ project: ProjectStore) async {
        for name in ["tests", "build", "logs", "server", "preview", "lint"] {
            project.tabState.rename(project.tabState.newTab(.shell), to: name)
        }
        guard let window = store.appWindows.window(of: project) else { return }
        for name in ["mobile-app", "infra", "docs-site", "payments", "analytics", "design-system"] {
            try? FileManager.default.createDirectory(at: path(name), withIntermediateDirectories: true)
            await store.open(path(name), in: window)
        }
        store.appWindows.select(project)
        if let fix = project.workspaces.first(where: { $0.folderName == "fix-reattach" }),
            let tab = project.tabState.tab(for: fix)
        {
            project.tabState.activate(tab)
        }
        await settle()
        guard state != "tabs-many-closed" else { return }
        for nsWindow in NSApp.windows {
            if state == "tabs-many-projects" {
                // The title bar may sit beside the content view, in the window's frame view.
                views(of: TitleBarView.self, in: nsWindow.contentView?.superview).first?.showAllProjectsMenu()
            } else {
                views(of: WorkspacesArea.self, in: nsWindow.contentView).first { !$0.isHiddenOrHasHiddenAncestor }?
                    .tabStrip.showAllTabsMenu()
            }
        }
    }

    /// ring-buffer's folder goes missing while its tab runs; the copies' activity is read as when a
    /// group opens.
    private func showWorktrees(_ project: ProjectStore, open: Bool) async {
        await demo.markMissing("ring-buffer")
        await project.refreshGit()
        await project.worktrees.refreshBusy()
        guard open else { return }
        for window in NSApp.windows {
            for sidebar in views(of: WorkspacesSidebar.self, in: window.contentView) {
                sidebar.openWorktreeGroups()
                await settle(0.5)
                if state == "worktrees-cleanup",
                    let docs = project.workspaces.first(where: { $0.folderName == "docs-update" })
                {
                    sidebar.confirmCleanup(under: docs.path)
                    await settle(0.5)
                }
                // EXTERNAL is at the bottom, under the fold.
                if state == "worktrees-open", let scroll = sidebar.enclosingScrollView {
                    let bottom = max(0, sidebar.frame.height - scroll.contentView.bounds.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
    }

    /// The states that move a pane into a tab: the pane menu, ⌃⌘T, the Move to list and the drag over
    /// the strip; false when the state is none of them.
    ///
    /// fix-reattach's tab holds claude, a shell on the right and one under it; the right one moves.
    private func movePane(
        _ state: String,
        project: ProjectStore,
        controller: ProjectWindowController,
        window: NSWindow
    ) async -> Bool {
        let states = [
            "ctxpane", "movetab", "moveto", "dragstart", "dragnew", "dragtab", "dragother", "dropleft", "dropswap",
            "drophover", "dropopened",
        ]
        guard states.contains(state),
            let fix = project.workspaces.first(where: { $0.folderName == "fix-reattach" }),
            let tab = project.tabState.tab(for: fix), tab.orderedPanes.count > 2,
            let area = views(of: WorkspacesArea.self, in: window.contentView).first(where: {
                !$0.isHiddenOrHasHiddenAncestor
            })
        else { return false }
        let pane = tab.orderedPanes[1]
        tab.focusedPaneID = pane.id
        switch state {
        case "ctxpane":
            area.showHeaderMenu(of: pane)
        case "movetab", "moveto", "dragtab", "drophover", "dropopened":
            project.tabState.move(pane, to: .newTabAfter(tab.id))
            await settle()
            await showMoved(state, pane: pane, from: tab, project: project, area: area)
        case "dropleft", "dropswap":
            await settle()
            area.previewHeaderDrop(of: pane, onto: tab.orderedPanes[0], zone: state == "dropleft" ? .left : .middle)
        case "dragstart":
            area.previewHeaderDrag(of: pane, over: nil)
        case "dragnew":
            area.previewHeaderDrag(of: pane, over: tab, edgeAfter: true)
        default:
            let ring = project.workspaces.first { $0.folderName == "ring-buffer" }
            area.previewHeaderDrag(of: pane, over: ring.flatMap(project.tabState.tab(for:)))
        }
        return true
    }

    /// After ⌃⌘T moved `pane` out of `tab`: the Move to list of the shell left there, or a drag of
    /// the pane resting on `tab` or dropping on its last pane once it opened.
    private func showMoved(
        _ state: String,
        pane: PaneModel,
        from tab: TabModel,
        project: ProjectStore,
        area: WorkspacesArea
    ) async {
        guard let last = tab.orderedPanes.last else { return }
        switch state {
        case "moveto":
            project.tabState.activate(tab)
            tab.focusedPaneID = last.id
            await settle()
            (area.window?.windowController as? ProjectWindowController)?.movePaneToTab(nil)
        case "dragtab":
            area.previewHeaderDrag(of: pane, over: tab)
        case "drophover":
            area.previewHeaderDrag(of: pane, over: tab, rest: 0.62)
        case "dropopened":
            project.tabState.activate(tab)
            await settle()
            area.previewHeaderDrop(of: pane, onto: last, zone: .top)
        default:
            break
        }
    }

    /// Opens the menu a state shows; false when the state is not a menu.
    private func openMenu(
        _ state: String,
        project: ProjectStore,
        controller: ProjectWindowController,
        window: NSWindow
    ) -> Bool {
        switch state {
        case "ctxrow":
            click(window, at: NSPoint(x: 150, y: 371), right: true)
        case "ctxmain":
            click(window, at: NSPoint(x: 150, y: 227), right: true)
        case "ctxtab":
            let fix = project.workspaces.first { $0.folderName == "fix-reattach" }
            if let tab = fix.flatMap(project.tabState.tab(for:)), let x = tabX(project, tab) {
                click(window, at: NSPoint(x: x, y: 70), right: true)
            }
        case "newtab":
            controller.newTab(nil)
        case "split":
            controller.splitRight(nil)
        case "wsmenu":
            let split = views(of: SplitChromeButton.self, in: window.contentView).first {
                !$0.isHiddenOrHasHiddenAncestor
            }
            split?.more.onPress?()
        case "branch":
            press(in: window) { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier }
        default:
            return false
        }
        return true
    }

    /// New workspace of a project on this Mac and dev-1 (``MachinesHarnessFixture``), its Machine menu open for
    /// nw-machines-menu.
    private func showNewWorkspaceMachines(
        _ state: String,
        controller: ProjectWindowController,
        window: NSWindow
    ) async {
        if state == "nw-machines-only" {
            controller.newWorkspace(
                filledWith: NewWorkspaceRequest(branchType: "feature", base: "feature/login", agent: .claude)
            )
        } else {
            controller.newWorkspaceWithOptions(nil)
        }
        guard state == "nw-machines-menu" else { return }
        await settle()
        // The Machine select opens its menu on a press, as a click does.
        let select = views(of: NSView.self, in: window.contentView).first { $0.accessibilityLabel() == "Machine" }
        if let select,
            let press = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: select.convert(NSPoint(x: 4, y: 4), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        {
            select.mouseDown(with: press)
        }
    }

    /// Runs the store actions that lead to a state: dialogs, errors, new workspaces.
    private func runFlow(
        _ state: String,
        project: ProjectStore,
        controller: ProjectWindowController,
        window: NSWindow
    ) async {
        switch state {
        case "shareddb-dialog":
            controller.newWorkspaceWithOptions(nil)
        case "shareddb-strip":
            await project.creations.newWorkspace(agent: .claude)
        case "nw-machines", "nw-machines-menu", "nw-machines-dev", "nw-machines-only":
            await showNewWorkspaceMachines(state, controller: controller, window: window)
        case "nw", "nwtaken", "nwname":
            controller.newWorkspaceWithOptions(nil)
            guard state != "nw" else { return }
            await settle()
            typeName(state == "nwtaken" ? "login-redirect" : "login page", in: window)
        case "created":
            await project.creations.newWorkspace(agent: .claude)
        case "notfound":
            await demo.setClaudeMissing(true)
            project.tabState.newTab(.claude)
        case "wserror":
            await demo.failNextWorkspace()
            await project.creations.newWorkspace(agent: .claude)
        default:
            break
        }
    }

    /// Closes, renames or shows tabs for a state; false when the state needs something else.
    private func changeTabs(_ state: String, project: ProjectStore) -> Bool {
        switch state {
        case "inbox":
            InboxHarnessServices.fill(store, project: project)
        case "gitlog", "gitlog-sessions", "gitlog-files", "gitlog-nosidebar":
            project.viewState.toggleGitLog()
            showGitLogState(state, project: project)
        case "resized", "resized-files":
            store.panels.resizeSidebar(to: 360)
            store.panels.resizeGitLog(to: 480)
            project.viewState.toggleGitLog()
            if state == "resized-files" { project.viewState.isFilesPanelShown = true }
        default:
            return changeWorkspaceTab(state, project: project)
        }
        return true
    }

    private func changeWorkspaceTab(_ state: String, project: ProjectStore) -> Bool {
        let fix = project.workspaces.first { $0.folderName == "fix-reattach" }
        let ring = project.workspaces.first { $0.folderName == "ring-buffer" }
        switch state {
        case "close":
            if let tab = fix.flatMap(project.tabState.tab(for:)) { project.tabState.requestClose(tab) }
        case "rename":
            if let fix { project.viewState.beginRename(.workspace(fix.path)) }
        case "exited", "exited-clean":
            guard let tab = ring.flatMap(project.tabState.tab(for:)) else { break }
            project.tabState.activate(tab)
            // The terminal hears the `login` wrapper around the stand-in, which ends with 0 whatever the stand-in
            // ended with: the code is given here.
            if let pane = tab.agentPane { project.panePrograms.paneExited(pane, code: state == "exited" ? 1 : 0) }
        default:
            return false
        }
        return true
    }

    /// Marks fix-reattach's first shell as refused by libghostty: the not-started strip and header over a
    /// live terminal.
    private func markShellNotStarted(_ project: ProjectStore) async {
        guard let fix = project.workspaces.first(where: { $0.folderName == "fix-reattach" }),
            let tab = project.tabState.tab(for: fix)
        else { return }
        project.tabState.activate(tab)
        // After the terminal's own start, which would clear the mark.
        await settle()
        if let shell = tab.orderedPanes.first(where: { $0.kind == .shell }) {
            project.panePrograms.paneDidNotStart(shell)
        }
    }

    /// The history under the bell, open: besides the agents' notices raised in the background, a build that
    /// told twice from the main checkout's shell, a task deleted with Undo, a push and Drakkar's own notice,
    /// all gone by unanswered; the lost hook server is pinned on top.
    private func showNoticeHistory(_ project: ProjectStore) async {
        let center = store.noticeCenter
        let now = center.now
        let shell = project.tabs.first { $0.primaryKind == .shell }
        let tabSource = shell.map { project.noticeSource(of: $0) } ?? project.noticeSource
        let task = BacklogTask(number: 7, title: "Show the Todo count on the project tab", createdAt: Date())
        let push = GitActionReport(title: "Pushed main to origin/main", detail: "2 commits")
        center.post(.gitAction(push), category: nil, from: project.noticeSource, in: nil)
        let deleted = ReviewNotice.deleted(
            title: "docs-update deleted",
            detail: "drakkar",
            teardownFailed: false,
            output: nil,
            undo: nil
        )
        center.post(.review(deleted), category: nil, from: project.noticeSource, in: nil)
        center.post(
            .tasksDeleted([BacklogNotice.Item(task: task, index: 0)]),
            category: nil,
            from: project.noticeSource,
            in: nil,
            actionsLastUntil: now + .seconds(120)
        )
        let built = NoticeContent.terminal(title: "Build done", body: "swift build · 41.2 s")
        for _ in 0..<2 { center.post(built, category: nil, from: tabSource, in: nil) }
        let updated = NoticeMessage(.done, title: "Updated 3 projects", detail: "drakkar, kitty, url-checker")
        center.post(.message(updated), category: nil, from: .app, in: nil)
        // The bell alone, orange or red over the right rail, with the history closed.
        guard state == "notices-history" else { return }
        let controller = NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
        controller?.showNotifications(nil)
    }

    /// fix-reattach's first shell after 90 test rows: ⌘F with `reattach` typed and two moves up
    /// (terminal-find), or the pointer at its right edge (terminal-scroller).
    private func showTerminalFind(_ project: ProjectStore) async {
        guard let fix = project.workspaces.first(where: { $0.folderName == "fix-reattach" }),
            let tab = project.tabState.tab(for: fix), let shell = tab.orderedPanes.first(where: { $0.kind == .shell }),
            let terminal = pool.existingTerminal(for: shell.id), let window = terminal.window
        else { return }
        project.tabState.activate(tab)
        tab.focusedPaneID = shell.id
        await settle()
        terminal.sendText(
            "clear; for i in $(seq 90); do (( i % 6 )) && echo \"tests/test_conn.py::test_send_$i PASSED\" "
                + "|| echo \"tests/test_conn.py::test_reattach_$i PASSED\"; done",
            submit: true
        )
        await settle()
        window.makeFirstResponder(terminal)
        if state == "terminal-scroller" {
            // The pointer at the right edge, the screen at the bottom: a window snapshot may keep the
            // terminal's frame from before a scroll.
            for _ in 0..<20 {
                let scroller = views(of: TerminalScroller.self, in: window.contentView).first {
                    !$0.isHiddenOrHasHiddenAncestor && $0.isScrollable
                }
                if let scroller, let event = NSApp.currentEvent ?? Self.placeholderEvent(in: window) {
                    scroller.mouseEntered(with: event)
                    return
                }
                await settle(0.3)
            }
            return
        }
        terminal.tryToPerform(#selector(EditorMenuCommands.findInFile(_:)), with: nil)
        let end = NSRange(location: NSNotFound, length: 0)
        (window.firstResponder as? NSTextView)?.insertText("reattach", replacementRange: end)
        await settle(0.6)
        terminal.moveSearch(.older)
        terminal.moveSearch(.older)
    }

    /// An event to hand a view's mouse handler that ignores it.
    private static func placeholderEvent(in window: NSWindow) -> NSEvent? {
        NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        )
    }

    /// Closes the tabs of a row and clicks it: the menu of a row without tabs.
    private func showRowMenu(_ folderName: String?, project: ProjectStore) {
        let workspace = folderName.map { name in project.workspaces.first { $0.folderName == name } } ?? project.main
        guard let workspace else { return }
        for tab in project.tabs(for: workspace) {
            project.tabState.requestClose(tab)
            if project.dialog != nil { project.tabState.answerClose(.stop) }
        }
        Task {
            await settle()
            let root = NSApp.windows.first { $0.windowController is ProjectWindowController }?.contentView
            views(of: WorkspacesSidebar.self, in: root).first?.showRowMenu(forWorkspace: folderName)
        }
    }

    /// The Git log open in another mode, or with the sidebar hidden (⌘B).
    private func showGitLogState(_ state: String, project: ProjectStore) {
        switch state {
        case "gitlog-sessions": project.viewState.show(.sessions)
        case "gitlog-files": project.viewState.isFilesPanelShown = true
        case "gitlog-nosidebar": project.viewState.toggleSidebar()
        default: break
        }
    }

    private func nogit(_ project: ProjectStore) async {
        switch state {
        case "nogit-init":
            await project.gitState.initializeGit()
        case "firstcommit":
            await project.gitState.initializeGit()
            await project.creations.newWorkspace(agent: .claude)
        default:
            break
        }
    }

    private func tabX(_ project: ProjectStore, _ tab: TabModel) -> CGFloat? {
        guard let index = project.openTabs.firstIndex(where: { $0 === tab }) else { return nil }
        return 280 + CGFloat(index) * 120 + 60
    }

    /// Posts a click at a point given top-down in window coordinates.
    private func click(_ window: NSWindow, at point: NSPoint, right: Bool) {
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        let types: [NSEvent.EventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            if let event = NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) {
                window.sendEvent(event)
            }
        }
    }

    /// Presses the first visible button that `matches`, as a click would.
    private func press(in window: NSWindow, where matches: (ChromeButton) -> Bool) {
        let buttons = views(of: ChromeButton.self, in: window.contentView)
        buttons.first { !$0.isHiddenOrHasHiddenAncestor && matches($0) }?.onPress?()
    }

    private func typeName(_ text: String, in window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    // MARK: - Workspace settings and setup

    /// The setup of a backend (Laravel) project.
    private static let backendSetup = "composer install\n.drakkar/workspace-db.sh create\nphp artisan migrate --force"
    private static let backendTeardown = ".drakkar/workspace-db.sh drop"
    /// Its copy list: `.env*`, and the dependencies claude added.
    private static let backendCopy = [".env*", "vendor/", "node_modules/"]

    /// True for the workspace settings and setup states that show `vendor/` and the agent file
    /// `CLAUDE.local.md`.
    private var showsAgentFileAndVendor: Bool {
        [
            "wssettings-agent", "wssettings-visible", "wssettings-project", "wssettings-moveback", "setupquestion",
            "notices-wssetup",
        ]
        .contains(state)
    }

    /// The demo project's `.drakkar/workspace/workspace.json` and the files its copy list finds.
    private func prepareWorkspaceFiles() {
        let manager = FileManager.default
        let config = path("drakkar/.drakkar/workspace")
        try? manager.removeItem(at: config)
        for name in [".env", ".env.example"] {
            let database = name == ".env" && state.hasPrefix("shareddb")
            manager.createFile(
                atPath: path("drakkar/\(name)").path(percentEncoded: false),
                contents: database ? Data("DB_DATABASE=drakkar\n".utf8) : nil
            )
        }
        try? manager.createDirectory(at: path("drakkar/node_modules"), withIntermediateDirectories: true)
        // The demo's git ignores what `DemoWorkspaceFiles` says it does: these, while they are there.
        let agentFile = path("drakkar/CLAUDE.local.md")
        let vendor = path("drakkar/vendor")
        if showsAgentFileAndVendor {
            manager.createFile(atPath: agentFile.path(percentEncoded: false), contents: Data("# Local notes\n".utf8))
            try? manager.createDirectory(at: vendor, withIntermediateDirectories: true)
        } else {
            try? manager.removeItem(at: agentFile)
            try? manager.removeItem(at: vendor)
        }
        prepareSyncedFiles()
        let json: String? =
            switch state {
            case "wssettings-repo": #"{"setup": "uv sync\ncp .env.example .env"}"#
            case "runsetup", "runsetup-full", "setupskipped":
                #"{"setup": "uv sync\ncp .env.example .env", "#
                    + (state == "runsetup-full" ? #""fullSetup": "\#(Self.fullSetup)", "# : "")
                    + #""teardown": "docker compose -p drakkar-$DRAKKAR_WORKSPACE_INDEX down"}"#
            case "wssettings-project", "wssettings-moveback":
                Self.json(["setup": Self.backendSetup, "teardown": Self.backendTeardown, "copy": Self.backendCopy])
            case "synced-project":
                Self.syncedFilesStates[state].flatMap { Self.json(["copy": $0.copied, "sync": $0.synced]) }
            default: nil
            }
        guard let json else { return }
        try? manager.createDirectory(at: config, withIntermediateDirectories: true)
        manager.createFile(
            atPath: config.appending(path: "workspace.json").path(percentEncoded: false),
            contents: Data(json.utf8)
        )
    }

    /// `object` as JSON text, keys sorted.
    private static func json(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Workspace settings, "Run this setup?" and the setup strips; false for other states.
    private func showSetup(_ drakkar: ProjectStore) async -> Bool {
        if await showWorkspaceSetup(drakkar) { return true }
        if await showFullSetup(drakkar) { return true }
        switch state {
        case "wssettings", "wssettings-oneline", "wssettings-repo", "wssettings-visible":
            if state != "wssettings-repo" {
                let setup =
                    state == "wssettings-oneline"
                    ? "composer install" : "cp .env.example .env\ncomposer install\n./vendor/bin/sail up -d"
                drakkar.settings.saveWorkspaceSettings(
                    setup: setup,
                    teardown: "./vendor/bin/sail down -v",
                    copy: AgentDefinitions.known.registry.defaultCopy + ["node_modules/"],
                    shown: drakkar.settings.snapshot()
                )
            }
            guard let controller = coordinator.frontController ?? anyController() else { return true }
            controller.showWorkspaceSettings(for: drakkar)
        case "runsetup", "runsetup-full", "setupskipped":
            guard let commands = drakkar.settings.snapshot().repositoryCommands else { return true }
            await demo.setCreateSetup(.needsApproval(command: "uv sync\ncp .env.example .env", commands: commands))
            await drakkar.creations.newWorkspace(agent: .claude)
            if state == "setupskipped", let approval = drakkar.setups.approval {
                drakkar.setups.skipSetup(hash: approval.hash)
                await settle()
            }
        case "setupfailed":
            await makeWorkspaceWithFailedSetup(drakkar)
        default:
            return false
        }
        return true
    }

    /// Makes ws-4, whose setup fails with code 2.
    private func makeWorkspaceWithFailedSetup(_ drakkar: ProjectStore) async {
        let output =
            "$ cp .env.example .env\n$ composer install\n"
            + "Installing dependencies from lock file\n"
            + "Your requirements could not be resolved to an installable set of packages.\n"
            + "  Problem 1\n    - ext-redis * is missing from your system.\n"
        await demo.setCreateSetup(.finished(ProcessResult(status: 2, stdout: Data(output.utf8))))
        await drakkar.creations.newWorkspace(agent: .claude)
        await settle()
    }

    // MARK: - Full setup

    /// The full setup of the demo project: real data from main.
    private static let fullSetup = "bash .drakkar/workspace/db-from-main.sh"

    private static let fullSetupStates: Set<String> = [
        "wssettings-full", "fullsetup-menu", "fullsetup-menu-off", "fullsetup-menu-stop", "fullsetupfailed",
    ]

    /// The project's own setup, full setup and teardown, then what a full setup state shows: Workspace
    /// settings, a workspace's row menu or the strip after a failed full setup; false for other states.
    private func showFullSetup(_ drakkar: ProjectStore) async -> Bool {
        guard Self.fullSetupStates.contains(state) else { return false }
        drakkar.settings.saveWorkspaceSettings(
            setup: "cp .env.example .env\ncomposer install\n./vendor/bin/sail up -d",
            teardown: "./vendor/bin/sail down -v",
            fullSetup: .set(Self.fullSetup),
            copy: AgentDefinitions.known.registry.defaultCopy + ["node_modules/"],
            shown: drakkar.settings.snapshot()
        )
        guard let controller = coordinator.frontController ?? anyController(), let window = controller.window,
            let ring = drakkar.workspaces.first(where: { $0.folderName == "ring-buffer" })
        else { return true }
        switch state {
        case "wssettings-full":
            controller.showWorkspaceSettings(for: drakkar)
        case "fullsetup-menu-off":
            await makeWorkspaceWithFailedSetup(drakkar)
            showWorkspaceMenu(of: "ws-4", in: window)
        case "fullsetup-menu-stop":
            await demo.setFullSetup(nil, hangs: true)
            Task { await drakkar.setups.runFullSetup(in: ring.path) }
            await settle()
            showWorkspaceMenu(of: "ring-buffer", in: window)
        case "fullsetupfailed":
            let output =
                "$ bash .drakkar/workspace/db-from-main.sh\npg_dump: error: connection to server on socket failed\n"
            await demo.setFullSetup(.finished(ProcessResult(status: 1, stdout: Data(output.utf8))), hangs: false)
            if let tab = drakkar.tabState.tab(for: ring) { drakkar.tabState.activate(tab) }
            await drakkar.setups.runFullSetup(in: ring.path)
        default:
            showWorkspaceMenu(of: "ring-buffer", in: window)
        }
        return true
    }

    /// Opens the right-click menu of the workspace row `folderName`.
    private func showWorkspaceMenu(of folderName: String, in window: NSWindow) {
        views(of: WorkspacesSidebar.self, in: window.contentView).first?.showMenu(forWorkspace: folderName)
    }

    /// The sheet with an agent's commands or the project file, the first-workspace question and the
    /// workspace settings notices; false for other states.
    private func showWorkspaceSetup(_ drakkar: ProjectStore) async -> Bool {
        switch state {
        case "wssettings-agent", "wssettings-project", "wssettings-moveback":
            guard let controller = coordinator.frontController ?? anyController() else { return true }
            controller.showWorkspaceSettings(for: drakkar)
            await settle()
            switch state {
            case "wssettings-agent":
                // Saved while the sheet is open: no notice, the sheet reads the save again.
                let copy = JSONValue.array(Self.backendCopy.map(JSONValue.string))
                let arguments: [String: JSONValue] = [
                    "setup": .string(Self.backendSetup), "teardown": .string(Self.backendTeardown), "copy": copy,
                ]
                await callTool(WorkspaceSettingsMCPTools.saveWorkspaceSettings, arguments, from: drakkar)
            case "wssettings-moveback":
                await pressAccessible("Only me", in: controller.window)
            default:
                break
            }
        case "setupquestion":
            await drakkar.creations.newWorkspace(agent: .claude)
        case "notices-wssetup":
            // Not set up yet when the agent makes workspaces; set up by its save after.
            let task: JSONValue = ["task": "Redirect to the login page", "name": "login-redirect", "type": "feature"]
            await callTool(DrakkarMCPTools.createWorkspaces, ["tasks": [task]], from: drakkar)
            await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["copy": .array([".env*", "vendor/"])],
                from: drakkar
            )
        default:
            return await showSyncedFiles(drakkar)
        }
        return true
    }

    // MARK: - Synced files

    /// The copy list of a synced-files state.
    private struct SyncedFilesState {
        var copied: [String]
        var synced: [String] = []
        var removed: [String] = []
        /// Opens the menu of Add file or folder.
        var opensAdd = false
    }

    private static let syncedFilesStates: [String: SyncedFilesState] = [
        "synced": SyncedFilesState(copied: ["Vendor/"]),
        "synced-docs": SyncedFilesState(copied: ["Vendor/"], synced: ["docs"]),
        "synced-notignored": SyncedFilesState(copied: ["Vendor/", "notes/"]),
        "synced-add": SyncedFilesState(copied: [], removed: ["CLAUDE.md", ".claude"], opensAdd: true),
        "synced-project": SyncedFilesState(copied: ["Vendor/"], synced: ["docs"]),
    ]

    /// The demo project's `CLAUDE.md`, `.claude/`, `Vendor/`, `docs/` and `notes/` in the synced-files
    /// states, none of them in the others.
    private func prepareSyncedFiles() {
        let manager = FileManager.default
        let isSynced = Self.syncedFilesStates[state] != nil
        for name in ["CLAUDE.md", ".claude", "docs", "notes"] {
            try? manager.removeItem(at: path("drakkar/\(name)"))
        }
        guard isSynced else { return }
        for folder in [".claude/skills", "Vendor/lib", "docs", "notes"] {
            try? manager.createDirectory(at: path("drakkar/\(folder)"), withIntermediateDirectories: true)
        }
        for file in ["CLAUDE.md", ".claude/skills/SKILL.md", "Vendor/lib/a.php", "docs/plan.md", "notes/todo.md"] {
            manager.createFile(atPath: path("drakkar/\(file)").path(percentEncoded: false), contents: Data("x\n".utf8))
        }
    }

    /// Workspace settings in a synced-files state; false for other states.
    private func showSyncedFiles(_ drakkar: ProjectStore) async -> Bool {
        guard let copy = Self.syncedFilesStates[state] else { return false }
        if state != "synced-project" {
            drakkar.settings.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: WorkspaceCopyList(
                    copied: copy.copied,
                    synced: copy.synced,
                    removedPresets: copy.removed,
                    presets: AgentDefinitions.known.registry.presets
                ),
                shown: drakkar.settings.snapshot()
            )
        }
        guard let controller = coordinator.frontController ?? anyController() else { return true }
        controller.showWorkspaceSettings(for: drakkar)
        await settle()
        if copy.opensAdd { await pressAccessible("Add file or folder", in: controller.window) }
        return true
    }

    /// Calls Drakkar's MCP tool `tool` as the claude in the main checkout's tab does.
    private func callTool(_ tool: String, _ arguments: [String: JSONValue], from project: ProjectStore) async {
        guard let pane = project.mainTabs.lazy.compactMap(\.agentPane).first else { return }
        _ = await demo.callTool(tool, arguments, agentID: pane.agentID)
    }

    /// Presses the SwiftUI button of `window` that reads `name`, as VoiceOver would: the Workspace
    /// settings sheet has no AppKit button to press.
    private func pressAccessible(_ name: String, in window: NSWindow?) async {
        guard let window else { return }
        AccessibleElement.exposeSwiftUI()
        await settle(0.5)
        let button = AccessibleElement.all(in: window).first { $0.role == .button && $0.reads(name) }
        _ = button?.press()
    }

    /// The remote states: the Inbox, the Backlog, the "+" menu and the bell first where they need them, then the
    /// machines (``RemoteScreensHarness``).
    private func showRemote(_ remote: RemoteScreensHarness, _ drakkar: ProjectStore) async {
        guard let controller = coordinator.frontController ?? anyController(), let window = controller.window else {
            return
        }
        if remote.state.hasPrefix("remote-inbox") {
            InboxHarnessServices.fill(store, project: drakkar)
            for _ in 0..<40 where store.inbox.visibleItems.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if remote.state == "remote-backlog" {
            drakkar.viewState.show(.backlog)
            await BacklogHarness.show("backlog", project: drakkar, mode: backlog, window: window)
            remote.markBacklog(of: drakkar)
        }
        let sidebar = views(of: WorkspacesSidebar.self, in: window.contentView).first
        await remote.apply(
            to: drakkar,
            window: window,
            sidebar: sidebar,
            scratch: coordinator.scratch,
            store: store
        )
        await settle()
        if remote.state.hasPrefix("remote-sessions") { remote.showSessions(of: drakkar) }
        // Its tab came forward meanwhile: the Backlog again.
        if remote.state == "remote-backlog" { drakkar.viewState.show(.backlog) }
        if remote.state == "remote-picker" { controller.openProjectPicker(nil) }
        if remote.state.hasPrefix("remote-scratch"), let scratch = coordinator.scratch {
            // The snapshot draws the largest window on screen: the Scratch window alone.
            window.orderOut(nil)
            await settle()
            if remote.state == "remote-scratch-menu" {
                scratch.newTab(nil)
            }
        }
        showRemoteOverlay(remote.state, drakkar, in: controller)
    }

    /// What the remote state opens over the window last: the bell's history or Workspace settings.
    private func showRemoteOverlay(_ state: String, _ drakkar: ProjectStore, in controller: ProjectWindowController) {
        if state == "remote-bell", let window = controller.window {
            press(in: window) { $0.accessibilityIdentifier() == TitleBarView.bellIdentifier }
        }
        if state.hasPrefix("remote-wssettings") { showMachineSettings(state, drakkar, in: controller) }
    }

    /// Workspace settings of drakkar on this Mac, dev-1 and home-server, offline: remote-wssettings on This Mac,
    /// remote-wssettings-menu the same with the machine list open, remote-wssettings-dev on dev-1. backend and
    /// meridian stand in for the places on the other machines; `.env.testing` is only on this Mac,
    /// `storage/oauth-private.key` only on dev-1.
    private func showMachineSettings(_ state: String, _ drakkar: ProjectStore, in controller: ProjectWindowController) {
        let others = ["backend", "meridian"].compactMap { name in
            store.appWindows.projects.first { $0.project.name == name }
        }
        guard others.count == 2 else { return }
        let onDev = state == "remote-wssettings-dev"
        let mac = onDev ? others[0] : drakkar
        let dev = onDev ? drakkar : others[0]
        let key = "storage/oauth-private.key"
        try? FileManager.default.createDirectory(
            at: dev.project.root.appending(path: "storage", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try? Data("KEY\n".utf8).write(to: dev.project.root.appending(path: key))
        try? Data("APP_ENV=testing\n".utf8).write(to: mac.project.root.appending(path: ".env.testing"))
        drakkar.settings.saveWorkspaceSettings(
            setup: "cp .env.example .env\ncomposer install",
            teardown: "./vendor/bin/sail down -v",
            copy: AgentDefinitions.known.registry.defaultCopy + ["node_modules/", ".env.testing", key],
            shown: drakkar.settings.snapshot()
        )
        let machines = [
            WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
            WorkspaceSettingsMachine(name: "dev-1", isThisMac: false, store: dev),
            WorkspaceSettingsMachine(name: "home-server", isThisMac: false, store: others[1]),
        ]
        controller.showWorkspaceSettings(
            for: drakkar,
            machines: machines,
            opensMachineList: state == "remote-wssettings-menu"
        )
    }

    private func anyController() -> ProjectWindowController? {
        NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
    }

    private func settle(_ seconds: Double = 1.2) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Presses ⌘W on real shells: at the prompt, running the builtin `read`, running `sleep 300`.
    ///
    /// What each press did goes to `closepane-live.txt` in the demo folder; the last question stays open.
    private func closeLivePanes(_ project: ProjectStore) async {
        var report: [String] = []
        for command in [nil, "read line", "sleep 300"] {
            let tab = project.tabState.newTab(.shell)
            await settle(3)
            if let command, let pane = tab.focusedPane {
                pool.existingTerminal(for: pane.id)?.sendText(command, submit: true)
                await settle(1.5)
            }
            let foreground = pool.foregrounds.ofFocusedPane(in: project)
            project.tabState.requestCloseFocusedPane(foreground)
            let closed = project.tab(id: tab.id) == nil
            let dialog = String(describing: project.dialog)
            report.append("\(command ?? "prompt"): \(foreground) → closed: \(closed), dialog: \(dialog)")
            if command == "read line" { project.tabState.answerClosePane(close: true) }
        }
        let file = root.appending(path: "closepane-live.txt")
        try? (report.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - A folder of several repositories

    /// `ivroshe` without git, holding five repositories and three workspaces of its own (``DemoMultiRepo``):
    /// multi (the sidebar), multi-nw (New workspace with api, web and docs checked, web from develop, docs
    /// without a setup), multi-add
    /// (payments-v2's row menu with Add project › open), multi-added (infra added: the notice), multi-branch
    /// (the branch menu with admin's submenu open: admin is on legacy-ui), multi-log (the Git log of every
    /// project, an api commit picked), multi-runsetup ("Run this setup?" of a new workspace of api and web) and
    /// multi-setupfailed (the same workspace with api's setup failed: the Setup failed strip).
    private func multiRepo(in window: WindowModel?) async {
        DemoMultiRepo.makeFolders(in: root)
        guard let ivroshe = await store.open(path(DemoMultiRepo.rootName), in: window) else { return }
        await showMultiRepo(ivroshe)
    }

    /// `ivroshe` open, in the state the harness shows.
    private func showMultiRepo(_ ivroshe: ProjectStore) async {
        store.appWindows.select(ivroshe)
        await settle()
        await openMultiRepoAgents(ivroshe)
        let payments = ivroshe.workspaces.first { $0.folderName == "payments-v2" }
        if let tab = payments.flatMap(ivroshe.tabState.tab(for:)) { ivroshe.tabState.activate(tab) }
        await settle()
        // Behind the user's apps no window is in front; the menus open in the project window all the same.
        let anyController = NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first
        guard let controller = coordinator.frontController ?? anyController, let nsWindow = controller.window,
            let payments
        else { return }
        switch state {
        case "multi-nw":
            saveMultiRepoSettings(ivroshe)
            let projects = [("api", "main"), ("web", "develop"), ("docs", "main")].map { name, base in
                GroupProject(projectRoot: path("\(DemoMultiRepo.rootName)/\(name)"), base: base)
            }
            controller.newWorkspace(filledWith: NewWorkspaceRequest(agent: .claude, projects: projects))
        case "multi-add":
            views(of: WorkspacesSidebar.self, in: nsWindow.contentView)
                .first { !$0.isHiddenOrHasHiddenAncestor }?
                .showMenu(forWorkspace: "payments-v2")
            await settle(0.5)
            let item = views(of: TextLabel.self, in: nsWindow.contentView).first {
                $0.stringValue == "Add project" && !$0.isHiddenOrHasHiddenAncestor
            }
            if let item {
                let point = item.convert(NSPoint(x: item.bounds.midX, y: item.bounds.midY), to: nil)
                click(nsWindow, at: NSPoint(x: point.x, y: nsWindow.frame.height - point.y), right: false)
            }
        case "multi-added":
            await ivroshe.groups.addProjectFromMenu(path("\(DemoMultiRepo.rootName)/infra"), to: payments)
        case "multi-branch":
            press(in: nsWindow) { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier }
            await settle()
            pressMenuItem("admin", in: nsWindow)
        case "multi-log":
            await showRootLog(ivroshe)
        case "multi-runsetup", "multi-setupfailed":
            await makeAuthWorkspace(ivroshe)
        default:
            await showMultiRepoState(ivroshe, controller: controller, window: nsWindow)
        }
    }

    /// The folder's backlog (multi-backlog, multi-backlog-filter), or its Workspace settings in the other states.
    private func showMultiRepoState(_ ivroshe: ProjectStore, controller: ProjectWindowController, window: NSWindow)
        async
    {
        if state.hasPrefix("multi-backlog") {
            await BacklogHarness.show(state, project: ivroshe, mode: backlog, window: window)
        } else {
            await showMultiRepoSettings(ivroshe, in: controller)
        }
    }

    /// "Run this setup?" of a new workspace `auth` of api and web, each set up from its own
    /// `.drakkar/workspace/workspace.json` not approved yet.
    private func askMultiRepoSetup(_ ivroshe: ProjectStore) async {
        let compose = "docker compose -p $DRAKKAR_WORKSPACE_KEY"
        let files: [(project: String, json: [String: String])] = [
            (
                "api",
                [
                    "setup": "\(compose) up -d app\n\(compose) exec app php artisan migrate",
                    "teardown": "\(compose) down",
                ]
            ),
            ("web", ["setup": "npm ci"]),
        ]
        for (project, settings) in files {
            let folder = path("\(DemoMultiRepo.rootName)/\(project)/.drakkar/workspace")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(
                atPath: folder.appending(path: "workspace.json").path(percentEncoded: false),
                contents: Self.json(settings).map { Data($0.utf8) }
            )
        }
        // The projects read their settings before these were written, and the demo's folder tells them of no change.
        for member in ivroshe.members { await member.settings.reload() }
        let projects = files.map { GroupProject(projectRoot: path("\(DemoMultiRepo.rootName)/\($0.project)")) }
        await ivroshe.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "auth", agent: .claude, projects: projects)
        )
        await settle()
    }

    /// The new workspace `auth` of api and web: waiting for "Run this setup?" in multi-runsetup, behind the
    /// Setup failed strip in multi-setupfailed.
    private func makeAuthWorkspace(_ ivroshe: ProjectStore) async {
        if state == "multi-setupfailed" {
            await failMultiRepoSetup(ivroshe)
        } else {
            await askMultiRepoSetup(ivroshe)
        }
    }

    /// A new workspace `auth` of api and web whose api setup exits with code 1: its claude waits behind the
    /// Setup failed strip.
    private func failMultiRepoSetup(_ ivroshe: ProjectStore) async {
        saveMultiRepoSettings(ivroshe)
        let output =
            "$ docker compose -p $DRAKKAR_WORKSPACE_KEY up -d app\n"
            + "$ docker compose -p $DRAKKAR_WORKSPACE_KEY exec app php artisan migrate\n"
            + "SQLSTATE[HY000] [1049] Unknown database 'app_local_auth'\n"
        await demo.setSetup(.finished(ProcessResult(status: 1, stdout: Data(output.utf8))), of: "api")
        let projects = ["api", "web"].map { GroupProject(projectRoot: path("\(DemoMultiRepo.rootName)/\($0)")) }
        await ivroshe.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "auth", agent: .claude, projects: projects)
        )
        await settle()
    }

    /// Workspace settings of the folder in the multi-wssettings states.
    ///
    /// multi-wssettings on the folder itself, as its menu opens them; multi-wssettings-api on api;
    /// multi-wssettings-list on api with the project list open. After claude saved commands and a synced
    /// `.env` git sees in api and web, and in web a copied `.env.testing` git sees too: multi-wssettings-waits
    /// on the folder (two boxes),
    /// multi-wssettings-waits-list the same with the project list open, multi-wssettings-waits-api on api
    /// (`Waits for you: git sees it` under `.env`), multi-wssettings-waits-one on the folder with only web
    /// waiting.
    private func showMultiRepoSettings(_ ivroshe: ProjectStore, in controller: ProjectWindowController) async {
        guard state.hasPrefix("multi-wssettings") else { return }
        saveMultiRepoSettings(ivroshe)
        if state.hasPrefix("multi-wssettings-waits") { await saveWaitingSettings(ivroshe) }
        let api = ivroshe.members.first { $0.project.name == "api" }
        let onFolder = ["multi-wssettings", "multi-wssettings-waits", "multi-wssettings-waits-list"]
        let shown = onFolder.contains(state) || state == "multi-wssettings-waits-one" ? ivroshe : api ?? ivroshe
        controller.showWorkspaceSettings(
            for: shown,
            opensList: state == "multi-wssettings-list" || state == "multi-wssettings-waits-list"
        )
    }

    /// claude's `save_workspace_settings` in api and web, as after Ask Claude to set up all projects: new
    /// commands and a synced file git neither tracks nor ignores, in web a copied one too, all waiting for
    /// the user; web alone in multi-wssettings-waits-one.
    private func saveWaitingSettings(_ ivroshe: ProjectStore) async {
        let compose = "docker compose -p $DRAKKAR_WORKSPACE_KEY"
        let saves = [
            WaitingSave(
                project: "api",
                file: ".env",
                copied: "vendor/",
                arguments: [
                    "setup": .string("\(compose) up -d app\n\(compose) exec app php artisan migrate --force"),
                    "full_setup": "php artisan migrate:fresh --seed --force",
                ]
            ),
            WaitingSave(
                project: "web",
                file: ".env.local",
                copied: "node_modules/",
                visibleCopied: ".env.testing",
                arguments: ["setup": "pnpm install --frozen-lockfile"]
            ),
        ]
        for save in saves where state != "multi-wssettings-waits-one" || save.project == "web" {
            let folder = path("\(DemoMultiRepo.rootName)/\(save.project)")
            for file in [save.file] + (save.visibleCopied.map { [$0] } ?? []) {
                FileManager.default.createFile(
                    atPath: folder.appending(path: file).path(percentEncoded: false),
                    contents: Data("APP_KEY=\n".utf8)
                )
            }
            var arguments = save.arguments
            arguments["project"] = .string(save.project)
            let copied = ([save.copied] + (save.visibleCopied.map { [$0] } ?? [])).map { JSONValue.string($0) }
            arguments["copy"] = .array([["path": .string(save.file), "mode": "sync"]] + copied)
            await callTool(WorkspaceSettingsMCPTools.saveWorkspaceSettings, arguments, from: ivroshe)
        }
        await settle()
    }

    /// claude's save in a project of the folder: its commands, a synced file git sees, a copied line and
    /// maybe a copied file git sees.
    private struct WaitingSave {
        var project: String
        var file: String
        var copied: String
        var visibleCopied: String?
        var arguments: [String: JSONValue]
    }

    /// Saves the Workspace settings of the folder and its projects: api, web and admin have a setup, docs and
    /// infra none; the folder copies `.idea/` and syncs `notes/`.
    private func saveMultiRepoSettings(_ ivroshe: ProjectStore) {
        let files = FileManager.default
        for folder in [".idea", "notes"] {
            try? files.createDirectory(
                at: ivroshe.project.root.appending(path: folder),
                withIntermediateDirectories: true
            )
        }
        ivroshe.settings.saveWorkspaceSettings(
            setup: nil,
            teardown: nil,
            copy: [".idea/"],
            sync: ["notes"],
            shown: ivroshe.settings.snapshot()
        )
        for member in ivroshe.members {
            let setup = Self.memberSetups[member.project.name]
            member.settings.saveWorkspaceSettings(
                setup: setup?.setup,
                teardown: nil,
                fullSetup: setup?.fullSetup.map { .set($0) } ?? .clear,
                copy: setup?.copy ?? [],
                shown: member.settings.snapshot()
            )
        }
    }

    /// A project's setup, full setup and copy list in the Workspace settings states of the folder.
    private struct MemberSetup {
        var setup: String
        var fullSetup: String?
        var copy: [String]
    }

    /// The settings of the folder's projects in the Workspace settings states, by project.
    private static let memberSetups: [String: MemberSetup] = [
        "api": MemberSetup(
            setup: "docker compose -p $DRAKKAR_WORKSPACE_KEY up -d app\n"
                + "docker compose -p $DRAKKAR_WORKSPACE_KEY exec app php artisan migrate",
            fullSetup: "php artisan migrate:fresh --seed",
            copy: [".env", "vendor/"]
        ),
        "web": MemberSetup(setup: "npm ci", copy: ["node_modules/"]),
        "admin": MemberSetup(setup: "npm ci", copy: ["node_modules/"]),
    ]

    /// Presses the row `title` of the menus open in `window`, a submenu's included.
    private func pressMenuItem(_ title: String, in window: NSWindow) {
        let roots = ([window] + (window.childWindows ?? [])).compactMap(\.contentView)
        let rows = roots.flatMap { views(of: NSView.self, in: $0) }.filter {
            $0.accessibilityRole() == .menuItem && $0.accessibilityLabel() == title && !$0.isHiddenOrHasHiddenAncestor
        }
        _ = rows.first?.accessibilityPerformPress()
    }

    /// The Git log of the root once it read every project, the commit the draft picks selected; the agents'
    /// notices gone, as they would cover its columns.
    private func showRootLog(_ ivroshe: ProjectStore) async {
        guard let gitFeature else { return }
        ivroshe.viewState.toggleGitLog()
        let log = gitFeature.log(of: ivroshe)
        for _ in 0..<20 where log.commits.isEmpty {
            await settle(0.5)
        }
        if let picked = log.commits.first(where: { $0.subject == DemoMultiRepo.pickedSubject }) { log.select(picked) }
        await settle()
    }

    /// A claude in the root and in each workspace: payments-v2 works, fix-login needs you, infra-alerts is done.
    private func openMultiRepoAgents(_ ivroshe: ProjectStore) async {
        ivroshe.tabState.newTab(.claude)
        for name in DemoMultiRepo.groups.map(\.name) {
            guard let workspace = ivroshe.workspaces.first(where: { $0.folderName == name }) else { continue }
            ivroshe.tabState.open(workspace)
            await settle(0.4)
        }
        await settle()
        // In the background meanwhile: the agents raise no notices in the window.
        store.appWindows.isActive = false
        for tab in ivroshe.tabs {
            guard let pane = tab.agentPane else { continue }
            let session = pane.sessionID ?? UUID().uuidString
            func send(_ event: ClaudeHookEvent.Name, tool: String? = nil) {
                store.handle(ClaudeHookEvent(name: event, sessionID: session, agentID: pane.agentID, toolName: tool))
            }
            send(.sessionStart)
            send(.userPromptSubmit)
            switch ivroshe.workspace(of: tab).folderName {
            case "fix-login": send(.permissionRequest, tool: "Bash: npm test")
            case "infra-alerts": send(.stop)
            default: break
            }
        }
        store.appWindows.isActive = true
        ivroshe.markAllSeen()
    }
}

/// Made-up services for the harness: three workspaces, their statuses and numbers.
private final class DemoServices: Sendable {
    let services: StoreServices
    private let git: DemoGit
    private let locator: DemoLocator
    private let worktrees: DemoWorktrees
    private let hookServer: DemoHookServer

    init(
        root: URL,
        claude: URL,
        thisMac client: HostClient,
        withCopies: Bool,
        manyCopies: Bool = false,
        realCommandLines: Bool = false,
        asksFirstWorkspaceSetup: Bool = false,
        visibleToGit: Set<String> = [],
        cleanMain: Bool = false,
        backlog: (any BacklogStorage)? = nil,
        losesHookServer: Bool = false
    ) {
        git = DemoGit(root: root, cleanMain: cleanMain)
        locator = DemoLocator(claude: claude)
        worktrees = DemoWorktrees(root: root, git: git, withCopies: withCopies, manyCopies: manyCopies)
        hookServer = DemoHookServer(losesPort: losesHookServer)
        services = StoreServices(
            git: MachineGit(
                git: git,
                workspaceSettings: HostWorkspaceSettings(client: client),
                workspaceFiles: DemoWorkspaceFiles(visibleToGit: visibleToGit)
            ),
            worktrees: worktrees,
            adapters: AgentAdapterSet([
                ClaudeAdapter(
                    locator: locator,
                    writeHookFiles: { _, _ in ClaudeLaunchFiles(settings: URL(filePath: "/dev/null")) }
                )
            ]),
            hookServer: hookServer,
            sessions: DemoSessions(),
            settings: DemoSettings(),
            appState: DemoAppState(),
            notifier: DemoNotifier(),
            fileWatcher: DemoWatcher(),
            folderWatcher: DemoWatcher(),
            files: HostFileProbe {
                DiskFiles.kind(of: $0)
            } nestedRepositories: {
                NestedRepositories.firstLevel(in: $0)
            },
            agentFiles: HostAgentFiles(client: client),
            inventory: worktrees,
            occupancy: DemoOccupancy(),
            backlog: backlog,
            commandLines: realCommandLines ? DarwinProcessTable() : DemoCommandLines(),
            leftBehind: HostWorktrees(client: client),
            asksFirstWorkspaceSetup: asksFirstWorkspaceSetup,
            createFolder: { try FolderMaker().make(at: $0) }
        )
    }

    /// Runs Drakkar's MCP tool `tool` as the agent in pane `agentID`; `nil` before the app provided them.
    func callTool(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult? {
        await hookServer.callTool(tool, arguments, agentID: agentID)
    }

    func markMissing(_ name: String) async {
        await worktrees.markMissing(name)
    }

    func setClaudeMissing(_ missing: Bool) async {
        await locator.setMissing(missing)
    }

    func failNextWorkspace() async {
        await worktrees.failNext()
    }

    func setCreateSetup(_ outcome: SetupOutcome?) async {
        await worktrees.setCreateSetup(outcome)
    }

    func setFullSetup(_ outcome: SetupOutcome?, hangs: Bool) async {
        await worktrees.setFullSetup(outcome, hangs: hangs)
    }

    /// Makes the setup of the project folder `project` end with `outcome` in any workspace.
    func setSetup(_ outcome: SetupOutcome?, of project: String) async {
        await worktrees.setSetup(outcome, of: project)
    }
}

private actor DemoGit: GitClient {
    private let root: URL
    /// The main checkout of drakkar has no changes.
    private let cleanMain: Bool
    private var initialized: Set<String> = []
    private var committed: Set<String> = []

    init(root: URL, cleanMain: Bool = false) {
        self.root = root
        self.cleanMain = cleanMain
    }

    private func name(_ folder: URL) -> String { folder.lastPathComponent }

    private func project(of folder: URL) -> String {
        let components = folder.standardizedFileURL.pathComponents
        guard let index = components.firstIndex(of: root.lastPathComponent), index + 1 < components.count else {
            return ""
        }
        return components[index + 1]
    }

    func repositoryRoot(containing folder: URL) async throws -> URL? {
        if let repository = DemoMultiRepo.repository(containing: folder, demo: root) { return repository }
        let project = project(of: folder)
        guard project == "drakkar" || project == "backend" || project == "meridian" || initialized.contains(project)
        else {
            return nil
        }
        return root.appending(path: project, directoryHint: .isDirectory)
    }

    func initRepository(at folder: URL) async throws { initialized.insert(project(of: folder)) }

    func hasCommits(in repository: URL) async throws -> Bool {
        let project = project(of: repository)
        return !initialized.contains(project) || committed.contains(project)
    }

    func gitPath(_ path: String, in repository: URL) async throws -> URL { repository.appending(path: ".git/\(path)") }

    func status(in repository: URL) async throws -> StatusSnapshot {
        if let status = DemoMultiRepo.status(of: repository, demo: root) { return status }
        let project = project(of: repository)
        if initialized.contains(project), !committed.contains(project) {
            return StatusSnapshot(branch: "main", head: nil, changes: [FileChange(path: "todo.md", kind: .untracked)])
        }
        let changes = (0..<4).map { FileChange(path: "file\($0).py", kind: .modified) }
        if DemoWorktreeCopies.isClean(name(repository)) { return StatusSnapshot(branch: nil, head: "a41c9e2") }
        return StatusSnapshot(
            branch: "main",
            head: "a41c9e2",
            upstream: "origin/main",
            ahead: 2,
            changes: project == "drakkar" && !(cleanMain && name(repository) == "drakkar") ? changes : []
        )
    }

    func diff(_ target: DiffTarget, paths: [String], contextLines: Int, in repository: URL) async throws -> [FileDiff] {
        guard case .commit(let hash) = target, let files = DemoMultiRepo.files(of: hash) else { return [] }
        return files.enumerated().map { index, path in
            FileDiff(
                change: FileChange(path: path, kind: .modified, additions: 12 + index * 7, deletions: index),
                hunks: []
            )
        }
    }

    func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        if let stats = DemoMultiRepo.numstat(of: repository) { return stats }
        let numbers: [String: (Int, Int)] = [
            "drakkar": (128, 34), "fix-reattach": (56, 8), "ring-buffer": (62, 0), "docs-update": (12, 3),
            "notes": (214, 0),
        ].merging(DemoWorktreeCopies.numbers) { first, _ in first }
        guard !(cleanMain && name(repository) == "drakkar"),
            let (additions, deletions) = numbers[name(repository)]
        else { return [] }
        return [DiffStat(path: "x", additions: additions, deletions: deletions)]
    }

    func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? { nil }
    func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        DemoMultiRepo.commits(in: repository) ?? 0
    }
    func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] {
        DemoMultiRepo.log(of: repository, demo: root) ?? []
    }

    func refs(in repository: URL) async throws -> [BranchRef] {
        if let refs = DemoMultiRepo.refs(of: repository, demo: root) { return refs }
        return [
            BranchRef(
                name: "main",
                fullName: "refs/heads/main",
                kind: .local,
                target: "a41c9e2f",
                upstream: "origin/main",
                isCurrent: true,
                date: Date()
            ),
            BranchRef(
                name: "ghostty-pin",
                fullName: "refs/heads/ghostty-pin",
                kind: .local,
                target: "b1",
                upstream: "origin/ghostty-pin",
                date: Date(timeIntervalSinceNow: -3600)
            ),
            BranchRef(
                name: "worktree-fix-reattach",
                fullName: "refs/heads/worktree-fix-reattach",
                kind: .local,
                target: "c1"
            ),
            BranchRef(
                name: "worktree-ring-buffer",
                fullName: "refs/heads/worktree-ring-buffer",
                kind: .local,
                target: "d1"
            ),
            // Taken for the nwtaken state.
            BranchRef(
                name: "feature/login-redirect",
                fullName: "refs/heads/feature/login-redirect",
                kind: .local,
                target: "f1"
            ),
            BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "a4"),
            BranchRef(
                name: "origin/feature/worktree-fix",
                fullName: "refs/remotes/origin/feature/worktree-fix",
                kind: .remote,
                target: "e1"
            ),
        ]
    }

    func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? { nil }

    func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String {
        committed.insert(project(of: repository))
        return "0c1d2e3"
    }

    func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {}
    func add(paths: [String], in repository: URL) async throws {}
    func stage(_ contents: Data, at path: String, in repository: URL) async throws {}
    func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? { nil }
    func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {}
    func checkout(_ branch: String, track: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {}
    func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws {}
    func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws {}
    func fetch(in repository: URL) async throws {}
    func cloneWithoutCheckout(_ url: String, into folder: URL) async throws {}
    func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize {
        GitTreeSize(files: 0, bytes: 0)
    }
    func checkoutHead(in repository: URL) async throws {}
    func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws -> UncommittedRestore {
        .nothingToRestore
    }
    func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws -> UncommittedRestore {
        .nothingToRestore
    }
    func push(_ request: PushRequest, in repository: URL) async throws {}
    func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {}

    func checkMerge(_ branch: String, into target: String, in repository: URL) async throws -> MergeTreeResult {
        MergeTreeResult(tree: nil, conflictedPaths: [], messages: [])
    }
    func holdsPatches(_ target: String, of revision: String, in repository: URL) async throws -> Bool { false }

    func merge(
        _ branch: String,
        named name: String,
        strategy: MergeStrategy,
        uncommitted: MergeUncommitted,
        in repository: URL
    ) async throws -> MergeOutcome {
        .merged(head: "", uncommitted: .nothingToRestore)
    }

    func mergeStashReason(_ branch: String, in repository: URL) async throws -> MergeStashReason? { nil }

    func mergeWithoutCheckout(
        _ branch: String,
        into target: String,
        at tip: String,
        strategy: MergeStrategy,
        in repository: URL
    ) async throws -> MergeOutcome {
        .merged(head: "", uncommitted: .nothingToRestore)
    }

    func restoreUncommitted(_ stash: String, in repository: URL) async throws -> UncommittedRestore { .restored }

    func undoMerge(into branch: String, merged: String, previous: String, in repository: URL) async throws
        -> MergeUndo
    { .undone }

    func operationInProgress(in repository: URL, status: StatusSnapshot?) async throws -> GitOperation? { nil }
    func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] { [] }
    func abort(_ operation: GitOperation, in repository: URL) async throws {}
    func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? { nil }
    func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? { nil }
    func startMerge(_ target: String, in repository: URL) async throws -> OperationStart { .finished }
    func startRebase(onto target: String, in repository: URL) async throws -> OperationStart { .finished }
    func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile] { [] }
    func accept(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL) async throws {}
    func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?
    { nil }
    func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome { .resolved }
    func workTreeContents(_ path: String, in repository: URL) async -> Data? { nil }
    func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws {}

    func worktrees(in repository: URL) async throws -> [Worktree] { [] }
    func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {}
    func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {}
    func removeWorktree(at path: URL, ifHeadIs head: String, in repository: URL) async throws {}
    func unlockWorktree(at path: URL, in repository: URL) async throws {}
    func repairWorktree(at path: URL, in repository: URL) async throws {}
    func commonDir(in repository: URL) async throws -> URL { repository.appending(path: ".git") }
    func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {}
    func branchExists(_ name: String, in repository: URL) async throws -> Bool { false }
    func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool { false }
    func uniqueCommits(branches: [String], in repository: URL) async throws -> Int { 0 }
    func reflogTips(of name: String, in repository: URL) async throws -> [String] { [] }
}

private actor DemoWorktrees: WorktreeManager {
    private let root: URL
    private let git: DemoGit
    private var created: [String] = []
    private var createdGroups: [String] = []
    private var failing = false
    private let withCopies: Bool
    private let manyCopies: Bool
    private var missing: Set<String> = []

    init(root: URL, git: DemoGit, withCopies: Bool, manyCopies: Bool) {
        self.root = root
        self.git = git
        self.withCopies = withCopies
        self.manyCopies = manyCopies
    }

    func failNext() { failing = true }

    func markMissing(_ name: String) { missing.insert(name) }

    private var createSetup: SetupOutcome?

    func setCreateSetup(_ outcome: SetupOutcome?) { createSetup = outcome }

    /// How a setup run in a workspace ends, by the project folder's name; none runs for the others.
    private var setups: [String: SetupOutcome] = [:]

    func setSetup(_ outcome: SetupOutcome?, of project: String) { setups[project] = outcome }

    /// The worktrees of the workspaces of several repositories made here, by the project folder's name: its
    /// store lists them, so their setups run.
    private var madeGroupWorktrees: [String: [ClassifiedWorktree]] = [:]

    private var fullSetupOutcome: SetupOutcome?
    /// True to keep the full setup running until it is stopped.
    private var fullSetupHangs = false

    func setFullSetup(_ outcome: SetupOutcome?, hangs: Bool) {
        fullSetupOutcome = outcome
        fullSetupHangs = hangs
    }

    func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        WorktreeLayout(root: nil, repoKey: project.lastPathComponent)
    }

    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        NumberedName.numbered("ws", from: 4 + created.count, isTaken: excluding.contains)
    }

    func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? { setups[project.lastPathComponent] }

    func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        if fullSetupHangs {
            try? await Task.sleep(for: .seconds(3600))
            return .cancelled()
        }
        return fullSetupOutcome
    }

    func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout {
        WorktreeLayout(root: self.root.appending(path: DemoMultiRepo.location), repoKey: root.lastPathComponent)
    }

    func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        NumberedName.numbered("ws", from: 4 + createdGroups.count, isTaken: excluding.contains)
    }

    /// Makes the folder and a folder per chosen project, as git would, without running anything.
    func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup {
        let name = options.name ?? "ws-\(4 + createdGroups.count)"
        createdGroups.append(name)
        let folder = root.appending(
            path: "\(DemoMultiRepo.location)/\(DemoMultiRepo.rootName)/\(name)",
            directoryHint: .isDirectory
        )
        let workspace = { (path: URL) in Workspace(name: name, path: path, branch: options.branch, isMain: false) }
        var members: [CreatedWorkspace] = []
        for project in options.orderedProjects {
            let path = folder.appending(path: project.project.lastPathComponent, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            let marker = DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: project.project.path(percentEncoded: false),
                name: name,
                branch: options.branch ?? name,
                base: project.base,
                groupID: options.id
            )
            madeGroupWorktrees[project.project.lastPathComponent, default: []].append(
                ClassifiedWorktree(
                    worktree: Worktree(path: path, head: "c63e1a2", branch: options.branch ?? name),
                    kind: .workspace,
                    parent: project.project,
                    marker: marker
                )
            )
            members.append(CreatedWorkspace(workspace: workspace(path)))
        }
        added?(folder)
        return CreatedGroup(
            name: name,
            branch: options.branch ?? name,
            folder: folder,
            ports: nil,
            root: CreatedWorkspace(workspace: workspace(folder)),
            members: members
        )
    }

    func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace {
        let path = group.folder.appending(path: project.project.lastPathComponent, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return CreatedWorkspace(workspace: Workspace(name: group.name, path: path, branch: group.branch, isMain: false))
    }

    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {}

    func setStandIn(_ standIn: AgentSeat?, of worktree: URL) async throws {}

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace {
        let name = options.name ?? "ws-\(4 + created.count)"
        if failing {
            failing = false
            throw WorktreeError.git(
                .commandFailed(
                    command: "worktree add",
                    status: 128,
                    message: "fatal: 'worktree-\(name)' is already checked out at '…/\(name)'"
                )
            )
        }
        try await Task.sleep(for: .milliseconds(600))
        let path = project.appending(path: ".worktrees/\(name)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        created.append(name)
        return CreatedWorkspace(
            workspace: Workspace(name: name, path: path, branch: "worktree-\(name)", isMain: false),
            setup: createSetup
        )
    }

    func workspaces(in project: URL) async throws -> [Workspace] {
        guard project.lastPathComponent == "drakkar" else { return [] }
        let names = ["fix-reattach", "ring-buffer", "docs-update"] + created
        return [Workspace(name: "main", path: project, branch: "main", isMain: true)]
            + names.map { name in
                Workspace(
                    name: name,
                    path: project.appending(path: ".worktrees/\(name)", directoryHint: .isDirectory),
                    branch: "worktree-\(name)",
                    isMain: false
                )
            }
    }

    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        RemovalResult()
    }

    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] { [] }

    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult { PurgeResult() }

    func trashedWorktrees(settings: Settings, projects: [URL]) async -> [TrashedWorktree] { [] }
}

extension DemoWorktrees: WorktreeInventory {
    func forgetEntry(gitdir: URL) async throws {}

    func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        if let entries = DemoMultiRepo.entries(of: repository, demo: root) {
            let made = madeGroupWorktrees[repository.standardizedFileURL.lastPathComponent] ?? []
            return Inventory(entries: entries + made)
        }
        let gone = missing
        var entries = try await workspaces(in: repository).map { workspace in
            ClassifiedWorktree(
                worktree: Worktree(
                    path: workspace.path,
                    head: nil,
                    branch: workspace.branch,
                    prunableReason: gone.contains(workspace.name) ? "gitdir file points to non-existent location" : nil
                ),
                kind: workspace.isMain ? .main : .inRepositoryWorkspace,
                parent: workspace.isMain ? nil : repository
            )
        }
        if withCopies, repository.lastPathComponent == "drakkar" {
            entries += DemoWorktreeCopies.entries(project: repository, root: root, many: manyCopies)
        }
        return Inventory(entries: entries)
    }
}

/// When the agents last worked in the recent projects, for their ages in the picker.
private struct DemoFinder: AgentProjectFinder {
    let root: URL

    func projects() async -> [AgentProject] {
        let ages: [(String, Double)] = [
            ("clients/shop-web", 5 * 86_400), ("clients/landing", 14 * 86_400), (".config/kitty-config", 7 * 86_400),
            ("ml", 3 * 3600),
        ]
        return ages.map { folder, age in
            AgentProject(
                folder: root.appending(path: folder, directoryHint: .isDirectory),
                agent: .claude,
                sessions: 1,
                lastActivity: Date(timeIntervalSinceNow: -age)
            )
        }
    }
}

private actor DemoLocator: AgentLocator {
    nonisolated let lookupDescription = LoginShellAgentLocator.lookupDescription(of: "claude")
    private let claude: URL
    private var missing = false

    init(claude: URL) {
        self.claude = claude
    }

    func setMissing(_ missing: Bool) { self.missing = missing }

    func locate(configuredPath: String?) async -> AgentLocation {
        missing ? .notFound(configuredPath: nil) : .found(claude)
    }

    func forget() async {}
}

/// A hook server nothing reaches; it keeps the app's MCP tools so the harness can call them as an agent.
private actor DemoHookServer: HookServer {
    private var tools: (any MCPToolHandler)?
    /// Says once, at launch, that the port is lost for good when the harness shows it lost.
    nonisolated let outages: AsyncStream<Void>

    init(losesPort: Bool) {
        outages = AsyncStream { continuation in
            if losesPort { continuation.yield() }
        }
    }

    func start() async throws(HookServerError) -> HookEndpoint {
        HookEndpoint(url: URL(string: "http://127.0.0.1:9/hook") ?? URL(filePath: "/"), token: "demo")
    }

    func stop() async {}
    func provideMCPTools(_ handler: any MCPToolHandler) async { tools = handler }

    func callTool(_ tool: String, _ arguments: [String: JSONValue], agentID: String) async -> MCPToolResult? {
        await tools?.call(tool: tool, arguments: arguments, agentID: agentID)
    }
}

/// What the demo project's git would say about its files: the agent roots, `vendor/` and `docs/` on disk are
/// ignored, except the roots git sees until Ignore on this Mac, which a copied line naming one finds too, and
/// an ignored `vendor/` of 133 MB is not copied unless the copy list names it.
private final class DemoWorkspaceFiles: WorkspaceFileTools {
    private let visible: Mutex<Set<String>>

    init(visibleToGit: Set<String>) {
        visible = Mutex(visibleToGit)
    }

    func ignoredPaths(_ paths: [String], in project: URL) async -> Set<String> {
        let visible = visible.withLock { $0 }
        return Set(
            paths.filter {
                (AgentDefinitions.known.registry.preset(named: $0) != nil || Self.ignored.contains($0))
                    && !visible.contains($0)
                    && Self.exists($0, in: project)
            }
        )
    }

    func visibleToGit(_ paths: [String], in project: URL) async -> Set<String> {
        let visible = visible.withLock { $0 }
        return Set(paths.filter { visible.contains($0) && Self.exists($0, in: project) })
    }

    func visibleCopyPaths(_ lines: [String], in project: URL) async -> [String: [String]]? {
        let visible = visible.withLock { $0 }
        var found: [String: [String]] = [:]
        for line in lines {
            let path = WorkspaceCopyList.normalizedPath(line)
            if visible.contains(path), Self.exists(path, in: project) { found[line] = [path] }
        }
        return found
    }

    func trackedPaths(_ paths: [String], in project: URL) async -> Set<String>? { [] }

    func ignoreOnThisMac(_ path: String, in checkout: URL) async throws {
        _ = visible.withLock { $0.remove(path) }
    }

    /// Ignored besides the agent roots; `notes` is not.
    private static let ignored: Set<String> = ["vendor", "Vendor", "docs"]

    func notCopied(in project: URL, copy: [String]) async -> [NotCopiedEntry] {
        guard Self.exists("vendor", in: project), !copy.contains(where: { $0.hasPrefix("vendor") }) else { return [] }
        return [NotCopiedEntry(name: "vendor", isFolder: true, bytes: 133_000_000)]
    }

    func drakkarFolder(in project: URL) async -> DrakkarFolderFiles { DrakkarFolderFiles() }

    private static func exists(_ name: String, in project: URL) -> Bool {
        FileManager.default.fileExists(atPath: project.appending(path: name).path(percentEncoded: false))
    }
}

private struct DemoSessions: SessionStore {
    func sessions(in scope: SessionScope) async -> [SessionSummary] { [] }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        AsyncStream { continuation in
            let summaries = (0..<16).map { index in
                SessionSummary(
                    id: "\(index)",
                    agent: .claude,
                    cwd: URL(filePath: "/"),
                    title: "",
                    titleSource: .none,
                    branch: nil,
                    messageCount: 1,
                    startedAt: nil,
                    updatedAt: Date(),
                    isHeadless: false,
                    transcript: URL(filePath: "/")
                )
            }
            continuation.yield(
                scope.directories.first?.lastPathComponent == "drakkar" ? summaries : Array(summaries.prefix(4))
            )
        }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] { [] }
    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { _ in }
    }
    func liveSessions() async -> [AgentPresence] { [] }
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { _ in } }
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}
    func hasTranscript(ofSession sessionID: String) async -> Bool? { false }
}

private actor DemoSettings: SettingsStore {
    private var settings = Settings()

    func load() async -> Settings { settings }
    func save(_ settings: Settings) async throws(PersistenceError) { self.settings = settings }

    func changes() async -> AsyncStream<Settings> {
        let current = settings
        return AsyncStream { $0.yield(current) }
    }
}

private struct DemoAppState: AppStateStore {
    /// The projects Welcome lists before any opens.
    var projects: [Project] = []

    func load() async throws(PersistenceError) -> AppState? {
        projects.isEmpty ? nil : AppState(projects: projects)
    }

    func save(_ state: AppState) async throws(PersistenceError) {}
}

private struct DemoNotifier: Notifier {
    var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { false }
    func permission() async -> NotificationPermission { .notDetermined }
    func post(_ notification: BannerNotification) async {}
    func clear(tabID: String) async {}
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { $0.yield(0) } }
}

/// No files outside a repository: the demo's Git log has none untracked.
private struct DemoFileReader: FileReader {
    func read(_ file: URL, limit: Int) async -> Data? { nil }
}

private struct DemoWatcher: FileWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> { AsyncStream { _ in } }

    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { _ in }
    }
}

/// Command lines of the demo processes.
///
/// The process the "Close the pane?" dialog names runs `npm run dev`; ``vim`` runs `vim notes.md`,
/// the second program of "Close the tab?".
nonisolated private struct DemoCommandLines: ProcessCommandLines {
    static let npm: Int32 = 1
    static let vim: Int32 = 2

    func arguments(of pid: Int32) -> [String]? {
        pid == Self.vim ? ["/usr/bin/vim", "notes.md"] : ["/usr/local/bin/npm", "run", "dev"]
    }
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup { .unreadable }
    func isSessionShell(_ pid: Int32) -> Bool { false }
}

// MARK: - A folder of several repositories

/// `ivroshe`: a folder without git holding five repositories, files of its own and three workspaces.
///
/// payments-v2 holds api, web and docs (api and web with commits), fix-login web, infra-alerts infra;
/// admin's main checkout is on `legacy-ui`, web's has three uncommitted files.
nonisolated private enum DemoMultiRepo {
    static let rootName = "ivroshe"
    static let projects = ["admin", "api", "docs", "infra", "web"]
    static let rootFiles = ["CLAUDE.md", "docker-compose.yml", "Makefile"]
    /// Where the workspaces' folders go, under the demo root.
    static let location = "worktrees"

    struct Group {
        let number: Int
        let name: String
        let projects: [String]
        var branch: String { "feature/\(name)" }
        var id: UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number)) ?? UUID() }
    }

    static let groups = [
        Group(number: 1, name: "payments-v2", projects: ["api", "web", "docs"]),
        Group(number: 2, name: "fix-login", projects: ["web"]),
        Group(number: 3, name: "infra-alerts", projects: ["infra"]),
    ]

    /// Lines changed: in a main checkout by `ivroshe/<project>`, in a worktree by `<workspace>/<project>`.
    private static let numbers: [String: (Int, Int)] = [
        "ivroshe/web": (14, 2), "payments-v2/api": (52, 9), "payments-v2/web": (30, 3), "payments-v2/docs": (4, 0),
        "fix-login/web": (9, 3), "infra-alerts/infra": (40, 0),
    ]
    private static let commitsAhead: [String: Int] = [
        "payments-v2/api": 2, "payments-v2/web": 1, "fix-login/web": 1, "infra-alerts/infra": 1,
    ]

    /// Makes the projects' `.git` folders, the root's files and the workspaces' folders.
    static func makeFolders(in demo: URL) {
        let files = FileManager.default
        let root = demo.appending(path: rootName, directoryHint: .isDirectory)
        for project in projects {
            try? files.createDirectory(at: root.appending(path: "\(project)/.git"), withIntermediateDirectories: true)
        }
        for file in rootFiles {
            let path = root.appending(path: file).path(percentEncoded: false)
            if !files.fileExists(atPath: path) { files.createFile(atPath: path, contents: Data()) }
        }
        for group in groups {
            for project in group.projects {
                let folder = worktree(of: project, in: group, demo: demo)
                try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
    }

    static func folder(of group: Group, demo: URL) -> URL {
        demo.appending(path: "\(location)/\(rootName)/\(group.name)", directoryHint: .isDirectory)
    }

    static func worktree(of project: String, in group: Group, demo: URL) -> URL {
        folder(of: group, demo: demo).appending(path: project, directoryHint: .isDirectory)
    }

    /// The project of the folder `folder` is in, `nil` outside the folder's projects.
    static func repository(containing folder: URL, demo: URL) -> URL? {
        let depth = demo.standardizedFileURL.pathComponents.count
        let parts = Array(folder.standardizedFileURL.pathComponents.dropFirst(depth))
        guard parts.count >= 2, parts[0] == rootName, projects.contains(parts[1]) else { return nil }
        return demo.appending(path: "\(rootName)/\(parts[1])", directoryHint: .isDirectory)
    }

    /// `ivroshe/web` for a main checkout, `payments-v2/web` for a worktree.
    private static func key(_ folder: URL) -> String {
        let path = folder.standardizedFileURL
        return path.deletingLastPathComponent().lastPathComponent + "/" + path.lastPathComponent
    }

    static func status(of folder: URL, demo: URL) -> StatusSnapshot? {
        if repository(containing: folder, demo: demo) != nil {
            let project = folder.standardizedFileURL.lastPathComponent
            let changes = project == "web" ? (0..<3).map { FileChange(path: "src/file\($0).ts", kind: .modified) } : []
            return StatusSnapshot(
                branch: project == "admin" ? "legacy-ui" : "main",
                head: "a41c9e2",
                upstream: "origin/main",
                ahead: project == "web" ? 2 : project == "infra" ? 1 : 0,
                changes: changes
            )
        }
        let parent = folder.standardizedFileURL.deletingLastPathComponent().lastPathComponent
        guard let group = groups.first(where: { $0.name == parent }) else { return nil }
        return StatusSnapshot(branch: group.branch, head: "b52d0f1")
    }

    /// A commit of the Git log as the draft lists it.
    struct LogEntry {
        let hash: String
        let project: String
        let subject: String
        let branches: [String]
        let author: String
        let minutesAgo: Int
        let files: [String]
    }

    /// The commits of the Git log, newest first, as the draft lists them.
    private static let history: [LogEntry] = [
        LogEntry(
            hash: "a41c2e0",
            project: "web",
            subject: "Refund button on the order page",
            branches: ["feature/payments-v2"],
            author: "claude",
            minutesAgo: 40,
            files: ["src/pages/Order.tsx", "src/api/refunds.ts"]
        ),
        LogEntry(
            hash: "9f03b1d",
            project: "api",
            subject: "POST /orders/{id}/refund with partial amounts",
            branches: ["feature/payments-v2"],
            author: "claude",
            minutesAgo: 48,
            files: ["payments/refund.py", "payments/routes.py", "tests/test_refund.py"]
        ),
        LogEntry(
            hash: "77e1a90",
            project: "api",
            subject: "Refund model and migration",
            branches: [],
            author: "claude",
            minutesAgo: 62,
            files: ["payments/models.py", "migrations/0042_refund.py"]
        ),
        LogEntry(
            hash: "c2d9e44",
            project: "infra",
            subject: "Alert on the 5xx rate of each service",
            branches: ["main"],
            author: "Novak.J",
            minutesAgo: 140,
            files: ["alerts/http.yaml"]
        ),
        LogEntry(
            hash: "5be0f12",
            project: "web",
            subject: "Merge develop: checkout redesign",
            branches: ["develop"],
            author: "Alex",
            minutesAgo: 235,
            files: ["src/pages/Checkout.tsx"]
        ),
        LogEntry(
            hash: "e81aa07",
            project: "api",
            subject: "Bump fastapi to 0.115",
            branches: ["main"],
            author: "Novak.J",
            minutesAgo: 330,
            files: ["pyproject.toml"]
        ),
        LogEntry(
            hash: "3c6f9d2",
            project: "docs",
            subject: "Payments: how refunds work",
            branches: ["main"],
            author: "Alex",
            minutesAgo: 1_318,
            files: ["payments/refunds.md"]
        ),
        LogEntry(
            hash: "0aa4b7e",
            project: "admin",
            subject: "Orders table pages on the server",
            branches: ["legacy-ui"],
            author: "Alex",
            minutesAgo: 1_395,
            files: ["src/orders/Table.tsx"]
        ),
        LogEntry(
            hash: "d93e5c1",
            project: "web",
            subject: "Checkout: address autocomplete",
            branches: [],
            author: "Alex",
            minutesAgo: 1_550,
            files: ["src/pages/Checkout.tsx"]
        ),
        LogEntry(
            hash: "61b2f80",
            project: "api",
            subject: "Orders: idempotency keys",
            branches: [],
            author: "Novak.J",
            minutesAgo: 1_718,
            files: ["orders/keys.py"]
        ),
        LogEntry(
            hash: "2f7a0c3",
            project: "infra",
            subject: "Postgres 16 on staging",
            branches: [],
            author: "Novak.J",
            minutesAgo: 1_855,
            files: ["k8s/postgres.yaml"]
        ),
    ]
    /// The commit multi-log picks, as the draft does.
    static let pickedSubject = "POST /orders/{id}/refund with partial amounts"

    private static func fullHash(_ short: String) -> String {
        short + String(repeating: "0", count: 40 - short.count)
    }

    /// The commits of a project's main checkout, each on the one before it.
    static func log(of folder: URL, demo: URL) -> [Commit]? {
        guard repository(containing: folder, demo: demo) != nil else { return nil }
        let project = folder.standardizedFileURL.lastPathComponent
        let own = history.filter { $0.project == project }
        return own.enumerated().map { index, entry in
            Commit(
                hash: fullHash(entry.hash),
                parents: index + 1 < own.count ? [fullHash(own[index + 1].hash)] : [],
                author: entry.author,
                email: "\(entry.author.lowercased())@ivroshe.dev",
                date: Date(timeIntervalSinceNow: -Double(entry.minutesAgo) * 60),
                subject: entry.subject,
                refs: entry.branches.map { Ref(name: $0, kind: .local) }
            )
        }
    }

    /// The files of the commit `hash`, `nil` for any other commit.
    static func files(of hash: String) -> [String]? {
        history.first { fullHash($0.hash) == hash }?.files
    }

    /// The local branches of each project, the checked-out one first, as the draft has them.
    private static let branches: [String: [String]] = [
        "api": ["main", "release/2.3", "feature/payments-v2"],
        "web": ["main", "develop", "feature/payments-v2", "feature/fix-login"],
        "infra": ["main", "feature/infra-alerts"],
        "admin": ["legacy-ui", "main"],
        "docs": ["main", "gh-pages"],
    ]

    /// A project's branches and its `origin/main`.
    static func refs(of folder: URL, demo: URL) -> [BranchRef]? {
        guard repository(containing: folder, demo: demo) != nil else { return nil }
        let project = folder.standardizedFileURL.lastPathComponent
        let locals = (branches[project] ?? ["main"]).enumerated().map { index, name in
            BranchRef(
                name: name,
                fullName: "refs/heads/\(name)",
                kind: .local,
                target: fullHash("b\(index)"),
                upstream: name == "main" ? "origin/main" : nil,
                isCurrent: index == 0,
                date: Date(timeIntervalSinceNow: -Double(index) * 3600)
            )
        }
        let remote = BranchRef(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remote, target: "a4")
        return locals + [remote]
    }

    static func numstat(of folder: URL) -> [DiffStat]? {
        guard let (additions, deletions) = numbers[key(folder)] else { return nil }
        return [DiffStat(path: "x", additions: additions, deletions: deletions)]
    }

    static func commits(in folder: URL) -> Int? {
        commitsAhead[key(folder)]
    }

    /// The main checkout of a project and its worktrees in the workspaces, with their markers.
    static func entries(of repository: URL, demo: URL) -> [ClassifiedWorktree]? {
        guard self.repository(containing: repository, demo: demo) != nil else { return nil }
        let project = repository.standardizedFileURL.lastPathComponent
        let main = ClassifiedWorktree(
            worktree: Worktree(path: repository, head: "a41c9e2", branch: project == "admin" ? "legacy-ui" : "main"),
            kind: .main
        )
        let members = groups.filter { $0.projects.contains(project) }.map { group in
            let index = group.projects.firstIndex(of: project) ?? 0
            let marker = DrakkarWorktreeMarker(
                id: UUID(uuidString: String(format: "00000000-0000-0000-%04d-%012d", index + 1, group.number))
                    ?? UUID(),
                projectRoot: repository.path(percentEncoded: false),
                name: group.name,
                branch: group.branch,
                base: "main",
                groupID: group.id
            )
            let path = worktree(of: project, in: group, demo: demo)
            return ClassifiedWorktree(
                worktree: Worktree(path: path, head: "b52d0f1", branch: group.branch),
                kind: .workspace,
                parent: repository,
                marker: marker
            )
        }
        return [main] + members
    }
}

/// What the Git log asks of git beyond ``GitClient`` in the harness: the messages of the made-up commits, and
/// nothing else.
nonisolated private struct DemoGitDetails: GitDetails {
    func commitMessage(of commit: String, in repository: URL) async throws -> String { "" }
    func branches(containing commit: String, in repository: URL) async throws -> [String] { [] }
    func userName(in repository: URL) async throws -> String? { "Novak.J" }
    func userEmail(in repository: URL) async throws -> String? { "deno@example.com" }
    func trackedFiles(in repository: URL) async throws -> [String] { [] }
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] { [] }
    func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? { [] }
    func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] { [] }
    func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        [:]
    }
    func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    { [:] }
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? { nil }
    func remotes(in repository: URL) async throws -> [String] { ["origin"] }
    func pushRemote(of branch: String, in repository: URL) async throws -> String? { nil }
    func pushDefault(in repository: URL) async throws -> String? { nil }
    func createdFrom(_ branch: String, in repository: URL) async throws -> String? { nil }
}
#endif
