import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The window shown while no project is open: the first run, or Welcome with the project list.
package final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    private let welcome: WelcomeStore
    private let app: AppStore
    private let root = WelcomeRootView()
    private let titleBar = AppTitleBar(title: "Welcome to Drakkar")
    private let sidebar: WelcomeSidebar
    private let firstRun: FirstRunView
    private let list: WelcomeListView
    private let statusBar = AppStatusBar()
    private var loop: ObservationLoop?
    private var notices: NoticeStack?
    /// This Mac and the servers; `nil` shows nothing of servers.
    private let machines: MachinesModel?

    /// Open folder on a server: the picker of the server named first; `nil` keeps Open folder on this Mac alone.
    package var onOpenOnServer: ((String?) -> RemoteFolderModel?)? {
        get { list.onOpenOnServer }
        set {
            list.onOpenOnServer = newValue
            firstRun.onOpenOnServer = newValue
        }
    }

    /// Opens the Workspace settings of the project rooted at the URL, from a project's menu.
    package var onWorkspaceSettings: ((URL) -> Void)? {
        get { list.onWorkspaceSettings }
        set { list.onWorkspaceSettings = newValue }
    }

    /// Creates the window.
    ///
    /// - Parameters:
    ///   - welcome: The list and the folders the agents worked in.
    ///   - app: The store whose notices, activities and known projects the window shows.
    ///   - version: The app version under the name.
    ///   - openFolder: Asks for a folder and opens it.
    ///   - openSettings: Opens the Settings window (⌘,).
    ///   - machines: This Mac and the servers, for the MACHINES group and the projects' machine labels.
    package init(
        welcome: WelcomeStore,
        app: AppStore,
        version: String,
        openFolder: @escaping () -> Void,
        openSettings: @escaping () -> Void,
        machines: MachinesModel? = nil
    ) {
        self.welcome = welcome
        self.app = app
        self.machines = machines
        sidebar = WelcomeSidebar(version: version)
        firstRun = FirstRunView(welcome: welcome)
        firstRun.machines = machines
        list = WelcomeListView(welcome: welcome, app: app, machines: machines)
        let window = AppWindow.make(
            size: WelcomeMetrics.windowSize,
            minSize: WelcomeMetrics.minimumSize,
            title: "Welcome to Drakkar"
        )
        super.init(window: window)
        window.delegate = self
        sidebar.onSettings = openSettings
        firstRun.onOpenFolder = openFolder
        firstRun.onChooseAgent = { [weak self] in self?.chooseProgram(of: $0) }
        list.onOpenFolder = openFolder
        root.titleBar = titleBar
        root.sidebar = sidebar
        root.statusBar = statusBar
        statusBar.showActivities(of: app.activities)
        root.onFind = { [weak self] in self?.list.focusSearch() }
        [firstRun, list, sidebar, statusBar, titleBar].forEach(root.addSubview)
        window.contentView = root
        OverlayHost.of(window)?.noticeBase = AppChromeMetrics.statusBarHeight + Metrics.noticeInset
        let presenter = NoticePresenter(store: app, hooks: nil, window: window)
        notices = NoticeStack(store: app, window: window, place: .welcome, presenter: presenter)
        loop = ObservationLoop { [weak self] in self?.render() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appActivated),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    package func refresh() async { await welcome.refresh() }

    /// Brings the window forward and looks for folders and the agents' programs again.
    package func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        list.showLatest()
        Task { [welcome] in await welcome.refresh() }
    }

    private func render() {
        let firstRun = welcome.isFirstRun
        self.firstRun.isHidden = !firstRun
        list.isHidden = firstRun
        root.main = firstRun ? self.firstRun : list
        sidebar.show(projectCount: app.knownProjects.all.count)
        sidebar.show(machines: machines, roots: app.knownProjects.all.map(\.root))
        _ = machines.map { ($0.welcomeFilter, $0.servers, $0.places) }
        // No agent counts: Welcome shows only while no project window is open, so none run.
        statusBar.show(firstRun ? [AppStatusBar.item("No projects yet")] : [], trailing: "")
        root.needsLayout = true
    }

    /// The user may have installed an agent in another app meanwhile.
    @objc private func appActivated() {
        guard window?.isVisible == true, welcome.isFirstRun else { return }
        Task { [welcome] in await welcome.lookForMissingAgents() }
    }

    private func chooseProgram(of kind: AgentKind) {
        guard let window else { return }
        AgentProgramPanel.ask(for: kind, over: window, configured: app.settings.agentPaths[kind]) { [welcome] path in
            await welcome.useAgent(kind, at: path)
        }
    }

    // MARK: - Window delegate

    package func windowDidResize(_ notification: Notification) {
        titleBar.positionTrafficLights()
    }

    package func windowDidExitFullScreen(_ notification: Notification) {
        titleBar.positionTrafficLights()
    }

    package func windowDidChangeOcclusionState(_ notification: Notification) {
        list.showLatest()
    }

    package func windowWillClose(_ notification: Notification) {
        app.noticeCenter.windowClosed(.welcome)
    }
}

/// Lays out the title bar, sidebar, main area and status bar; ⌘F goes to the search field.
private final class WelcomeRootView: FlippedView {
    weak var titleBar: NSView?
    weak var sidebar: NSView?
    weak var statusBar: NSView?
    weak var main: NSView?
    var onFind: (() -> Void)?

    override func layout() {
        super.layout()
        let top = DesignTokens.Size.titlebar
        let bottom = AppChromeMetrics.statusBarHeight
        titleBar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        statusBar?.frame = NSRect(x: 0, y: bounds.height - bottom, width: bounds.width, height: bottom)
        let bodyHeight = max(0, bounds.height - top - bottom)
        let sidebarWidth = WelcomeMetrics.sidebarWidth
        sidebar?.frame = NSRect(x: 0, y: top, width: sidebarWidth, height: bodyHeight)
        main?.frame = NSRect(x: sidebarWidth, y: top, width: max(0, bounds.width - sidebarWidth), height: bodyHeight)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.shortcutCharacters == "f"
        {
            onFind?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
