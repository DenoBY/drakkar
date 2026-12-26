import AppKit
import DrakkarModel
import DrakkarState

/// Keeps one project window per ``WindowModel`` and shows Welcome when none is open.
@MainActor
package final class WindowCoordinator: WindowPerformer {
    private static let log = DrakkarLog(.app)
    private let app: any WindowCoordinatorApp
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let maker: WindowMaker
    private let inboxOpening: InboxOpening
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
    /// Where the last Install in terminal typed its command, for See the pane.
    private var lastInstall = InstallTarget()

    private struct InstallTarget {
        // swiftlint:disable:previous ui_logic_whole_store - names the pane See the pane shows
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
        app = store
        self.pool = pool
        self.hooks = hooks
        maker = WindowMaker(store: store, pool: pool, hooks: hooks, projectList: projectList)
        inboxOpening = InboxOpening(app: store)
    }

    package func perform(_ action: WindowAction) {
        switch action {
        case .typeInAgent(let project, let pane, let text):
            Task {
                let isGiven = await project.give(text, to: pane) {
                    guard let terminal = pool.terminal(for: pane, in: project) else { return false }
                    terminal.sendText(text)
                    return true
                }
                if !isGiven { project.tellTextNotGiven(to: pane) }
            }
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
        guard let pane = app.hostTerminals.hostLogs.open(on: server) else { return false }
        let controller = maker.hostWindow(on: server, showing: pane, of: app.hostTerminals.hostLogs)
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
        guard let pane = app.hostTerminals.hostShells.open(on: server) else { return false }
        let controller = maker.hostWindow(on: server, showing: pane, of: app.hostTerminals.hostShells)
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
        app.projectWindows.compactMap { controllers[$0.id]?.quitQuestion }
    }

    /// Starts following the store's windows.
    package func start() {
        scratchWindow = maker.scratch()
        loop = ObservationLoop { [weak self] in self?.sync() }
        inboxLoop = ObservationLoop { [weak self] in self?.followInbox() }
    }

    private func followInbox() {
        inboxOpening.follow(front: { frontmostController?.project })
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
                await self.app.openChosenFolder(url, in: target)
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
        type(command, inNewTabFor: nil)
    }

    /// Runs the agent's own command that makes it ready in a new shell tab, whose end looks at the agent again.
    package func run(_ remedy: AgentRemedy, of agent: AgentKind) {
        guard let command = app.agentPrograms.shellCommand(remedy, of: agent) else { return }
        type(command, inNewTabFor: agent)
    }

    @discardableResult
    private func type(_ command: String, inNewTabFor remedied: AgentKind?) -> Bool {
        let onThisMac = controllersFromTheFront.first { $0.project?.tabStore.isServerPlace == false }
        guard let controller = onThisMac, let target = controller.project?.tabStore else { return false }
        let before = Set(target.tabs.map(ObjectIdentifier.init))
        target.showPlace(target)
        target.tabState.openNewTab(.shell, in: target.main)
        guard let tab = target.tabs.first(where: { !before.contains(ObjectIdentifier($0)) }),
            let pane = tab.orderedPanes.first
        else { return false }
        pane.shell.remediedAgent = remedied
        bringForward(target, in: controller)
        pool.typeAtPrompt(command, in: pane, project: target, submit: remedied != nil)
        return true
    }

    /// The project window nearest the front, even while Settings is the key window.
    private var frontmostController: ProjectWindowController? { controllersFromTheFront.first }

    private var controllersFromTheFront: [ProjectWindowController] {
        let ordered = NSApp.orderedWindows.compactMap { window in
            controllers.values.first { $0.window === window }
        }
        return ordered + controllers.values.filter { controller in !ordered.contains { $0 === controller } }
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
        let windows = app.projectWindows
        let alive = Set(windows.map(\.id))
        for (id, controller) in controllers where !alive.contains(id) {
            controllers[id] = nil
            controller.close()
        }
        for model in windows where controllers[model.id] == nil {
            let controller = maker.projectWindow(of: model)
            controller.onOpenFolder = { [weak self, weak model] in self?.openFolder(in: model) }
            controllers[model.id] = controller
            controller.showWindow(nil)
        }
        if app.areWindowsRestored, windows.isEmpty {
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
