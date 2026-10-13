import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Git log slot, from the Git panel of `Main.dc.html`.
///
/// The panel is 340 tall; its header is 34 with the "—" button 28×26 at `padding: 0 8px`.
private enum GitLogMetrics {
    static let height: CGFloat = 340
    static let headerHeight: CGFloat = 34
    static let titleWidth: CGFloat = 60
    static let hideWidth: CGFloat = 28
    static let hideHeight: CGFloat = 26
    static let hideIcon: CGFloat = 14
    static let hideRight: CGFloat = 8
    static let hideTop: CGFloat = 4
}

/// The Workspaces work area: the tab strip, the active tab's panes, and the Git log slot (⌘9).
///
/// Every tab of the project keeps its view in the window, hidden when not shown, so its terminals
/// keep running and keep their size: tabs in the background, and tabs not opened since launch.
package final class WorkspacesArea: FlippedView {
    private weak var project: ProjectStore?
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let strip: TabStripView
    private let content = FlippedView()
    private var tabViews: [UUID: TabContentView] = [:]
    private var gitLog: GitLogSlot?
    private var empty: EmptyStateView?
    private var loop: ObservationLoop?
    private var shownTabID: UUID?

    /// Creates the area for `project`.
    package init(project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.project = project
        self.pool = pool
        self.hooks = hooks
        strip = TabStripView(project: project, hooks: hooks)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        addSubview(strip)
        addSubview(content)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The tab strip, for the "+" and split menus opened from the app menu.
    package var tabStrip: TabStripView { strip }

    /// Focuses the active tab's terminal.
    package func focusActiveTab() {
        guard let id = project?.activeTabID else { return }
        tabViews[id]?.focus()
    }

    /// Moves keyboard focus to the next (`1`) or previous (`-1`) pane of the active tab.
    package func moveFocus(by offset: Int) {
        guard let id = project?.activeTabID else { return }
        tabViews[id]?.moveFocus(by: offset)
    }

    private func render() {
        guard let project else { return }
        let tabs = project.tabs
        let alive = Set(tabs.map(\.id))
        for (id, view) in tabViews where !alive.contains(id) {
            view.removeFromSuperview()
            tabViews[id] = nil
        }
        for tab in tabs where tabViews[tab.id] == nil {
            let view = TabContentView(tab: tab, project: project, pool: pool, hooks: hooks)
            view.frame = content.bounds
            view.isHidden = true
            content.addSubview(view)
            tabViews[tab.id] = view
        }
        let active = project.activeTabID
        for (id, view) in tabViews { view.isHidden = id != active }
        if active != shownTabID {
            shownTabID = active
            if let active, let view = tabViews[active] {
                DispatchQueue.main.async { [weak view] in view?.focus() }
            }
        }
        updateEmptyState(project, hasTab: active != nil)
        updateGitLog(project)
        needsLayout = true
    }

    private func updateEmptyState(_ project: ProjectStore, hasTab: Bool) {
        if hasTab {
            empty?.removeFromSuperview()
            empty = nil
            return
        }
        guard empty == nil else { return }
        let shell = ChromeButton("New shell tab", style: .secondary) { [weak project] in project?.newTab(.shell) }
        let claude = ChromeButton("New claude tab", style: .primary) { [weak project] in project?.newTab(.claude) }
        let view = EmptyStateView(
            title: "No tab open",
            message: "Open a tab with + or ⌘T, or click a workspace in the sidebar.",
            actions: [shell, claude]
        )
        content.addSubview(view)
        empty = view
    }

    private func updateGitLog(_ project: ProjectStore) {
        let open = project.isGitLogOpen && project.repository.isGit
        if open, gitLog == nil {
            let slot = GitLogSlot(body: hooks.gitLogPanel?(project)) { [weak project] in project?.toggleGitLog() }
            addSubview(slot)
            gitLog = slot
        } else if !open, let gitLog {
            gitLog.removeFromSuperview()
            self.gitLog = nil
        }
    }

    override package func layout() {
        super.layout()
        strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.tabStripHeight)
        let logHeight: CGFloat = gitLog == nil ? 0 : min(GitLogMetrics.height, bounds.height / 2)
        gitLog?.frame = NSRect(x: 0, y: bounds.height - logHeight, width: bounds.width, height: logHeight)
        content.frame = NSRect(
            x: 0,
            y: Metrics.tabStripHeight,
            width: bounds.width,
            height: max(0, bounds.height - Metrics.tabStripHeight - logHeight)
        )
        for view in tabViews.values { view.frame = content.bounds }
        empty?.frame = content.bounds
    }
}

/// The frame of the Git log panel: title row with a hide button, the panel itself below.
private final class GitLogSlot: Surface {
    private let title = TextLabel("Git", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let hide = ChromeButton(icon: .minus, style: .toolbar)
    private let header = Surface()
    private let body: NSView?

    init(body: NSView?, onHide: @escaping () -> Void) {
        self.body = body
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top]
        header.dividers = [.bottom]
        hide.iconSize = GitLogMetrics.hideIcon
        hide.toolTip = "Hide (⌘9)"
        hide.onPress = onHide
        header.addSubview(title)
        header.addSubview(hide)
        addSubview(header)
        if let body { addSubview(body) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = GitLogMetrics
        // The top divider takes the first point.
        header.frame = NSRect(x: 0, y: 1, width: bounds.width, height: Dims.headerHeight)
        header.place(title, x: DesignTokens.Space.s12, height: Dims.headerHeight, width: Dims.titleWidth)
        hide.frame = NSRect(
            x: bounds.width - Dims.hideRight - Dims.hideWidth,
            y: Dims.hideTop,
            width: Dims.hideWidth,
            height: Dims.hideHeight
        )
        let bodyTop = 1 + Dims.headerHeight
        body?.frame = NSRect(x: 0, y: bodyTop, width: bounds.width, height: max(0, bounds.height - bodyTop))
    }
}
