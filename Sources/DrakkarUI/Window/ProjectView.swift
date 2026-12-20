import AppKit
import DrakkarCore
import DrakkarState

/// Everything of one project below the title bar: mode rail, side panel of the current mode, its work
/// area with the Git log under it, in Workspaces and Review the right rail with the Files or Ask panel, status bar.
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
    /// Status bars the Sessions mode draws instead of the project's.
    private var providedBars: [WorkMode: NSView] = [:]
    /// The editor's status bar while a file tab is in front, made with the first one.
    private var filesBar: NSView?
    private let panelRail: PanelRail
    /// The Files panel right of the Workspaces work area, made the first time it shows.
    private var filesPanel: FilesPanelView?
    /// The Ask panel in the same slot, in Workspaces and Review, made the first time it shows.
    private var askPanel: AskPanelView?
    /// The left edge of the panel in the right slot, Files or Ask.
    private let rightEdge = DividerHandle(.horizontal)
    /// Width of the right slot's panel when the current drag of its edge began.
    private var dragStartRightWidth: CGFloat = 0
    /// Width the user dragged the Files panel to, `nil` for the default; the layout keeps it in limits.
    private var wantedFilesWidth: Double?
    /// Width the user dragged the Ask panel to, `nil` for the default; the layout keeps it in limits.
    private var wantedAskWidth: Double?
    /// The right rail is on screen: Workspaces and Review, unless the Inbox covers them.
    private var isPanelRailShown = false
    /// The Files panel is on screen.
    private var isFilesPanelShown = false
    /// The Ask panel is on screen.
    private var isAskPanelShown = false
    /// The mode the Ask panel last came on screen in, `nil` while it is off: it makes room once each time.
    private var askRoomMode: WorkMode?
    /// The project's last request for the keyboard in the Ask panel's field that was carried out.
    private var askFieldRequest: Int
    /// The view the keyboard left for the Ask panel's field: Esc there gives it back.
    private weak var codeResponder: NSView?
    /// The conversations the Ask panel showed last, told when it no longer does.
    private weak var shownAsk: AskStore?
    private var askLoop: ObservationLoop?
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
    /// The app, whose Inbox the view shows over the project.
    private weak let app: AppStore?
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
    /// What the work area showed when ``render()`` last gave the keyboard to the active tab.
    private var focusedWork: ShownWork?

    /// Creates the view; `copyGroups` is the window's, shared by the views of its places, `onNewWorkspaceWithOptions`
    /// opens the New workspace form.
    package init(
        project: ProjectStore,
        app: AppStore?,
        pool: TerminalPool,
        hooks: WindowHooks,
        copyGroups: CopyGroupStates,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        self.project = project
        self.app = app
        self.hooks = hooks
        self.pool = pool
        rail = ModeRail(project: project)
        sidebar = SidebarView(
            project: project,
            hooks: hooks,
            copyGroups: copyGroups,
            onNewWorkspaceWithOptions: onNewWorkspaceWithOptions
        )
        workspaces = WorkspacesArea(project: project, pool: pool, hooks: hooks)
        statusBar = StatusBarView(project: project)
        panelRail = PanelRail(project: project)
        askFieldRequest = project.viewState.askFieldRequests
        super.init(frame: .zero)
        addSubview(workspaces)
        addSubview(sidebar)
        addSubview(rail)
        addSubview(panelRail)
        addSubview(rightEdge)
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
            project.windowApp?.panelsApp.resizeSidebar(to: wantedSidebarWidth)
        }
        sidebarEdge.onReset = { [weak project] in project?.windowApp?.panelsApp.resizeSidebar(to: nil) }
        wireRightEdge()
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
            project.windowApp?.panelsApp.resizeGitLog(to: wantedLogHeight)
        }
        logEdge.onReset = { [weak project] in project?.windowApp?.panelsApp.resizeGitLog(to: nil) }
        loop = ObservationLoop { [weak self] in self?.render() }
        // Apart from `render`, which also moves focus: the repository state is read again after every
        // git change, and focus must stay in the log's filter or the editor meanwhile.
        logLoop = ObservationLoop { [weak self] in self?.updateGitLog() }
        inboxLoop = ObservationLoop { [weak self] in self?.updateInbox() }
        askLoop = ObservationLoop { [weak self] in self?.updateAsk() }
        // Apart from `render` too: the sizes change alone, when a drag in any window ends.
        sizeLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            wantedSidebarWidth = project.windowApp?.panelsApp.sidebarWidth
            wantedFilesWidth = project.windowApp?.panelsApp.filesPanelWidth
            wantedAskWidth = project.windowApp?.panelsApp.askPanelWidth
            wantedLogHeight = project.windowApp?.panelsApp.gitLogHeight
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Lets the left edge of the right slot's panel be dragged, as the side panel's right one; each panel keeps its
    /// own width, and other windows follow at the end.
    private func wireRightEdge() {
        rightEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartRightWidth = (isAskPanelShown ? askPanel?.frame.width : filesPanel?.frame.width) ?? 0
        }
        rightEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            // The edge is the panel's left one: dragged left, the panel grows.
            let wanted = Double(dragStartRightWidth - offset)
            if isAskPanelShown {
                wantedAskWidth = Double(
                    PanelLimits.askPanelWidth(wanted, totalWidth: rightRoomWidth, workArea: askWorkAreaMinWidth)
                )
            } else {
                wantedFilesWidth = Double(PanelLimits.sidebarWidth(wanted, totalWidth: rightRoomWidth))
            }
            needsLayout = true
        }
        rightEdge.onEnd = { [weak self] in
            guard let self else { return }
            if isAskPanelShown {
                project.windowApp?.panelsApp.resizeAskPanel(to: wantedAskWidth)
            } else {
                project.windowApp?.panelsApp.resizeFilesPanel(to: wantedFilesWidth)
            }
        }
        rightEdge.onReset = { [weak self] in
            guard let self else { return }
            if isAskPanelShown {
                project.windowApp?.panelsApp.resizeAskPanel(to: nil)
            } else {
                project.windowApp?.panelsApp.resizeFilesPanel(to: nil)
            }
        }
    }

    /// The Workspaces area, for menu commands on tabs and panes.
    package var workspacesArea: WorkspacesArea { workspaces }

    /// Gives the keyboard to the active tab's terminal when the project is in the Workspaces mode.
    package func focusWorkspaces() {
        if project.viewState.mode == .workspaces, !project.viewState.isInboxOpen { workspaces.focusActiveTab() }
    }

    /// Width between the rails, which the side panels and the work area share.
    private var panelsWidth: CGFloat {
        bounds.width - DesignTokens.Size.rail - (isPanelRailShown ? DesignTokens.Size.rail : 0)
    }

    /// Width the right slot's panel and the work area share: right of the side panel.
    private var rightRoomWidth: CGFloat {
        panelsWidth - (isPanelShown ? PanelLimits.sidebarWidth(wantedSidebarWidth, totalWidth: panelsWidth) : 0)
    }

    /// Width the Ask panel leaves the work area: Review's header needs more than a terminal.
    private var askWorkAreaMinWidth: CGFloat {
        project.viewState.mode == .review ? Metrics.reviewWorkAreaMinWidth : Metrics.workAreaMinWidth
    }

    /// Hides the side panel when the Ask panel comes on screen, in a mode, and does not fit beside it with the work
    /// area; closing Ask shows it again.
    private func makeRoomForAsk() {
        let mode = project.viewState.mode
        let isOnScreen =
            (mode == .workspaces || mode == .review) && project.viewState.isAskPanelShown
            && !project.viewState.isInboxOpen
        guard isOnScreen else {
            askRoomMode = nil
            return
        }
        guard askRoomMode != mode, bounds.width > 0 else { return }
        askRoomMode = mode
        guard mode.hasPanel, !project.viewState.isSidebarHidden else { return }
        let panels = bounds.width - DesignTokens.Size.rail * 2
        let sidebar = PanelLimits.sidebarWidth(wantedSidebarWidth, totalWidth: panels)
        if PanelLimits.askHidesSidebar(panelsWidth: panels, sidebarWidth: sidebar, workArea: askWorkAreaMinWidth) {
            project.viewState.hideSidebarForAsk()
        }
    }

    /// Height of the work area and the Git log together: everything above the status bar.
    private var workHeight: CGFloat {
        bounds.height - Metrics.statusBarHeight
    }

    private func render() {
        makeRoomForAsk()
        let mode = project.viewState.mode
        isPanelShown = mode.hasPanel && !project.viewState.isSidebarHidden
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
        let isCovered = project.viewState.isInboxOpen
        isPanelRailShown = (mode == .workspaces || mode == .review) && !isCovered
        isFilesPanelShown = mode == .workspaces && project.viewState.isFilesPanelShown && !isCovered
        isAskPanelShown = isPanelRailShown && project.viewState.isAskPanelShown
        if isFilesPanelShown, filesPanel == nil, let content = hooks.files?.makeSidebar(for: project) {
            let panel = FilesPanelView(content: content)
            addSubview(panel, positioned: .below, relativeTo: panelRail)
            filesPanel = panel
        }
        if isAskPanelShown, askPanel == nil {
            let panel = AskPanelView(project: project)
            panel.files = { [weak self] place in self?.hooks.files?.store(for: place) }
            panel.onOpen = { [weak self] reference, copy in self?.openAskReference(reference, in: copy) }
            panel.onEscape = { [weak self] in self?.focusCode() }
            addSubview(panel, positioned: .below, relativeTo: panelRail)
            askPanel = panel
        }
        let showsFile = mode == .workspaces && project.activeTab?.isFile == true
        if showsFile, filesBar == nil, let bar = hooks.files?.makeStatusBar(for: project) {
            addSubview(bar, positioned: .below, relativeTo: logEdge)
            filesBar = bar
        }
        hideCovered()
        for (key, bar) in providedBars { bar.isHidden = key != mode }
        filesBar?.isHidden = !showsFile
        statusBar.isHidden = providedBars[mode] != nil || showsFile
        // `render` runs again on every change to the tabs; only a change of what is shown takes the keyboard back
        // from the Git log or the side panel.
        let shown = ShownWork(
            mode: mode,
            tab: project.activeTabID,
            pane: project.activeTab?.focusedPaneID,
            showsFile: showsFile,
            isCovered: isCovered,
            isPanelShown: isPanelShown,
            isFilesPanelShown: isFilesPanelShown
        )
        if mode == .workspaces, !isCovered, shown != focusedWork { workspaces.focusActiveTab() }
        focusedWork = shown
        needsLayout = true
    }

    private static func title(of mode: WorkMode) -> String {
        switch mode {
        case .workspaces: "Workspaces"
        case .sessions: "Sessions"
        case .review: "Review"
        case .backlog: "Backlog"
        }
    }

    private func updateInbox() {
        let open = project.viewState.isInboxOpen
        if open, inbox == nil {
            guard let app else { return }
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
            if project.windowApp?.windowsApp.window(of: project)?.selectedProject === project {
                if project.viewState.mode == .workspaces {
                    workspaces.focusActiveTab()
                } else {
                    window?.makeFirstResponder(self)
                }
            }
        }
        needsLayout = true
    }

    /// Everything right of the mode rail, above the status bar: the right rail and the Files panel too.
    private var inboxFrame: NSRect {
        NSRect(x: DesignTokens.Size.rail, y: 0, width: bounds.width - DesignTokens.Size.rail, height: workHeight)
    }

    /// Opens a place in code an Ask conversation links: in Review, the line in the diff of a file it lists as
    /// changed; else the file at its line in a tab of the copy.
    private func openAskReference(_ reference: FileReference, in copy: URL) {
        if project.viewState.mode == .review, let review = provided[.review] as? ReviewView,
            review.showLine(reference.line, of: reference.path, in: copy)
        {
            return
        }
        guard let files = hooks.files else { return }
        let place = project.shownStore
        Task { _ = await files.open(reference, in: place, inFirstOf: [copy]) }
    }

    /// Tells the conversations of the place shown which copy the Ask panel is about, and those shown before that it
    /// no longer shows them; gives the panel's field the keyboard when asked.
    private func updateAsk() {
        let isShown =
            (project.viewState.mode == .workspaces || project.viewState.mode == .review)
            && project.viewState.isAskPanelShown
            && !project.viewState.isInboxOpen
        let ask = isShown ? project.shownStore.ask : nil
        if let shownAsk, shownAsk !== ask { shownAsk.show(nil) }
        shownAsk = ask
        ask?.show(ask?.copy)
        let request = project.viewState.askFieldRequests
        if request != askFieldRequest {
            askFieldRequest = request
            // Out of this pass: the menu that asked closes first, and what the render reads is not this loop's.
            Task { [weak self] in self?.focusAskField() }
        }
    }

    /// ⇧⌘A: from the code, the Ask panel's field, with the code selected or else the file shown; from the field, the
    /// panel closes and the keyboard goes back to the code.
    package func askFromKeyboard() {
        if isAskPanelShown, askPanel?.inputHasKeyboard == true {
            project.viewState.isAskPanelShown = false
            focusCode()
            return
        }
        let place = project.shownStore
        if let file = askFile(), place.ask.liveCode(in: file.copy) == nil {
            place.askInPanel(about: file.code, in: file.copy)
        } else {
            place.askInPanel()
        }
    }

    /// The file shown in front, for Ask about file: the diff's in Review, the file tab's in Workspaces.
    private func askFile() -> (code: AskCode, copy: URL)? {
        guard !project.viewState.isInboxOpen else { return nil }
        switch project.viewState.mode {
        case .review:
            return (provided[.review] as? ReviewView)?.askFile
        case .workspaces:
            let place = project.shownStore
            guard place.activeTab?.isFile == true, let document = place.files?.active else { return nil }
            return (AskCode(path: document.path), document.copy)
        case .sessions, .backlog:
            return nil
        }
    }

    /// Gives the Ask panel's field the keyboard, the panel laid out first; the code that had it is kept for Esc.
    private func focusAskField() {
        loop?.renderNow()
        guard isAskPanelShown, let askPanel else { return }
        layoutSubtreeIfNeeded()
        if let responder = window?.firstResponder as? NSView, !responder.isDescendant(of: askPanel) {
            codeResponder = responder
        }
        askPanel.focusInput()
    }

    /// Gives the keyboard back to the code: the view the Ask panel's field took it from, else the diff in Review or
    /// the tab in front.
    private func focusCode() {
        if let view = codeResponder, view.window === window, !view.isHiddenOrHasHiddenAncestor,
            window?.makeFirstResponder(view) == true
        {
            return
        }
        if project.viewState.mode == .review, let review = provided[.review] as? ReviewView {
            review.focusDiff()
        } else if project.viewState.mode == .workspaces {
            workspaces.focusActiveTab()
        }
    }

    private func updateGitLog() {
        let open = project.viewState.isGitLogOpen && project.repository.hasRepositories
        if open, gitLog == nil {
            let slot = GitLogSlot(body: hooks.git?.gitLogPanel(for: project)) { [weak project] in
                project?.viewState.toggleGitLog()
            }
            addSubview(slot, positioned: .below, relativeTo: sidebar)
            gitLog = slot
        } else if !open, let gitLog {
            gitLog.removeFromSuperview()
            self.gitLog = nil
        }
        gitLog?.hideTip = Keymap.tip("Hide", command: "gitlog", in: project.windowApp?.settings.keymap ?? [:])
        hideCovered()
        needsLayout = true
    }

    /// Shows the side panel, the work area of the mode and the Git log; what the Inbox covers stays hidden while it is
    /// open.
    ///
    /// Otherwise the cursor rects of the covered views, such as a terminal's I-beam, stay live under the Inbox, and
    /// WebKit sets no hand over the links of its text.
    private func hideCovered() {
        let mode = project.viewState.mode
        let isCovered = inbox != nil
        sidebar.isHidden = !isPanelShown || isCovered
        sidebarEdge.isHidden = !isPanelShown || isCovered
        workspaces.isHidden = mode != .workspaces || isCovered
        for (key, view) in provided { view.isHidden = key != mode || isCovered }
        panelRail.isHidden = !isPanelRailShown
        filesPanel?.isHidden = !isFilesPanelShown
        askPanel?.isHidden = !isAskPanelShown
        rightEdge.isHidden = !isFilesPanelShown && !isAskPanelShown
        gitLog?.isHidden = isCovered
        logEdge.isHidden = gitLog == nil || isCovered
    }

    override package func layout() {
        super.layout()
        let barHeight = Metrics.statusBarHeight
        statusBar.frame = NSRect(x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight)
        for bar in providedBars.values { bar.frame = statusBar.frame }
        filesBar?.frame = statusBar.frame
        let height = workHeight
        let railWidth = DesignTokens.Size.rail
        rail.frame = NSRect(x: 0, y: 0, width: railWidth, height: height)
        let width = PanelLimits.sidebarWidth(wantedSidebarWidth, totalWidth: panelsWidth)
        sidebar.frame = NSRect(x: railWidth, y: 0, width: width, height: height)
        let thickness = Metrics.resizeHandleThickness
        sidebarEdge.frame = NSRect(x: railWidth + width - (thickness + 1) / 2, y: 0, width: thickness, height: height)
        panelRail.frame = NSRect(x: bounds.width - railWidth, y: 0, width: railWidth, height: height)
        let areaX = railWidth + (isPanelShown ? width : 0)
        var areaRight = bounds.width - (isPanelRailShown ? railWidth : 0)
        if isFilesPanelShown, let filesPanel {
            let filesWidth = PanelLimits.sidebarWidth(wantedFilesWidth, totalWidth: areaRight - areaX)
            areaRight -= filesWidth
            filesPanel.frame = NSRect(x: areaRight, y: 0, width: filesWidth, height: height)
            rightEdge.frame = NSRect(x: areaRight - (thickness - 1) / 2, y: 0, width: thickness, height: height)
        } else if isAskPanelShown, let askPanel {
            let askWidth = PanelLimits.askPanelWidth(
                wantedAskWidth,
                totalWidth: areaRight - areaX,
                workArea: askWorkAreaMinWidth
            )
            areaRight -= askWidth
            askPanel.frame = NSRect(x: areaRight, y: 0, width: askWidth, height: height)
            rightEdge.frame = NSRect(x: areaRight - (thickness - 1) / 2, y: 0, width: thickness, height: height)
        }
        let areaWidth = max(0, areaRight - areaX)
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

/// The Files panel at the right of the Workspaces work area, left of the right rail: the Files tree, its divider on
/// the left.
private final class FilesPanelView: Surface {
    private let content: NSView

    init(content: NSView) {
        self.content = content
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.left]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        // Its header on the tab strip's line, as the side panel's first row; the tree's scroller reaches the window's
        // edge.
        let top = Metrics.panelContentTop
        let height = max(0, bounds.height - top - Metrics.sidebarPadding)
        content.frame = NSRect(x: 1, y: top, width: bounds.width - 1, height: height)
    }
}

/// What a project's work area shows, as far as where the keyboard goes.
private struct ShownWork: Equatable {
    let mode: WorkMode
    let tab: UUID?
    let pane: UUID?
    let showsFile: Bool
    let isCovered: Bool
    let isPanelShown: Bool
    let isFilesPanelShown: Bool
}
