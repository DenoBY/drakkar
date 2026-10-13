import AppKit
import DrakkarCore
import DrakkarState

/// Everything of one project below the title bar: sidebar, work area of the current mode, status bar.
///
/// The Workspaces area stays alive in the other modes, hidden, so the project's terminals keep
/// running and keep their size.
package final class ProjectView: FlippedView {
    package let project: ProjectStore
    private let hooks: WindowHooks
    private let sidebar: SidebarView
    private let workspaces: WorkspacesArea
    private var provided: [WorkMode: NSView] = [:]
    /// Status bars the Sessions and Files modes draw instead of the project's.
    private var providedBars: [WorkMode: NSView] = [:]
    private let statusBar: StatusBarView
    private let sidebarEdge = DividerHandle(.horizontal)
    /// Width of the sidebar when the current drag of its edge began.
    private var dragStartWidth: CGFloat = 0
    /// Width the user dragged the sidebar to, `nil` for the default; the layout keeps it in limits.
    ///
    /// Comes from the app state, and from the edge itself while it is dragged.
    private var wantedSidebarWidth: Double?
    private var loop: ObservationLoop?
    private var sizeLoop: ObservationLoop?

    /// Creates the view; `onNewWorkspaceWithOptions` opens the New workspace form.
    package init(
        project: ProjectStore,
        pool: TerminalPool,
        hooks: WindowHooks,
        onNewWorkspaceWithOptions: @escaping () -> Void
    ) {
        self.project = project
        self.hooks = hooks
        sidebar = SidebarView(project: project, hooks: hooks, onNewWorkspaceWithOptions: onNewWorkspaceWithOptions)
        workspaces = WorkspacesArea(project: project, pool: pool, hooks: hooks)
        statusBar = StatusBarView(project: project)
        super.init(frame: .zero)
        addSubview(workspaces)
        addSubview(sidebar)
        addSubview(statusBar)
        addSubview(sidebarEdge)
        sidebarEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartWidth = sidebar.frame.width
        }
        sidebarEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            let width = PanelLimits.sidebarWidth(Double(dragStartWidth + offset), totalWidth: bounds.width)
            wantedSidebarWidth = Double(width)
            needsLayout = true
        }
        // Other windows and the saved state follow once, when the drag ends.
        sidebarEdge.onEnd = { [weak self] in
            guard let self else { return }
            project.app?.resizeSidebar(to: wantedSidebarWidth)
        }
        sidebarEdge.onReset = { [weak project] in project?.app?.resizeSidebar(to: nil) }
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`, which also moves focus: the width changes alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedSidebarWidth = project.app?.sidebarWidth
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The Workspaces area, for menu commands on tabs and panes.
    package var workspacesArea: WorkspacesArea { workspaces }

    private func render() {
        let mode = project.mode
        sidebar.isHidden = project.isSidebarHidden
        sidebarEdge.isHidden = project.isSidebarHidden
        workspaces.isHidden = mode != .workspaces
        if mode != .workspaces, provided[mode] == nil {
            let provider = mode == .sessions ? hooks.sessions : hooks.files
            let view =
                provider?.makeWorkArea(for: project)
                ?? EmptyStateView(title: mode == .sessions ? "Sessions" : "Files", message: "Not available yet.")
            addSubview(view, positioned: .below, relativeTo: sidebar)
            provided[mode] = view
            if let bar = provider?.makeStatusBar(for: project) {
                addSubview(bar)
                providedBars[mode] = bar
            }
        }
        for (key, view) in provided { view.isHidden = key != mode }
        for (key, bar) in providedBars { bar.isHidden = key != mode }
        statusBar.isHidden = providedBars[mode] != nil
        if mode == .workspaces { workspaces.focusActiveTab() }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let barHeight = Metrics.statusBarHeight
        statusBar.frame = NSRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        for bar in providedBars.values { bar.frame = statusBar.frame }
        let height = bounds.height - barHeight
        let width = PanelLimits.sidebarWidth(wantedSidebarWidth, totalWidth: bounds.width)
        let sidebarWidth: CGFloat = sidebar.isHidden ? 0 : width
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let thickness = Metrics.resizeHandleThickness
        sidebarEdge.frame = NSRect(x: width - (thickness + 1) / 2, y: 0, width: thickness, height: height)
        let area = NSRect(x: sidebarWidth, y: 0, width: bounds.width - sidebarWidth, height: height)
        workspaces.frame = area
        for view in provided.values { view.frame = area }
    }
}
