import AppKit
import DrakkarCore
import DrakkarState

/// The window shown while no project is open: the first run, or Welcome with the project list.
package final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    private let welcome: WelcomeStore
    private let root = WelcomeRootView()
    private let titleBar = AppTitleBar(title: "Welcome to Drakkar")
    private let sidebar: WelcomeSidebar
    private let firstRun: FirstRunView
    private let list: WelcomeListView
    private let statusBar = AppStatusBar()
    private var loop: ObservationLoop?

    /// Opens the Workspace settings of the project rooted at the URL, from a project's menu.
    package var onWorkspaceSettings: ((URL) -> Void)? {
        get { list.onWorkspaceSettings }
        set { list.onWorkspaceSettings = newValue }
    }

    /// Creates the window.
    ///
    /// - Parameters:
    ///   - welcome: The list and what was found in Claude Code.
    ///   - version: The app version under the name.
    ///   - openFolder: Asks for a folder and opens it (⌘O).
    ///   - openSettings: Opens the Settings window (⌘,).
    package init(
        welcome: WelcomeStore,
        version: String,
        openFolder: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.welcome = welcome
        sidebar = WelcomeSidebar(version: version)
        firstRun = FirstRunView(welcome: welcome)
        list = WelcomeListView(welcome: welcome)
        let window = AppWindow.make(
            size: WelcomeMetrics.windowSize,
            minSize: WelcomeMetrics.minimumSize,
            title: "Welcome to Drakkar"
        )
        super.init(window: window)
        window.delegate = self
        sidebar.onSettings = openSettings
        firstRun.onOpenFolder = openFolder
        firstRun.onChooseClaude = { [weak self] in self?.chooseClaude() }
        list.onOpenFolder = openFolder
        root.titleBar = titleBar
        root.sidebar = sidebar
        root.statusBar = statusBar
        root.onFind = { [weak self] in self?.list.focusSearch() }
        [firstRun, list, sidebar, statusBar, titleBar].forEach(root.addSubview)
        window.contentView = root
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Brings the window forward and looks for folders and `claude` again.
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
        sidebar.show(projectCount: welcome.app.knownProjects.count)
        if firstRun {
            statusBar.show([AppStatusBar.item("No projects yet")], trailing: "⌘O open folder")
        } else {
            let counts = welcome.agentCounts
            statusBar.show(
                [
                    AppStatusBar.item("\(counts.working) working", dot: Theme.Color.statusWorking),
                    AppStatusBar.item("\(counts.needsYou) needs you", dot: Theme.Color.statusWaiting),
                ],
                trailing: "⌘O open folder"
            )
        }
        if let notice = welcome.notice, let window {
            welcome.noticeShown()
            OverlayHost.of(window)?.noticeBase = AppChromeMetrics.statusBarHeight + Metrics.noticeInset
            NoticeView(dot: .error, title: notice, detail: "Remove it from the list or open its new place").show(
                in: window
            )
        }
        root.needsLayout = true
    }

    private func chooseClaude() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.message = "Choose the claude program"
        panel.prompt = "Use"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                await self?.welcome.useClaude(at: url.path(percentEncoded: false))
            }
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
