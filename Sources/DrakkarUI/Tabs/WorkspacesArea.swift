import AppKit
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// The Workspaces work area: the tab strip and the active tab's panes, or the editor of a file tab.
///
/// Every tab of the project keeps its view in the window, hidden when not shown, so its terminals
/// keep running and keep their size: tabs in the background, and tabs not opened since launch.
package final class WorkspacesArea: FlippedView {
    private(set) weak var project: ProjectStore?
    let pool: TerminalPool
    private let hooks: WindowHooks
    private let strip: TabStripView
    private let content = FlippedView()
    private var tabViews: [UUID: TabContentView] = [:]
    /// The editor every file tab shows its file in, made with the first one.
    private var fileArea: NSView?
    private var empty: EmptyStateView?
    /// The message of ``empty``: it names New tab's shortcut, which Settings › Keymap may change.
    private var emptyMessage = ""
    /// The agents ``empty`` offers.
    private var emptyAgents: [AgentKind] = []
    private var loop: ObservationLoop?
    private var shownTabID: UUID?
    /// Lights the drop zones of the shown panes while a pane header is dragged.
    let dropOverlay = PaneDropOverlay(frame: .zero)

    /// Creates the area for `project`.
    package init(project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.project = project
        self.pool = pool
        self.hooks = hooks
        strip = TabStripView(project: project, pool: pool, hooks: hooks)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        addSubview(strip)
        addSubview(content)
        addSubview(dropOverlay)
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
        if project?.activeTab?.isFile == true {
            (fileArea as? FilesWorkArea)?.takeKeyboard()
            return
        }
        tabViews[id]?.focus()
    }

    /// Moves keyboard focus to the next (`1`) or previous (`-1`) pane of the active tab.
    package func moveFocus(by offset: Int) {
        guard let id = project?.activeTabID else { return }
        tabViews[id]?.moveFocus(by: offset)
    }

    /// Moves keyboard focus to the pane next to the focused one on `side`, when a terminal pane has focus.
    package func focusNeighbour(on side: PaneSide) {
        guard hasTerminalFocus, let id = project?.activeTabID else { return }
        tabViews[id]?.focusNeighbour(on: side)
    }

    /// Swaps the focused pane with its neighbour on `side`, when a terminal pane has focus.
    package func swapNeighbour(on side: PaneSide) {
        guard hasTerminalFocus, let id = project?.activeTabID else { return }
        tabViews[id]?.swapNeighbour(on: side)
    }

    /// The panes of the tab shown now.
    var shownTabView: TabContentView? {
        project?.activeTabID.flatMap { tabViews[$0] }
    }

    /// The view of a pane in the tab it is in now, once built.
    func paneView(of pane: PaneModel) -> PaneView? {
        guard let tab = project?.tab(of: pane) else { return nil }
        return tabViews[tab.id]?.existingPaneView(pane.id)
    }

    /// Whether a terminal of this area has keyboard focus, not a text field or the editor.
    package var hasTerminalFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder is TerminalView && responder.isDescendant(of: self)
    }

    private func render() {
        guard let project else { return }
        let tabs = project.tabs
        let alive = Set(tabs.map(\.id))
        for (id, view) in tabViews where !alive.contains(id) {
            view.removeFromSuperview()
            tabViews[id] = nil
        }
        if fileArea == nil, tabs.contains(where: \.isFile), let view = hooks.files?.makeWorkArea(for: project) {
            view.frame = content.bounds
            content.addSubview(view)
            fileArea = view
        }
        for tab in tabs where tabViews[tab.id] == nil && !tab.isFile {
            let view = TabContentView(tab: tab, project: project, pool: pool, hooks: hooks)
            view.paneDelegate = self
            view.frame = content.bounds
            view.isHidden = true
            content.addSubview(view)
            tabViews[tab.id] = view
        }
        let active = project.activeTabID
        for (id, view) in tabViews { view.isHidden = id != active }
        let showsFile = project.activeTab?.isFile == true
        fileArea?.isHidden = !showsFile
        if active != shownTabID {
            shownTabID = active
            if active != nil, active == project.viewState.tabWithoutKeyboard {
                // Opened from a list: the arrows go on there.
            } else if let active, let view = tabViews[active] {
                DispatchQueue.main.async { [weak view] in view?.focus() }
            } else if showsFile, let area = fileArea as? FilesWorkArea {
                DispatchQueue.main.async { [weak area] in area?.takeKeyboard() }
            }
        }
        updateEmptyState(project, hasTab: active != nil)
        needsLayout = true
    }

    private func updateEmptyState(_ project: ProjectStore, hasTab: Bool) {
        if hasTab {
            empty?.removeFromSuperview()
            empty = nil
            return
        }
        let newTab = Keymap.keys(ofCommand: "newTab", in: project.windowApp?.settings.keymap ?? [:]).map { " or \($0)" }
        let message = "Open a tab with +\(newTab ?? ""), or click a workspace in the sidebar."
        let agents = project.agentChoices
        guard empty == nil || message != emptyMessage || agents != emptyAgents else { return }
        empty?.removeFromSuperview()
        emptyMessage = message
        emptyAgents = agents
        let shell = ChromeButton("New shell tab", style: .secondary) { [weak project] in
            project?.tabState.newTab(.shell)
        }
        let main = project.mainAgent
        let agent = FooterSplitButton.newAgentTab(main, others: agents.filter { $0 != main }) { [weak project] kind in
            project?.tabState.newTab(kind)
        }
        // The empty state shows right after a project opens, under the pointer that opened it.
        [shell, agent.main, agent.more].forEach { $0.ignoresRepeatClicks = true }
        let view = EmptyStateView(
            icon: .terminal,
            title: "No tab open",
            message: message,
            actions: [shell, agent]
        )
        content.addSubview(view)
        empty = view
    }

    override package func layout() {
        super.layout()
        strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.tabStripHeight)
        content.frame = NSRect(
            x: 0,
            y: Metrics.tabStripHeight,
            width: bounds.width,
            height: max(0, bounds.height - Metrics.tabStripHeight)
        )
        for view in tabViews.values { view.frame = content.bounds }
        fileArea?.frame = content.bounds
        empty?.frame = content.bounds
        dropOverlay.frame = content.frame
    }
}
