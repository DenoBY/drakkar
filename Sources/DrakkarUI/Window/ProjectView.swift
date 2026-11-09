import AppKit
import DrakkarCore
import DrakkarState

/// Everything of one project below the title bar: mode rail, side panel of the current mode, its work
/// area with the Git log under it, status bar.
///
/// The Workspaces area stays alive in the other modes, hidden, so the project's terminals keep
/// running and keep their size. The Git log belongs to the project, not to a mode: it stays open
/// across mode changes.
package final class ProjectView: FlippedView {
    package let project: ProjectStore
    private let hooks: WindowHooks
    private let rail: ModeRail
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
    private var gitLog: GitLogSlot?
    private var inbox: InboxScreen?
    /// The side panel is part of the mode, whether or not the Inbox covers it.
    private var isPanelShown = false
    private let pool: TerminalPool
    private let logEdge = DividerHandle(.vertical)
    /// Height of the Git log when the current drag of its top edge began.
    private var dragStartLogHeight: CGFloat = 0
    /// Height the user dragged the Git log to, `nil` for the default; the layout keeps it in limits.
    ///
    /// Comes from the app state, and from the edge itself while it is dragged.
    private var wantedLogHeight: Double?
    private var loop: ObservationLoop?
    private var logLoop: ObservationLoop?
    private var sizeLoop: ObservationLoop?
    private var inboxLoop: ObservationLoop?

    /// Creates the view; `onNewWorkspaceWithOptions` opens the New workspace form.
    package init(
        project: ProjectStore,
        pool: TerminalPool,
        hooks: WindowHooks,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        self.project = project
        self.hooks = hooks
        self.pool = pool
        rail = ModeRail(project: project)
        sidebar = SidebarView(project: project, hooks: hooks, onNewWorkspaceWithOptions: onNewWorkspaceWithOptions)
        workspaces = WorkspacesArea(project: project, pool: pool, hooks: hooks)
        statusBar = StatusBarView(project: project, machines: hooks.machines)
        super.init(frame: .zero)
        addSubview(workspaces)
        addSubview(sidebar)
        addSubview(rail)
        addSubview(statusBar)
        addSubview(logEdge)
        addSubview(sidebarEdge)
        sidebarEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartWidth = sidebar.frame.width
        }
        sidebarEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            let width = PanelLimits.sidebarWidth(Double(dragStartWidth + offset), totalWidth: panelsWidth)
            wantedSidebarWidth = Double(width)
            needsLayout = true
        }
        // Other windows and the saved state follow once, when the drag ends.
        sidebarEdge.onEnd = { [weak self] in
            guard let self else { return }
            project.app?.resizeSidebar(to: wantedSidebarWidth)
        }
        sidebarEdge.onReset = { [weak project] in project?.app?.resizeSidebar(to: nil) }
        logEdge.isHidden = true
        logEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartLogHeight = gitLog?.frame.height ?? 0
        }
        logEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            let height = PanelLimits.gitLogHeight(Double(dragStartLogHeight + offset), areaHeight: workHeight)
            wantedLogHeight = Double(height)
            needsLayout = true
        }
        logEdge.onEnd = { [weak self] in
            guard let self else { return }
            project.app?.resizeGitLog(to: wantedLogHeight)
        }
        logEdge.onReset = { [weak project] in project?.app?.resizeGitLog(to: nil) }
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`, which also moves focus: the repository state is read again after every
        // git change, and focus must stay in the log's filter or the editor meanwhile.
        logLoop = ObservationLoop { [weak self] in self?.updateGitLog() }
        inboxLoop = ObservationLoop { [weak self] in self?.updateInbox() }
        // Apart from `render` too: the sizes change alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedSidebarWidth = project.app?.sidebarWidth
            wantedLogHeight = project.app?.gitLogHeight
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The Workspaces area, for menu commands on tabs and panes.
    package var workspacesArea: WorkspacesArea { workspaces }

    /// Gives the keyboard to the active tab's terminal when the project is in the Workspaces mode.
    package func focusWorkspaces() {
        if project.mode == .workspaces, !project.isInboxOpen { workspaces.focusActiveTab() }
    }

    /// Width right of the rail, which the side panel and the work area share.
    private var panelsWidth: CGFloat {
        bounds.width - DesignTokens.Size.rail
    }

    /// Height of the work area and the Git log together: everything above the status bar.
    private var workHeight: CGFloat {
        bounds.height - Metrics.statusBarHeight
    }

    private func render() {
        let mode = project.mode
        isPanelShown = mode.hasPanel && !project.isSidebarHidden
        if mode != .workspaces, provided[mode] == nil {
            let provider = hooks.provider(for: mode)
            let view =
                provider?.makeWorkArea(for: project)
                ?? EmptyStateView(title: Self.title(of: mode), message: "Not available yet.")
            addSubview(view, positioned: .below, relativeTo: sidebar)
            provided[mode] = view
            if let bar = provider?.makeStatusBar(for: project) {
                addSubview(bar, positioned: .below, relativeTo: logEdge)
                providedBars[mode] = bar
            }
        }
        hideCovered()
        for (key, bar) in providedBars { bar.isHidden = key != mode }
        statusBar.isHidden = providedBars[mode] != nil
        if mode == .workspaces, !project.isInboxOpen { workspaces.focusActiveTab() }
        needsLayout = true
    }

    private static func title(of mode: WorkMode) -> String {
        switch mode {
        case .workspaces: "Workspaces"
        case .sessions: "Sessions"
        case .review: "Review"
        case .files: "Files"
        case .backlog: "Backlog"
        }
    }

    private func updateInbox() {
        let open = project.isInboxOpen
        if open, inbox == nil {
            guard let app = project.app else { return }
            let screen = InboxScreen(store: app, project: project, pool: pool, hooks: hooks)
            // Over the side panel, the work area and the Git log, and over the status bar of whatever mode.
            addSubview(screen, positioned: .above, relativeTo: logEdge)
            addSubview(screen.statusBar, positioned: .above, relativeTo: screen)
            inbox = screen
            screen.frame = inboxFrame
            hideCovered()
            screen.takeKeyboard()
        } else if !open, let inbox {
            inbox.statusBar.removeFromSuperview()
            inbox.removeFromSuperview()
            self.inbox = nil
            hideCovered()
            // The window would be left with no first responder, and the mode's keys with nowhere to go. A project
            // left for another under the Inbox gives up the screen only; the keyboard is the next one's.
            if project.app?.window(of: project)?.selectedProject === project {
                if project.mode == .workspaces { workspaces.focusActiveTab() } else { window?.makeFirstResponder(self) }
            }
        }
        needsLayout = true
    }

    /// Everything right of the rail, above the status bar.
    private var inboxFrame: NSRect {
        NSRect(x: DesignTokens.Size.rail, y: 0, width: panelsWidth, height: workHeight)
    }

    private func updateGitLog() {
        let open = project.isGitLogOpen && project.repository.hasRepositories
        if open, gitLog == nil {
            let slot = GitLogSlot(body: hooks.gitLogPanel?(project)) { [weak project] in project?.toggleGitLog() }
            addSubview(slot, positioned: .below, relativeTo: sidebar)
            gitLog = slot
        } else if !open, let gitLog {
            gitLog.removeFromSuperview()
            self.gitLog = nil
        }
        gitLog?.hideTip = Keymap.tip("Hide", command: "gitlog", in: project.app?.settings.keymap ?? [:])
        hideCovered()
        needsLayout = true
    }

    /// Shows the side panel, the work area of the mode and the Git log; what the Inbox covers stays hidden while it is
    /// open.
    ///
    /// Otherwise the cursor rects of the covered views, such as a terminal's I-beam, stay live under the Inbox, and
    /// WebKit sets no hand over the links of its text.
    private func hideCovered() {
        let mode = project.mode
        let isCovered = inbox != nil
        sidebar.isHidden = !isPanelShown || isCovered
        sidebarEdge.isHidden = !isPanelShown || isCovered
        workspaces.isHidden = mode != .workspaces || isCovered
        for (key, view) in provided { view.isHidden = key != mode || isCovered }
        gitLog?.isHidden = isCovered
        logEdge.isHidden = gitLog == nil || isCovered
    }

    override package func layout() {
        super.layout()
        let barHeight = Metrics.statusBarHeight
        statusBar.frame = NSRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        for bar in providedBars.values { bar.frame = statusBar.frame }
        let height = workHeight
        let railWidth = DesignTokens.Size.rail
        rail.frame = NSRect(x: 0, y: 0, width: railWidth, height: height)
        let width = PanelLimits.sidebarWidth(wantedSidebarWidth, totalWidth: panelsWidth)
        sidebar.frame = NSRect(x: railWidth, y: 0, width: width, height: height)
        let thickness = Metrics.resizeHandleThickness
        sidebarEdge.frame = NSRect(x: railWidth + width - (thickness + 1) / 2, y: 0, width: thickness, height: height)
        let areaX = railWidth + (isPanelShown ? width : 0)
        let areaWidth = bounds.width - areaX
        let logHeight: CGFloat = gitLog == nil ? 0 : PanelLimits.gitLogHeight(wantedLogHeight, areaHeight: height)
        gitLog?.frame = NSRect(x: areaX, y: height - logHeight, width: areaWidth, height: logHeight)
        // Centred on the panel's top divider, its first point.
        logEdge.frame = NSRect(
            x: areaX,
            y: height - logHeight - (thickness - 1) / 2,
            width: areaWidth,
            height: thickness
        )
        let area = NSRect(x: areaX, y: 0, width: areaWidth, height: max(0, height - logHeight))
        workspaces.frame = area
        for view in provided.values { view.frame = area }
        inbox?.frame = inboxFrame
        inbox?.statusBar.frame = statusBar.frame
    }
}
