import AppKit
import DrakkarModel
import DrakkarState

/// Keeps one project window per ``WindowModel`` and shows Welcome when none is open.
@MainActor
package final class WindowCoordinator: WindowPerformer {
    private static let log = DrakkarLog(.app)
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let projectList: WelcomeStore?
    private var controllers: [UUID: ProjectWindowController] = [:]
    private var showsWelcome = false
    /// Welcome and the first run, shown while no project window is open.
    package var welcome: WelcomeWindowController?
    /// The Scratch window, which outlives every project window.
    private var scratchWindow: ScratchWindowController?
    /// The windows of the hosts' logs and of the servers' shells, each on its server.
    private var hostLogWindows: [HostLogWindowController] = []
    private var hostShellWindows: [HostLogWindowController] = []
    private var loop: ObservationLoop?
    private var inboxLoop: ObservationLoop?
    /// True while a project opens for what the Inbox wants shown.
    private var isOpeningForInbox = false
    /// Where the last Install in terminal typed its command, for See the pane.
    private var lastInstall = InstallTarget()

    private struct InstallTarget {
        weak var project: ProjectStore?
        weak var pane: PaneModel?
    }

    /// Creates the coordinator; call ``start()`` once the app is launched.
    ///
    /// - Parameters:
    ///   - store: The app state.
    ///   - pool: Terminals of the panes.
    ///   - hooks: Actions other parts of the app provide.
    ///   - projectList: The Welcome list, for the project picker under "+" of every window; without
    ///     it "+" opens the folder panel.
    package init(store: AppStore, pool: TerminalPool, hooks: WindowHooks, projectList: WelcomeStore? = nil) {
        self.store = store
        self.pool = pool
        self.hooks = hooks
        self.projectList = projectList
        hooks.windows = self
    }

    package func perform(_ action: WindowAction) {
        switch action {
        case .typeInAgent(let project, let pane, let text):
            pool.terminal(for: pane, in: project)?.sendText(text)
        case .openWorkspaceSettings(let project):
            openWorkspaceSettings(for: project)
        case .chooseSharedVersion(let project, let line):
            openWorkspaceSettings(for: project, choosing: line)
        }
    }

    /// Logs of a server no open project has a place on: its host's log in a window of its own, the one open brought
    /// forward.
    ///
    /// - Returns: False while the server does not answer.
    package func openHostLog(on server: String) -> Bool {
        // By the server it is on now: a rename keeps the window.
        if let open = hostLogWindows.first(where: { $0.server == server }) {
            open.comeForward()
            return true
        }
        guard let pane = store.serverPlaces.hostLogs.open(on: server) else { return false }
        let controller = HostLogWindowController(server: server, pane: pane, store: store, pool: pool)
        controller.onClose = { [weak self, weak controller] in self?.hostLogWindows.removeAll { $0 === controller } }
        hostLogWindows.append(controller)
        hooks.activateApp()
        controller.comeForward()
        return true
    }

    /// Open terminal on <server> of a move, for a server no open project has a place on: a shell in its home in a
    /// window of its own, the one open brought forward.
    ///
    /// - Returns: False while the server does not answer.
    package func openHostShell(on server: String) -> Bool {
        if let open = hostShellWindows.first(where: { $0.server == server }) {
            open.comeForward()
            return true
        }
        guard let pane = store.serverPlaces.hostShells.open(on: server) else { return false }
        let controller = HostLogWindowController(
            server: server,
            pane: pane,
            store: store,
            pool: pool,
            panes: store.serverPlaces.hostShells
        )
        controller.onClose = { [weak self, weak controller] in self?.hostShellWindows.removeAll { $0 === controller } }
        hostShellWindows.append(controller)
        hooks.activateApp()
        controller.comeForward()
        return true
    }

    /// The Scratch window, once started: the connection gives it its machine.
    package var scratch: ScratchWindowController? { scratchWindow }

    /// The questions a quit asks first, a window at a time: "Discard changes?" of each Workspace settings card with
    /// edits.
    package var quitQuestions: [() async -> Bool] {
        store.appWindows.windows.compactMap { controllers[$0.id]?.quitQuestion }
    }

    /// Starts following the store's windows.
    package func start() {
        scratchWindow = ScratchWindowController(store: store, pool: pool, hooks: hooks)
        loop = ObservationLoop { [weak self] in self?.sync() }
        inboxLoop = ObservationLoop { [weak self] in self?.followInbox() }
    }

    /// Tells the Inbox whether a window shows it, and opens what another part of the app wants shown.
    private func followInbox() {
        let inbox = store.inbox
        // Opened first: a change made inside this pass does not start another, and what the screen
        // selects counts as read only once it is told it opened.
        openWhatInboxWants()
        let isShown = store.appWindows.windows.contains { $0.selectedProject?.viewState.isInboxOpen == true }
        if isShown != inbox.isScreenOpen {
            if isShown { inbox.screenOpened() } else { inbox.screenClosed() }
        }
    }

    private func openWhatInboxWants() {
        let inbox = store.inbox
        guard inbox.itemToShow != nil else { return }
        // A controller outlives its window for a moment: the project it shows may be closed already.
        let front = frontmostController?.project.flatMap { project in
            store.appWindows.windows.contains { $0.selectedProject === project } ? project : nil
        }
        if let project = front ?? store.appWindows.windows.first?.selectedProject {
            store.appWindows.select(project)
            project.viewState.openInbox()
            inbox.showHandled()
        } else if store.stateKeeper.isReady, !isOpeningForInbox {
            isOpeningForInbox = true
            Task { [weak self] in
                // With no project known, Welcome stays and the request waits for a project.
                guard let root = await self?.store.projectToOpenForInbox() else {
                    self?.isOpeningForInbox = false
                    return
                }
                // Re-check after await: a project may have opened for it, or the request been handled.
                if let self, self.store.inbox.itemToShow != nil,
                    self.store.appWindows.windows.first?.selectedProject == nil
                {
                    await self.store.open(root)
                }
                self?.isOpeningForInbox = false
            }
        }
    }

    /// The project window in front, if any.
    package var frontController: ProjectWindowController? {
        let key = NSApp.keyWindow ?? NSApp.mainWindow
        return controllers.values.first { $0.window === key }
    }

    /// Asks for a folder and opens it as a project, in the front window or a new one.
    package func openFolder(in window: WindowModel? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a project folder"
        panel.directoryURL = FinderPaths.panelStart(nil)
        // The window in front may be Scratch or Settings, which hold no project.
        let target = window ?? frontmostController?.model
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.store.open(url, in: target)
            }
        }
    }

    /// Types an install command in a new shell pane on the right of a project's active tab, in
    /// Workspaces, without running it; the window comes to the front.
    ///
    /// - Parameters:
    ///   - command: The command, such as `brew install pyright`.
    ///   - project: The project; `nil` takes the frontmost project window's, as from Settings.
    /// - Returns: The name of the project that got the pane; `nil` when no project is open.
    @discardableResult
    package func installInTerminal(_ command: String, in project: ProjectStore? = nil) -> String? {
        let controller: ProjectWindowController?
        if let project {
            controller = ProjectWindowController.holding(project, among: Array(controllers.values))
        } else {
            controller = frontmostController
        }
        guard let controller, let target = project ?? controller.project,
            let pane = target.tabState.openShellOnTheRight()
        else { return nil }
        lastInstall = InstallTarget(project: target, pane: pane)
        bringForward(target, in: controller)
        pool.typeAtPrompt(command, in: pane, project: target)
        return target.project.name
    }

    /// Opens a shell tab on this Mac in the main checkout of the frontmost project window's project and types `command`
    /// at its prompt without running it, as Open in a tab of the setup's setup-token does; the window comes to the
    /// front.
    ///
    /// - Returns: False when no project is open.
    @discardableResult
    package func typeInNewTab(_ command: String) -> Bool {
        guard let controller = frontmostController, let shown = controller.project else { return false }
        let target = shown.tabStore
        guard !target.isServerPlace else { return false }
        let before = Set(target.tabs.map(ObjectIdentifier.init))
        target.showPlace(target)
        target.tabState.openNewTab(.shell, in: target.main)
        guard let tab = target.tabs.first(where: { !before.contains(ObjectIdentifier($0)) }),
            let pane = tab.orderedPanes.first
        else { return false }
        bringForward(target, in: controller)
        pool.typeAtPrompt(command, in: pane, project: target)
        return true
    }

    /// The project window nearest the front, even while Settings is the key window.
    private var frontmostController: ProjectWindowController? {
        NSApp.orderedWindows.lazy.compactMap { window in
            self.controllers.values.first { $0.window === window }
        }.first ?? controllers.values.first
    }

    /// Shows a project's Workspace settings over its window and brings the window forward.
    ///
    /// A repository of a folder of several shows in the folder's window, picked in its list. With `line`, the question
    /// of which version of that shared line every machine keeps shows over it.
    package func openWorkspaceSettings(for project: ProjectStore, choosing line: String? = nil) {
        guard let controller = ProjectWindowController.holding(project, among: Array(controllers.values)) else {
            return Self.log.error("No window holds the project whose Workspace settings were asked for")
        }
        bringForward(project, in: controller)
        controller.showWorkspaceSettings(for: project, choosing: line)
    }

    /// Brings the pane of the last Install in terminal to the front, as See the pane does.
    package func showInstallPane() {
        guard let project = lastInstall.project, let pane = lastInstall.pane,
            let tab = project.tabs.first(where: { $0.orderedPanes.contains { $0 === pane } }),
            let controller = ProjectWindowController.holding(project, among: Array(controllers.values))
        else { return }
        project.tabState.activate(tab)
        bringForward(project, in: controller)
    }

    private func bringForward(_ project: ProjectStore, in controller: ProjectWindowController) {
        controller.bringToFront(project)
        controller.window?.makeKeyAndOrderFront(nil)
        hooks.activateApp()
    }

    private func sync() {
        let windows = store.appWindows.windows
        let alive = Set(windows.map(\.id))
        for (id, controller) in controllers where !alive.contains(id) {
            controllers[id] = nil
            controller.close()
        }
        for model in windows where controllers[model.id] == nil {
            let controller = ProjectWindowController(
                model: model,
                store: store,
                pool: pool,
                hooks: hooks,
                projectList: projectList
            )
            controller.onOpenFolder = { [weak self, weak model] in self?.openFolder(in: model) }
            controllers[model.id] = controller
            controller.showWindow(nil)
        }
        if store.stateKeeper.isReady, windows.isEmpty {
            if !showsWelcome { showWelcome() }
        } else if showsWelcome {
            showsWelcome = false
            welcome?.close()
        }
    }

    /// Brings Welcome forward, as when the Dock icon is clicked with no window open.
    package func showWelcome() {
        showsWelcome = true
        welcome?.present()
    }
}
