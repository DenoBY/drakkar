import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the title bar, the same in every window.
private enum TitleBarMetrics {
    /// A traffic light circle; the window buttons are centred on it.
    static let trafficLight: CGFloat = 12
    /// "+" and the branch widget.
    static let button: CGFloat = DesignTokens.Space.s28
    /// The branch widget at its widest: a longer name is cut in the middle.
    static let branchMaxWidth = Scale.length(360)
    static let openIcon: CGFloat = 14
    static let openGap: CGFloat = DesignTokens.Space.s8
    /// Project tabs: smallest width, gap opened where a tab drops.
    static let tabMinWidth = Scale.length(160)
    static let dropGap: CGFloat = DesignTokens.Space.s24
    /// After "+" of project tabs that scroll.
    static let overflowTrailing: CGFloat = DesignTokens.Space.s4
    /// The × of a project tab, the same as on the editor's file tabs: a 20-point button
    /// with a 12-point icon, 6 after the name, 8 from the right edge.
    static let closeButton: CGFloat = 20
    static let closeIcon: CGFloat = 12
    static let closeGap: CGFloat = DesignTokens.Space.s6
    static let closeRightPadding: CGFloat = DesignTokens.Space.s8
    /// A window made from a dropped tab: its size when there is no window to copy, and where the
    /// tab sits under the mouse.
    static let detachedSize = NSSize(width: 1200, height: 800)
    static let detachedOffsetX: CGFloat = 120
    static let detachedOffsetY: CGFloat = 20
    /// Branch widget icons.
    static let branchIcon: CGFloat = 14
    static let chevron: CGFloat = 10
    /// Indent of nested rows in the branch menu.
    static let menuIndent: CGFloat = DesignTokens.Space.s16
    /// The branch menu of one project of a folder of several, beside the folder's menu.
    static let projectMenuWidth = Scale.length(300)
    /// Branches under Recent in the branch menu.
    static let recentBranches = 3
    /// The bell: a 16-point icon on a square button centred over the right rail; 4 after the branch, 12 between
    /// the tabs and what is right of them.
    static let bellIcon: CGFloat = 16
    static let bellGap = DesignTokens.Space.s4
    static let trailingGap = DesignTokens.Space.s12
}

/// The window's title bar: traffic lights, project tabs, "+", the branch widget and the bell of the
/// notifications.
///
/// A project tab dragged along the bar moves to a new place, as a tab of the project's strip does; pulled off the
/// bar it goes into another window's title bar, or out of every window into a new one.
package final class TitleBarView: Surface {
    /// The accessibility identifier of the branch widget, for UI automation.
    package static let branchIdentifier = "titleBar.branch"
    /// The accessibility identifier of the bell, for UI automation.
    package static let bellIdentifier = "titleBar.notifications"
    private let model: WindowModel
    private let store: AppStore
    private let hooks: WindowHooks
    private let projectList: WelcomeStore?
    private var tabs: [ProjectTabButton] = []
    /// The project tabs, scrolled sideways when they do not fit.
    private let scroller = TabScroller()
    private let overflowLine = Surface(background: Theme.Color.borderDivider)
    private let overflowButton = TabOverflowButton()
    private var reveal = RevealTrigger<ObjectIdentifier>()
    private let openButton = ChromeButton(icon: .plus, style: .toolbar)
    private let branchButton = BranchButton()
    /// The history of notices: orange while something went missed, red while a problem is unsolved.
    private let bellButton = ChromeButton(icon: .bell, style: .toolbar)
    private var bellLoop: ObservationLoop?
    /// The history popover while it is open.
    private weak var history: NoticeHistoryMenu?
    /// Names the problems and makes the history's rows when the window has no stack of notices.
    private lazy var ownPresenter = NoticePresenter(store: store, hooks: hooks, window: window)
    private var dropIndex: Int?
    private var tabDrag: TabDrag<ProjectStore>?
    private var landing: TabLanding<ProjectStore>?
    private var loop: ObservationLoop?
    /// True from a press on "+" until the project picker closes.
    private var pickerShown = false
    /// The menu of the picker's rows; it outlives the picker while a dialog it opened shows.
    private var pickerRows: ProjectRowMenu?
    /// Opens a folder as a new project tab.
    var onOpenFolder: (() -> Void)?

    static let projectTabType = NSPasteboard.PasteboardType("dev.drakkar.project-tab")

    /// Creates the title bar of `window`.
    ///
    /// - Parameters:
    ///   - window: The window whose project tabs it shows.
    ///   - store: The app state.
    ///   - hooks: Actions other parts of the app provide.
    ///   - projectList: The Welcome list the project picker under "+" shows; without it "+" opens
    ///     the folder panel.
    package init(window: WindowModel, store: AppStore, hooks: WindowHooks, projectList: WelcomeStore? = nil) {
        self.model = window
        self.store = store
        self.hooks = hooks
        self.projectList = projectList
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.bottom]
        openButton.iconSize = TitleBarMetrics.openIcon
        openButton.onPress = { [weak self] in self?.showProjectPicker() }
        branchButton.onPress = { [weak self] in self?.showBranchMenu() }
        bellButton.iconSize = TitleBarMetrics.bellIcon
        bellButton.setAccessibilityLabel("Notifications")
        bellButton.setAccessibilityIdentifier(Self.bellIdentifier)
        bellButton.onPress = { [weak self] in self?.toggleNotifications() }
        overflowButton.onPress = { [weak self] in self?.showAllProjectsMenu() }
        scroller.onScroll = { [weak self] in self?.needsLayout = true }
        [scroller, overflowLine, overflowButton, openButton, branchButton, bellButton].forEach(addSubview)
        registerForDraggedTypes([Self.projectTabType])
        loop = ObservationLoop { [weak self] in self?.render() }
        bellLoop = ObservationLoop { [weak self] in self?.renderBell() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let selected = model.selectedProject
        tabs.forEach { $0.removeFromSuperview() }
        tabs = model.projects.map { project in
            let tab = ProjectTabButton(project: project, isSelected: project === selected)
            tab.onSelect = { [weak self, weak project] in
                guard let self, let project else { return }
                self.store.select(project, keepsInbox: true)
            }
            tab.onPress = { [weak self, weak project] event in
                guard let self, let project else { return }
                self.trackPress(on: project, from: event)
            }
            tab.onDetach = { [weak self, weak project] screenPoint in
                guard let self, let project else { return }
                self.detach(project, at: screenPoint)
            }
            tab.onClose = { [weak self, weak project] in
                guard let self, let project else { return }
                self.close(project)
            }
            scroller.addSubview(tab)
            return tab
        }
        if let raised = tabDrag?.tab ?? landing?.tab, let tab = tabs.first(where: { $0.project === raised }) {
            // Above the others it slides over; the tabs are made again on every change.
            scroller.addSubview(tab)
        }
        let keymap = store.settings.keymap
        openButton.toolTip = Keymap.tip("Open a project", command: "openProject", in: keymap)
        // The branch of the place the tab shows: this Mac's checkout, or a server's.
        if let selected = selected?.shownStore, selected.repository.hasRepositories {
            branchButton.isHidden = false
            let keys = Keymap.commandKeys(in: keymap)
            let stop = selected.mainStop
            branchButton.show(
                branch: selected.branchSummary,
                ahead: selected.totalAhead,
                behind: selected.totalBehind,
                hint: stop.map { stop in
                    (stop.project.map { "\($0): " } ?? "") + OperationText.branchHint(stop.operation, keys: keys)
                }
                    ?? selected.branchSummaryHint
                    ?? UpstreamText.branchHint(
                        selected.upstream,
                        ahead: selected.ahead,
                        behind: selected.behind,
                        branch: selected.main.branch,
                        keys: keys
                    ),
                stop: stop
            )
            branchButton.showMachine(hooks.machines?.machine(of: .branch(selected.project.root.path)))
        } else {
            branchButton.isHidden = true
        }
        needsLayout = true
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Every button of the bar opens a menu: under another menu one click opens its own.
        OverlayHost.of(window)?.keepLive([overflowButton, openButton, branchButton, bellButton])
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(fullScreenChanged),
                name: name,
                object: window
            )
        }
    }

    @objc private func fullScreenChanged(_ note: Notification) {
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = TitleBarMetrics
        // The bottom divider is not part of the bar.
        let height = bounds.height - 1
        let buttonTop = (height - Dims.button) / 2
        let isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        // Full screen hides the window buttons: the first tab starts at the edge.
        let lightsWidth =
            isFullScreen ? 0 : Metrics.trafficLightInset * 2 + Metrics.trafficLightSpacing * 2 + Dims.trafficLight
        let left = lightsWidth
        // Over the middle of the right rail, whether or not the rail is on screen: the bell stays put in every mode.
        let bellX = bounds.width - DesignTokens.Size.rail / 2 - Dims.button / 2
        bellButton.frame = NSRect(x: bellX, y: buttonTop, width: Dims.button, height: Dims.button)
        let branchWidth = branchButton.isHidden ? 0 : branchButton.fittingWidth
        let branchX = bellX - Dims.bellGap - branchWidth
        let right = (branchButton.isHidden ? bellX : branchX) - Dims.trailingGap
        let (natural, x) = naturalTabFrames()
        let spans = natural.map { $0.minX...$0.maxX }
        for (tab, frame) in zip(tabs, tabFrames(natural: natural)) { tab.frame = frame }
        if left + x + Dims.openGap + Dims.button <= right {
            scroller.place(NSRect(x: left, y: 0, width: x, height: height), content: x, offset: 0)
            openButton.frame = NSRect(x: left + x + Dims.openGap, y: buttonTop, width: Dims.button, height: Dims.button)
            overflowLine.isHidden = true
            overflowButton.isHidden = true
            if bounds.width > 0 {
                let selected = model.selectedProject
                reveal.done(
                    id: selected.map(ObjectIdentifier.init),
                    span: span(of: selected, in: spans),
                    room: right - left
                )
            }
        } else {
            layoutOverflow(spans: spans, content: x, from: left, to: right, height: height)
        }
        if !branchButton.isHidden {
            branchButton.frame = NSRect(
                x: branchX,
                y: buttonTop,
                width: branchWidth,
                height: Dims.button
            )
        }
        positionTrafficLights()
        slideLandedTabs()
    }

    /// Frames of the project tabs one after another, each as wide as its name needs, with a gap where a tab
    /// from another window would drop, and the width they take.
    private func naturalTabFrames() -> (frames: [NSRect], width: CGFloat) {
        let height = bounds.height - 1
        var x: CGFloat = 0
        var frames: [NSRect] = []
        for (index, tab) in tabs.enumerated() {
            if dropIndex == index { x += TitleBarMetrics.dropGap }
            let width = tab.fittingWidth
            frames.append(NSRect(x: x, y: 0, width: width, height: height))
            x += width
        }
        if dropIndex == tabs.count { x += TitleBarMetrics.dropGap }
        return (frames, x)
    }

    /// Frames of the project tabs, `natural` as they lie: during a drag the dragged one where the mouse holds it
    /// and the others in order around its place.
    private func tabFrames(natural: [NSRect]) -> [NSRect] {
        guard let drag = tabDrag, let index = tabs.firstIndex(where: { $0.project === drag.tab }) else {
            return natural
        }
        return drag.frames(natural: natural, index: index)
    }

    /// Where the tab of `project` lies among `spans`, the tabs in project order.
    private func span(of project: ProjectStore?, in spans: [ClosedRange<CGFloat>]) -> ClosedRange<CGFloat>? {
        guard let index = model.projects.firstIndex(where: { $0 === project }), spans.indices.contains(index)
        else { return nil }
        return spans[index]
    }

    /// Lays out project tabs that do not fit between `left` and `right`: they scroll up to a line,
    /// then come ▾ and "+".
    private func layoutOverflow(
        spans: [ClosedRange<CGFloat>],
        content: CGFloat,
        from left: CGFloat,
        to right: CGFloat,
        height: CGFloat
    ) {
        typealias Dims = TitleBarMetrics
        let selected = model.selectedProject
        let active = model.projects.firstIndex { $0 === selected }
        let selectedID = selected.map(ObjectIdentifier.init)
        let selectedSpan = span(of: selected, in: spans)
        let reveals =
            reveal.isDue(id: selectedID, span: selectedSpan, room: right - left) && dropIndex == nil && tabDrag == nil
        func viewport(withDot: Bool) -> CGFloat {
            right - left
                - (1 + TabOverflowMetrics.leadingPadding + TabOverflowButton.width(withDot: withDot)
                    + TabOverflowMetrics.gap + Dims.button + Dims.overflowTrailing)
        }
        let row = StripScroll.Row(spans: spans, content: content, statuses: model.projects.map(Self.status(of:)))
        let fit = row.fit(
            offset: scroller.offset,
            revealing: reveals ? active : nil,
            viewports: (viewport(withDot: false), viewport(withDot: true))
        )
        scroller.place(NSRect(x: left, y: 0, width: fit.viewport, height: height), content: content, offset: fit.offset)
        if reveals, fit.viewport > 0 { reveal.done(id: selectedID, span: selectedSpan, room: right - left) }
        overflowLine.isHidden = false
        overflowButton.isHidden = false
        overflowButton.show(status: fit.status)
        overflowButton.toolTip = StripScroll.hint(
            noun: "projects",
            hidden: fit.hidden.count,
            statuses: fit.hiddenStatuses
        )
        let x = scroller.frame.maxX
        overflowLine.frame = NSRect(x: x, y: 0, width: 1, height: height)
        let buttonTop = (height - Dims.button) / 2
        overflowButton.frame = NSRect(
            x: x + 1 + TabOverflowMetrics.leadingPadding,
            y: buttonTop,
            width: overflowButton.fittingWidth,
            height: Dims.button
        )
        openButton.frame = NSRect(
            x: overflowButton.frame.maxX + TabOverflowMetrics.gap,
            y: buttonTop,
            width: Dims.button,
            height: Dims.button
        )
    }

    /// The status a project's tab shows: the most important status of the tabs of its places; idle while it has no
    /// tabs.
    fileprivate static func status(of project: ProjectStore) -> AgentStatus {
        project.stripStatus ?? .idle
    }

    /// The ▾ of project tabs that scroll: every project of the window in tab order, the selected
    /// one highlighted; 1–9 pick the first nine while it is open.
    package func showAllProjectsMenu() {
        guard let nsWindow = window else { return }
        let projects = model.projects
        var entries: [MenuEntry] = [.header("PROJECTS", trailing: "\(projects.count)")]
        for (index, project) in projects.enumerated() {
            let key = index < 9 ? String(index + 1) : nil
            var item = MenuItem(project.project.name, key: key) { [weak self, weak project] in
                guard let self, let project else { return }
                self.store.select(project, keepsInbox: true)
                // ↵ right away picks the selected project, which the wheel may have taken out of sight.
                self.reveal.reset()
                self.needsLayout = true
            }
            let dot = Self.status(of: project).dotStyle
            item.makeLeading = { StatusDotView(dot, diameter: Metrics.dotLarge) }
            let count = project.strip.tabs.count
            item.detail = count > 1 ? "\(count) tabs" : nil
            item.accessKey = key?.first
            item.isCurrent = project === model.selectedProject
            entries.append(.item(item))
        }
        overflowButton.isOn = true
        let anchor = overflowButton.convert(overflowButton.bounds, to: nil)
        PopupMenu(entries, width: Metrics.allTabsMenuWidth)
            .show(in: nsWindow, anchor: anchor, placement: .belowTrailing) { [weak self] in
                self?.overflowButton.isOn = false
            }
    }

    /// Centres the window buttons in the 40-point bar, 16 points from the left edge.
    func positionTrafficLights() {
        guard let nsWindow = window, !nsWindow.styleMask.contains(.fullScreen),
            let close = nsWindow.standardWindowButton(.closeButton),
            let container = close.superview?.superview
        else { return }
        let barHeight = DesignTokens.Size.titlebar
        if container.frame.height != barHeight {
            container.frame = NSRect(
                x: container.frame.minX,
                y: nsWindow.frame.height - barHeight,
                width: container.frame.width,
                height: barHeight
            )
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, kind) in kinds.enumerated() {
            guard let button = nsWindow.standardWindowButton(kind), let parent = button.superview else { continue }
            let size = button.frame.size
            let centerY = parent.convert(NSPoint(x: 0, y: container.frame.height / 2), from: container).y
            let x =
                Metrics.trafficLightInset - (size.width - TitleBarMetrics.trafficLight) / 2
                + CGFloat(index) * Metrics.trafficLightSpacing
            button.setFrameOrigin(NSPoint(x: x, y: (centerY - size.height / 2).rounded()))
        }
    }

    // MARK: - Window dragging

    override package func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            TitleBarDoubleClick.perform(on: window)
        } else {
            window?.performDrag(with: event)
        }
    }

    // MARK: - Dragging a project tab

    /// Follows a press on a project tab: a move of more than a few points along the bar drags the tab, as on the
    /// project's tab strip.
    ///
    /// It goes to a new place among the window's projects, Esc puts it back. Pulled off the bar, it goes on as a
    /// drag between windows. A press that does not move is the click that already selected it.
    ///
    /// The press is kept in window coordinates: the bar may scroll the pressed tab into view under it.
    private func trackPress(on project: ProjectStore, from mouseDown: NSEvent) {
        guard let window, tabDrag == nil else { return }
        let press = mouseDown.locationInWindow.x
        TabPress.track(
            in: window,
            from: mouseDown,
            isDragging: { tabDrag != nil },
            followEdge: followEdge,
            handle: { event in handle(event, pressing: project, at: press) }
        )
    }

    /// Handles one event of a press on the tab of `project` that began at window x `press`; true when the press
    /// is over.
    private func handle(_ event: NSEvent, pressing project: ProjectStore, at press: CGFloat) -> Bool {
        switch event.type {
        case .leftMouseDragged:
            let y = convert(event.locationInWindow, from: nil).y
            if y < 0 || y > bounds.height {
                dragOff(project, with: event)
                return true
            }
            if tabDrag == nil, abs(event.locationInWindow.x - press) > PaneDragMetrics.threshold {
                beginTabDrag(of: project, pressedAt: contentX(ofWindowX: press))
            }
            if tabDrag != nil { followTabDrag(to: contentX(ofWindowX: event.locationInWindow.x)) }
            return false
        case .leftMouseUp:
            if tabDrag != nil { settleTabDrag(commit: true) }
            return true
        case .keyDown where event.keyCode == PaneDragMetrics.escapeKey && tabDrag != nil:
            settleTabDrag(commit: false)
            return true
        default:
            return false
        }
    }

    /// Where window x `x` falls along the tabs, the bar's scroll included.
    private func contentX(ofWindowX x: CGFloat) -> CGFloat {
        scroller.convert(NSPoint(x: x, y: 0), from: nil).x
    }

    /// Moves the tabs while the dragged one is held at a cut edge, the mouse at window x `mouse`, and keeps the
    /// tab under the mouse.
    private func followEdge(_ mouse: CGFloat) {
        guard tabDrag != nil, tabs.count > 1, scroller.scrollAtEdge(near: contentX(ofWindowX: mouse)) else { return }
        followTabDrag(to: contentX(ofWindowX: mouse))
    }

    /// Starts dragging the tab of `project`; `x` is where it was pressed along the tabs.
    private func beginTabDrag(of project: ProjectStore, pressedAt x: CGFloat) {
        guard let index = tabs.firstIndex(where: { $0.project === project }) else { return }
        tabDrag = TabDrag(tab: project, at: index, frame: tabs[index].frame, pressedAt: x)
        scroller.addSubview(tabs[index])
    }

    /// Moves the dragged tab under the mouse at `x`, not past the ends of the tabs, and slides the others aside
    /// when the place it would drop at changes.
    private func followTabDrag(to x: CGFloat) {
        guard var drag = tabDrag, let index = tabs.firstIndex(where: { $0.project === drag.tab }) else { return }
        let natural = naturalTabFrames().frames
        let end = max(0, (natural.last?.maxX ?? 0) - natural[index].width)
        drag.x = min(max(x - drag.grip, 0), end)
        let moved = drag.aim(left: drag.x, within: 0...natural.count - 1, natural: natural, index: index)
        tabDrag = drag
        TabSlide.place(tabs, at: tabFrames(natural: natural), animated: moved, dragged: tabs[index])
    }

    /// Ends the drag at once: the new order goes to the window and the tabs take their places, the dropped one
    /// where it is dropped or back where it was; they only look as if they slide there.
    private func settleTabDrag(commit: Bool) {
        guard let drag = tabDrag else { return }
        landing = TabLanding(tab: drag.tab, shown: tabs.compactMap { tab in tab.project.map { ($0, tab.frame.minX) } })
        tabDrag = nil
        if commit, drag.target != drag.origin { store.move(drag.tab, to: model, at: drag.target) }
        // The tabs in the new order and in their places now, not on the next turns.
        loop?.renderNow()
        layoutSubtreeIfNeeded()
    }

    /// Slides the tabs of a drag that just ended from where they were seen into their places, where their frames
    /// already are.
    private func slideLandedTabs() {
        guard let landing else { return }
        self.landing = nil
        landing.slide(tabs) { $0.project }
    }

    /// Hands the press on the tab of `project` over to a drag between windows, the tab dragged from where it is
    /// seen; the tabs of the bar go back to their places.
    private func dragOff(_ project: ProjectStore, with event: NSEvent) {
        tabs.first { $0.project === project }?.beginDraggingBetweenWindows(with: event)
        guard tabDrag != nil else { return }
        tabDrag = nil
        needsLayout = true
    }

    /// Previews a drag of the tab of `project` moved `offset` points along the bar from its place, for scenarios;
    /// a preview of the same tab goes on with its drag.
    package func previewTabDrag(of project: ProjectStore, by offset: CGFloat) {
        layoutSubtreeIfNeeded()
        guard let index = tabs.firstIndex(where: { $0.project === project }) else { return }
        let x = naturalTabFrames().frames[index].midX
        if tabDrag?.tab !== project { beginTabDrag(of: project, pressedAt: x) }
        followTabDrag(to: x + offset)
    }

    /// Lets go of a previewed drag: the tab drops where it is, or springs back as on Esc.
    package func endTabDrag(dropping: Bool) {
        settleTabDrag(commit: dropping)
    }

    // MARK: - Dropping project tabs

    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    // AppKit repeats this while the drag rests, so a tab held at a cut edge keeps the tabs moving.
    override package func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let point = scroller.convert(sender.draggingLocation, from: nil)
        scroller.scrollAtEdge(near: point.x)
        let x = scroller.convert(sender.draggingLocation, from: nil).x
        let index = tabs.firstIndex { x < $0.frame.midX } ?? tabs.count
        if dropIndex != index {
            dropIndex = index
            needsLayout = true
        }
        return .move
    }

    override package func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropIndex = nil
        needsLayout = true
    }

    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            dropIndex = nil
            needsLayout = true
        }
        guard let path = sender.draggingPasteboard.string(forType: Self.projectTabType),
            let project = store.project(at: URL(filePath: path, directoryHint: .isDirectory))
        else { return false }
        var index = dropIndex ?? model.projects.count
        if let current = model.projects.firstIndex(where: { $0 === project }), current < index { index -= 1 }
        store.move(project, to: model, at: index)
        return true
    }

    private func detach(_ project: ProjectStore, at screenPoint: NSPoint) {
        let size = window?.frame.size ?? TitleBarMetrics.detachedSize
        let frame = WindowGeometry(
            x: screenPoint.x - TitleBarMetrics.detachedOffsetX,
            y: screenPoint.y - size.height + TitleBarMetrics.detachedOffsetY,
            width: size.width,
            height: size.height
        )
        store.detach(project, frame: frame)
    }

    /// Closes one project of the window: busy agents and editor tabs not yet saved are asked about
    /// first, then its terminals stop.
    private func close(_ project: ProjectStore) {
        ProjectClosing.close(project, store: store, hooks: hooks, in: window)
    }

    // MARK: - Project picker

    /// Opens the project picker under "+".
    func showProjectPicker() {
        guard let projectList else {
            onOpenFolder?()
            return
        }
        guard !pickerShown, let nsWindow = window else { return }
        pickerShown = true
        openButton.isOn = true
        Task { [weak self] in
            // The ages of recent projects come from the folders the agent knows, read once.
            if !projectList.hasScanned { await projectList.refresh() }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, self.window === nsWindow else { return }
            self.presentPicker(projectList, in: nsWindow)
        }
    }

    private func presentPicker(_ projectList: WelcomeStore, in nsWindow: NSWindow) {
        // Open folder on a server… only while there is a server to open it on.
        let hooks = hooks
        let opensOnServer = hooks.machines?.machines.hasServers == true && hooks.machineSheets?.openFolder != nil
        let machines = hooks.machines?.machines
        let menu = ProjectPickerMenu(
            list: projectList.pickerList(for: model),
            openOnServer: opensOnServer
                ? { [weak nsWindow] in
                    guard let nsWindow, let picker = hooks.machineSheets?.openFolder?(nil) else { return }
                    MachineSheets.present(picker, over: nsWindow)
                } : nil,
            serverOf: { root in machines?.serverPlaces(of: root).first }
        )
        menu.onOpenFolder = { [weak self] in self?.onOpenFolder?() }
        menu.onShowOpen = { root in projectList.showOpen(root) }
        let openRecent: (URL) -> Void = { [weak self, weak model] root in
            guard let model else { return }
            Task { [weak self] in
                guard !(await projectList.openRecent(root, in: model)) else { return }
                self?.showMissingFolder(root)
            }
        }
        menu.onOpenRecent = openRecent
        let rows = ProjectRowMenu(
            welcome: projectList,
            machines: machines,
            window: nsWindow,
            noticeWindow: .project(model.id)
        )
        rows.onOpen = { [weak menu] root in
            menu?.close()
            openRecent(root)
        }
        rows.onRename = { [weak menu] root in menu?.beginRename(root) }
        rows.onWorkspaceSettings = { [weak menu] root in
            menu?.close()
            Task {
                guard let project = await projectList.projectForSettings(root) else { return }
                // The window of a project that was just opened appears on the next observation pass.
                await Task.yield()
                hooks.perform(.openWorkspaceSettings(project))
            }
        }
        rows.onListChanged = { [weak menu, weak model] in
            guard let model else { return }
            menu?.reload(projectList.pickerList(for: model))
        }
        rows.onDialog = { [weak menu] in menu?.close() }
        pickerRows = rows
        menu.rowMenu = { [weak rows] root in rows?.entries(for: root) ?? [] }
        menu.onRename = { root, name in projectList.app.renameKnownProject(root, to: name) }
        // The menu hangs from where the tabs end: 8 left of "+".
        let anchor = openButton.frame.insetBy(dx: -TitleBarMetrics.openGap, dy: 0)
        menu.show(in: nsWindow, anchor: convert(anchor, to: nil)) { [weak self] in
            self?.pickerShown = false
            self?.openButton.isOn = false
        }
    }

    private func showMissingFolder(_ root: URL) {
        let message = NoticeMessage(
            .error,
            title: "\(root.lastPathComponent) is not on disk any more",
            detail: "Remove it from the list on Welcome or open its new place"
        )
        NoticeStack.of(window)?.post(.message(message), category: nil)
    }

    // MARK: - Notifications

    private var presenter: NoticePresenter {
        NoticeStack.of(window)?.presenter ?? ownPresenter
    }

    /// The bell: orange while something went missed, red while a problem is unsolved; no number on it, the
    /// tooltip and the spoken value give the missed count, and the tooltip names the problems.
    private func renderBell() {
        let center = store.noticeCenter
        let bell = hooks.machineBell
        let missed = center.missedCount + (bell?.missed ?? 0)
        let problems = center.problems
        let missedText = missed > 0 ? "\(missed) missed" : nil
        bellButton.setAccessibilityValue(missedText)
        if !problems.isEmpty || bell?.hasProblem == true {
            bellButton.textColor = Theme.Color.statusError
            bellButton.hoverTextColor = nil
        } else if missed > 0 {
            bellButton.textColor = Theme.Color.accentText
            bellButton.hoverTextColor = nil
        } else {
            bellButton.textColor = nil
            bellButton.hoverTextColor = Theme.Color.textPrimary
        }
        let presenter = self.presenter
        let titles = problems.map { presenter.face(of: $0).title } + (bell?.problemTitles ?? [])
        let name = (["Notifications"] + (missedText.map { [$0] } ?? []) + titles).joined(separator: " · ")
        bellButton.toolTip = Keymap.tip(name, command: "showNotifications", in: store.settings.keymap)
    }

    /// Opens the history of notices under the bell; an open one stays.
    package func showNotifications() {
        guard history == nil, let nsWindow = window else { return }
        let hooks = hooks
        let menu = NoticeHistoryMenu(store: store, presenter: presenter, bell: hooks.machineBell) {
            hooks.perform(.openSettings(page: "machines"))
        }
        history = menu
        bellButton.isOn = true
        let anchor = bellButton.convert(bellButton.bounds, to: nil)
        menu.show(in: nsWindow, anchor: anchor) { [weak self] in
            self?.history = nil
            self?.bellButton.isOn = false
        }
    }

    /// The bell opens the history, or closes the open one.
    private func toggleNotifications() {
        if let history {
            history.close()
        } else {
            showNotifications()
        }
    }

    // MARK: - Branch menu

    private func showBranchMenu() {
        // On while the menu loads or is open: a second click must not open another.
        guard !branchButton.isOn, let project = model.selectedProject?.shownStore, let nsWindow = window else { return }
        if project.repository.isMultiRepo {
            showProjectsMenu(of: project, in: nsWindow)
            return
        }
        // The menu's git actions run in the root folder: one that is no repository has none to offer.
        guard project.repository.isGit else { return }
        branchButton.isOn = true
        Task { [weak self] in
            let refs = await BranchMenuRefresh.readRefs(of: [project])
            guard let self else { return }
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard self.window === nsWindow, self.model.selectedProject?.shownStore === project else {
                self.branchButton.isOn = false
                return
            }
            let hooks = self.hooks
            let rows: BranchMenuRefresh.Rows = { refs in
                let entries = BranchMenu.entries(for: project, refs: refs(project), hooks: hooks)
                // A place on a machine that does not answer: its git runs there, so the menu tells why it does nothing.
                guard let marks = hooks.machines else { return entries }
                return marks.offlineEntries(entries, for: .branch(project.project.root.path))
            }
            let menu = BranchMenu.menu(rows { refs[ObjectIdentifier($0)]?.refs ?? [] }, width: Metrics.branchMenuWidth)
            self.showBranchMenu(
                menu,
                in: nsWindow,
                following: BranchMenuRefresh(
                    menu: menu,
                    stores: { [project] },
                    refs: refs,
                    rows: rows
                )
            )
        }
    }

    /// The branch menu of a folder of several repositories: the actions on all of them, then each project,
    /// whose submenu is the branch menu of its repository.
    private func showProjectsMenu(of root: ProjectStore, in nsWindow: NSWindow) {
        branchButton.isOn = true
        Task { [weak self] in
            let refs = await BranchMenuRefresh.readRefs(of: root.rootRepositories.map(\.store))
            guard let self else { return }
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard self.window === nsWindow, self.model.selectedProject?.shownStore === root else {
                self.branchButton.isOn = false
                return
            }
            let hooks = self.hooks
            let rows: BranchMenuRefresh.Rows = { refs in
                let projects = root.rootRepositories.map { ($0, refs($0.store)) }
                return BranchMenu.rootEntries(for: root, projects: projects, hooks: hooks)
            }
            let menu = PopupMenu(
                rows { refs[ObjectIdentifier($0)]?.refs ?? [] },
                width: Metrics.branchMenuWidth,
                searchPlaceholder: "Search projects and actions"
            )
            self.showBranchMenu(
                menu,
                in: nsWindow,
                following: BranchMenuRefresh(
                    menu: menu,
                    stores: { root.rootRepositories.map(\.store) },
                    refs: refs,
                    rows: rows
                )
            )
        }
    }

    /// Shows a branch menu under the branch button, its rows following the git they show while it is open.
    private func showBranchMenu(_ menu: PopupMenu, in nsWindow: NSWindow, following refresh: BranchMenuRefresh) {
        let anchor = branchButton.convert(branchButton.bounds, to: nil)
        menu.show(in: nsWindow, anchor: anchor, placement: .belowTrailing) { [weak self] in
            refresh.stop()
            self?.branchButton.isOn = false
        }
    }
}

/// A project tab: worst status dot, name, tab count, and × on the selected tab or under the mouse.
private final class ProjectTabButton: Surface, NSDraggingSource {
    var onSelect: (() -> Void)?
    /// A press that selected the tab; the bar follows it to drag the tab.
    var onPress: ((NSEvent) -> Void)?
    /// The tab was dropped outside every Drakkar window, at a point on screen.
    var onDetach: ((NSPoint) -> Void)?
    /// The ×: closes the project in this window.
    var onClose: (() -> Void)?
    private(set) weak var project: ProjectStore?
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name: TextLabel
    private let count: TextLabel
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private let isSelected: Bool
    private var hovering = false {
        didSet { close.isHidden = !(isSelected || hovering) }
    }

    init(project: ProjectStore, isSelected: Bool) {
        self.project = project
        self.isSelected = isSelected
        name = TextLabel(
            project.project.name,
            font: isSelected ? DesignTokens.Text.bodyStrong.nsFont : DesignTokens.Text.body.nsFont,
            color: isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        )
        let tabCount = project.strip.tabs.count
        count = TextLabel(
            isSelected && tabCount > 1 ? "\(tabCount) tabs" : "",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceChrome : nil)
        showsPointingHand = true
        dividers = [.right]
        let status = TitleBarView.status(of: project)
        // The project shown rings its news on the Workspaces item and the tab row instead.
        let unseen = isSelected ? nil : project.stripUnseenEvent
        dot.style = status.dotStyle
        dot.unseenRing = unseen?.dotStyle
        dot.toolTip = status.dotTip(unseen: unseen)
        toolTip = project.project.root.path(percentEncoded: false)
        close.iconSize = TitleBarMetrics.closeIcon
        close.toolTip = "Close project"
        close.onPress = { [weak self] in self?.onClose?() }
        close.isHidden = !isSelected
        [dot, name, count, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        typealias Dims = TitleBarMetrics
        // The × keeps its room on every tab, so names do not move when it shows.
        var width =
            DesignTokens.Space.s16 + Metrics.dotLarge + DesignTokens.Space.s8 + name.fittingWidth + Dims.closeGap
            + Dims.closeButton + Dims.closeRightPadding
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        return max(TitleBarMetrics.tabMinWidth, ceil(width))
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let dotSize = Metrics.dotLarge
        var x = DesignTokens.Space.s16
        dot.frame = NSRect(x: x, y: (height - dotSize) / 2, width: dotSize, height: dotSize)
        x += dotSize + DesignTokens.Space.s8
        typealias Dims = TitleBarMetrics
        let closeX = bounds.width - Dims.closeRightPadding - Dims.closeButton
        close.frame = NSRect(
            x: closeX,
            y: (height - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        let countRoom = countWidth > 0 ? countWidth + DesignTokens.Space.s8 : 0
        let nameWidth = min(name.fittingWidth, max(0, closeX - Dims.closeGap - x - countRoom))
        place(name, x: x, height: height, width: nameWidth)
        if countWidth > 0 {
            place(count, x: x + nameWidth + DesignTokens.Space.s8, height: height, width: countWidth)
        }
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
        hovering = isMouseInside
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
        onPress?(event)
    }

    /// Starts dragging the tab between windows from the mouse move `event`, the tab's look under the mouse.
    func beginDraggingBetweenWindows(with event: NSEvent) {
        guard let project else { return }
        let item = NSPasteboardItem()
        item.setString(project.project.root.path(percentEncoded: false), forType: TitleBarView.projectTabType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == [] else { return }
        // Dropped on a window's content (not a title bar) counts as no move either.
        let overWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        if !overWindow { onDetach?(screenPoint) }
    }
}

/// The branch widget: `⎇ main ↑2 ▾`; `⎇ main · merging ▾` while a merge or rebase waits.
///
/// A name too long for ``TitleBarMetrics/branchMaxWidth`` is cut in the middle and heads the tooltip whole.
private final class BranchButton: ChromeButton {
    private let branchIcon = IconView(.branch, size: TitleBarMetrics.branchIcon, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textBody)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// `· dev-1` after the branch and its counts: the machine of the copy shown, its state only in its colour.
    private let machine = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: TitleBarMetrics.chevron, color: Theme.Color.textMuted)

    init() {
        super.init(style: .secondary)
        setAccessibilityIdentifier(TitleBarView.branchIdentifier)
        name.lineBreakMode = .byTruncatingMiddle
        [branchIcon, name, counts, machine, chevron].forEach(addSubview)
    }

    /// Shows the server of the copy after the branch, nothing for this Mac.
    func showMachine(_ summary: MachineSummary?) {
        machine.stringValue = summary.map { "· \($0.name)" } ?? ""
        machine.color =
            switch summary?.health.tone {
            case .offline: Theme.Color.textFaint
            case .attention: Theme.Color.statusWaiting
            case .error: Theme.Color.statusError
            case .normal, nil: Theme.Color.textMuted
            }
        machine.toolTip = summary.map { "\($0.name) · \($0.health.word)" }
        needsLayout = true
    }

    /// Shows the branch and its counts, or in their place what stopped halfway on it.
    ///
    /// `hint` is the tooltip: what stopped and where it is finished, naming the project of a folder of
    /// several it waits in; otherwise the counts in words, or why there are none.
    func show(branch: String, ahead: Int, behind: Int, hint: String?, stop: MainStop?) {
        name.stringValue = branch
        if let stop {
            counts.stringValue = OperationText.branchState(stop.operation)
            counts.color = Theme.Color.statusWaiting
        } else {
            counts.attributedStringValue = Self.counts(ahead: ahead, behind: behind)
        }
        let isCut = otherWidth + name.fittingWidth > TitleBarMetrics.branchMaxWidth
        let lines = [isCut ? branch : nil, hint].compactMap(\.self)
        toolTip = lines.isEmpty ? nil : lines.joined(separator: "\n")
        needsLayout = true
        needsDisplay = true
    }

    /// `↑2 ↓3`, only the counts above zero: commits to push in the added-lines green, commits to pull
    /// in the remote purple, so the two read apart at a glance.
    private static func counts(ahead: Int, behind: Int) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        var parts: [NSAttributedString] = []
        if ahead > 0 { parts.append(GitFormat.text("↑\(ahead)", font, Theme.Color.statusDone)) }
        if behind > 0 { parts.append(GitFormat.text("↓\(behind)", font, Theme.Color.statusRemote)) }
        let text = NSMutableAttributedString()
        for part in parts {
            if text.length > 0 { text.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            text.append(part)
        }
        return text
    }

    var fittingWidth: CGFloat {
        ceil(min(otherWidth + name.fittingWidth, TitleBarMetrics.branchMaxWidth))
    }

    /// The width of all but the name: paddings, icon, counts and chevron.
    private var otherWidth: CGFloat {
        typealias Dims = TitleBarMetrics
        var width =
            DesignTokens.Space.s10 * 2 + Dims.branchIcon + DesignTokens.Space.s8 + DesignTokens.Space.s8 + Dims.chevron
        if !counts.stringValue.isEmpty { width += DesignTokens.Space.s8 + counts.fittingWidth }
        if !machine.stringValue.isEmpty { width += DesignTokens.Space.s6 + machine.fittingWidth }
        return width
    }

    override func draw(_ dirtyRect: NSRect) {
        // Bare on the title bar; filled only while its menu is open.
        guard isOn else { return }
        let radius = DesignTokens.Radius.sm
        Theme.Color.surfaceSelected.nsColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s10
        let iconSize = TitleBarMetrics.branchIcon
        branchIcon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        x += iconSize + DesignTokens.Space.s8
        let nameWidth = max(0, min(name.fittingWidth, bounds.width - otherWidth))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8
        if !counts.stringValue.isEmpty {
            let width = counts.fittingWidth
            place(counts, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s8
        }
        if !machine.stringValue.isEmpty {
            let width = machine.fittingWidth
            place(machine, x: x - DesignTokens.Space.s2, height: height, width: width)
            x += width + DesignTokens.Space.s6
        }
        let chevronSize = TitleBarMetrics.chevron
        chevron.frame = NSRect(x: x, y: (height - chevronSize) / 2, width: chevronSize, height: chevronSize)
    }
}

/// Rows of the branch menu: git actions, then Recent, Local and Remote branches.
enum BranchMenu {
    /// A count after an action's title, such as `↓3` of Update project.
    typealias TitleCount = (text: String, color: RGBA)

    /// A row of the branch lists, before it becomes a menu entry.
    enum Slot: Equatable {
        /// Recent, Local or Remote, or a folder of the branches named with slashes.
        case group(title: String, depth: Int, isFolder: Bool, isCollapsed: Bool)
        case branch(BranchRef, depth: Int, title: String, inRecent: Bool)
        /// The branch of an agent's copy, under its full name: only a search shows it.
        case searchOnly(BranchRef, depth: Int)
    }

    /// The indent of a row `depth` levels in: a group's rows one step in, a folder's rows two levels deeper and
    /// under the folder's name, as in the IDE.
    static func indent(depth: Int) -> CGFloat {
        guard depth > 0 else { return 0 }
        return TitleBarMetrics.menuIndent + CGFloat((depth - 1) / 2) * PopupMenu.folderNameOffset
    }

    /// The counts after Update project and Push…, only the non-zero ones, in the title bar's colours:
    /// what comes in purple, what goes out green.
    static func counts(ahead: Int, behind: Int) -> (behind: TitleCount?, ahead: TitleCount?) {
        (
            behind > 0 ? (text: "↓\(behind)", color: Theme.Color.statusRemote) : nil,
            ahead > 0 ? (text: "↑\(ahead)", color: Theme.Color.statusDone) : nil
        )
    }

    /// The menu of `entries`: a branch's actions to its right, opened by a click only, since the pointer
    /// crosses many branches on its way; searchable unless it is a submenu, whose window never takes keys.
    static func menu(_ entries: [MenuEntry], width: CGFloat, searchable: Bool = true) -> PopupMenu {
        let menu = PopupMenu(
            entries,
            width: width,
            searchPlaceholder: searchable ? "Search branches and actions" : nil
        )
        menu.submenuPlacement = .overlappingRight
        menu.opensSubmenusOnHover = false
        return menu
    }

    /// The rows of the branch menu of a folder of several repositories: Update all projects, Commit…, Push…
    /// and New branch in all projects…, then Projects, each project with its branch and its own branch menu
    /// in a submenu.
    ///
    /// - Parameters:
    ///   - root: The folder's project.
    ///   - projects: Each repository with its branches and tags, in the order of the list.
    ///   - hooks: The window's actions.
    /// - Returns: The menu's rows; Commit… commits with one message in each project of the current copy.
    static func rootEntries(
        for root: ProjectStore,
        projects: [(repository: RootRepository, refs: [BranchRef])],
        hooks: WindowHooks
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        let keymap = root.app?.settings.keymap ?? [:]
        func action(
            _ title: String,
            _ icon: Icon,
            _ command: String,
            _ run: @escaping @MainActor @Sendable (WindowHooks, ProjectStore) -> Void
        ) -> MenuItem {
            let key = Keymap.keys(ofCommand: command, in: keymap)
            return MenuItem(title, icon: icon, key: key) { [weak root, weak hooks] in
                guard let root, let hooks else { return }
                run(hooks, root)
            }
        }
        let counts = counts(ahead: root.totalAhead, behind: root.totalBehind)
        var update = action("Update all projects", .update, "update") { $0.perform(.updateAllProjects($1)) }
        update.titleCount = counts.behind
        entries.append(.item(update))
        // One message, a commit in each project with checked files.
        var commit = action("Commit…", .commit, "commit") { hooks, root in
            hooks.perform(
                .commit(
                    root,
                    CommitRequest(copy: hooks.currentCopy(of: root), allFiles: false, message: nil) { _ in }
                )
            )
        }
        let changed = projects.filter { $0.repository.store.uncommittedCount > 0 }.map(\.repository.project.name)
        commit.detail = changed.isEmpty ? nil : "in " + changed.joined(separator: ", ")
        entries.append(.item(commit))
        var push = action("Push…", .push, "push") { $0.perform(.pushAllProjects($1)) }
        let pushing = projects.filter { $0.repository.store.ahead > 0 }.map(\.repository.project.name)
        push.titleCount = counts.ahead
        push.detail = pushing.isEmpty ? nil : "in " + pushing.joined(separator: ", ")
        if pushing.isEmpty {
            push.isEnabled = false
            push.note = "up to date"
        }
        entries.append(.item(push))
        entries.append(
            .item(action("New branch in all projects…", .plus, "newBranch") { $0.perform(.newBranchInAllProjects($1)) })
        )
        entries.append(.divider)
        var group = MenuItem("Projects")
        group.isGroup = true
        group.isCollapsible = true
        group.showsDisclosure = true
        group.note = "\(projects.count)"
        entries.append(.item(group))
        for (repository, refs) in projects {
            entries.append(.item(projectRow(repository, refs: refs, hooks: hooks)))
        }
        return entries
    }

    /// A project of a folder of several: its name, the branch it is on and what it has to push; its submenu
    /// is the branch menu of its repository.
    private static func projectRow(_ repository: RootRepository, refs: [BranchRef], hooks: WindowHooks) -> MenuItem {
        let store = repository.store
        var item = MenuItem(repository.project.name, icon: .folder)
        item.iconColor = Theme.Color.textMuted
        item.indent = TitleBarMetrics.menuIndent
        item.note = store.mainName
        item.titleCount = counts(ahead: store.ahead, behind: 0).ahead
        item.showsMore = true
        item.submenu = { [weak store, weak hooks] in
            guard let store, let hooks else { return PopupMenu([], width: TitleBarMetrics.projectMenuWidth) }
            let rows = entries(for: store, refs: refs, hooks: hooks, asProject: true)
            return menu(rows, width: TitleBarMetrics.projectMenuWidth, searchable: false)
        }
        return item
    }

    /// The rows of the branch menu of one repository: its git actions, then Recent, Local and Remote.
    ///
    /// - Parameters:
    ///   - project: The repository's store.
    ///   - refs: Its branches and tags.
    ///   - hooks: The window's actions.
    ///   - asProject: For the submenu of a project of a folder of several: the actions name the project, carry
    ///     no shortcut (the keys act on all projects), and Commit… and Push… are off with nothing to do.
    /// - Returns: The menu's rows.
    static func entries(
        for project: ProjectStore,
        refs: [BranchRef],
        hooks: WindowHooks,
        asProject: Bool = false
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        let keymap = project.app?.settings.keymap ?? [:]
        // The handler gets the hooks as an argument instead of capturing a hook closure: a
        // captured non-Sendable closure fails region checking in release builds.
        func action(
            _ title: String,
            _ icon: Icon,
            _ command: String?,
            count: TitleCount? = nil,
            off note: String? = nil,
            _ run: @escaping @MainActor @Sendable (WindowHooks, ProjectStore) -> Void
        ) {
            let key = asProject ? nil : command.flatMap { Keymap.keys(ofCommand: $0, in: keymap) }
            var item = MenuItem(title, icon: icon, key: key) { [weak project, weak hooks] in
                guard let project, let hooks else { return }
                run(hooks, project)
            }
            item.titleCount = count
            if let note {
                item.isEnabled = false
                item.note = note
            }
            entries.append(.item(item))
        }
        let counts = counts(ahead: project.ahead, behind: project.behind)
        let name = asProject ? project.repositoryName : nil
        action(name.map { "Update \($0)" } ?? "Update project", .update, "update", count: counts.behind) {
            $0.perform(.updateProject($1))
        }
        let nothingToCommit = asProject && project.uncommittedCount == 0
        action("Commit…", .commit, "commit", off: nothingToCommit ? "nothing to commit" : nil) { hooks, project in
            hooks.perform(
                .commit(
                    project,
                    CommitRequest(copy: hooks.currentCopy(of: project), allFiles: false, message: nil) { _ in }
                )
            )
        }
        let upToDate = asProject && project.isUpToDateWithUpstream
        action("Push…", .push, "push", count: counts.ahead, off: upToDate ? "up to date" : nil) {
            $0.perform(.push($1))
        }
        entries.append(.divider)
        action("New branch…", .plus, "newBranch") { $0.perform(.newBranch($1)) }
        action("Checkout tag or revision…", .tag, nil) { $0.perform(.checkoutRevision($1)) }
        entries.append(.divider)

        let inWorkspace = project.branchHolders
        func branchRow(_ ref: BranchRef, depth: Int, title: String, inRecent: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: .branch)
            item.submenu = { [weak project, weak hooks] in
                guard let project, let git = hooks?.git else {
                    return PopupMenu([], width: Metrics.rowMenuWidth)
                }
                return git.branchMenu(project, ref: ref)
            }
            item.searchText = ref.name
            item.indent = Self.indent(depth: depth)
            item.iconColor = Theme.Color.statusRemote
            item.star = MenuStar(
                isOn: { [weak project] in project?.isFavourite(ref) ?? false },
                isCurrent: ref.isCurrent,
                toggle: { [weak project] in project?.toggleFavourite(ref) }
            )
            item.showsMore = true
            // A workspace's branch can be renamed, starred or branched from here; its menu keeps Checkout and
            // Delete off.
            if let workspace = inWorkspace[ref.name], ref.kind == .local {
                item.note = project.checkedOutNote(holder: workspace)
                item.noteColor = Theme.Color.statusWaiting
                item.hint = GitText.heldByAnotherWorktree
            } else {
                item.note = inRecent ? ref.upstream : nil
            }
            return .item(item)
        }
        // Groups and folders fold on a click; a folder's chevron takes a column before its icon.
        func group(_ title: String, depth: Int, folder: Bool, collapsed: Bool) -> MenuEntry {
            var item = MenuItem(title, icon: folder ? .folder : nil)
            item.isGroup = !folder
            item.isCollapsible = true
            item.isCollapsed = collapsed
            item.showsDisclosure = true
            item.iconColor = Theme.Color.textMuted
            item.indent = Self.indent(depth: depth)
            return .item(item)
        }
        for slot in slots(refs, holders: inWorkspace, agents: project.agents, favouritesFirst: project.favouritesFirst)
        {
            switch slot {
            case .group(let title, let depth, let isFolder, let isCollapsed):
                entries.append(group(title, depth: depth, folder: isFolder, collapsed: isCollapsed))
            case .branch(let ref, let depth, let title, let inRecent):
                entries.append(branchRow(ref, depth: depth, title: title, inRecent: inRecent))
            case .searchOnly(let ref, let depth):
                guard case .item(var item) = branchRow(ref, depth: depth, title: ref.name, inRecent: false) else {
                    continue
                }
                item.isSearchOnly = true
                entries.append(.item(item))
            }
        }
        return entries
    }

    /// The Recent, Local and Remote lists of `refs`.
    ///
    /// - Parameters:
    ///   - refs: Every branch and tag of the project; tags and `origin/HEAD` are left out.
    ///   - holders: The copy that has each branch checked out, by branch name; Recent leaves those out.
    ///   - agents: The agents whose copies' branches stand apart.
    ///   - favouritesFirst: Splits branches into the favourites, in the order they lead, and the rest.
    /// - Returns: The rows in menu order. The branches of agents' copies (``isCopyBranch(_:agents:)``) are left
    ///   out of Recent and stand last in Local and Remote for a search only, unless starred.
    static func slots(
        _ refs: [BranchRef],
        holders: [String: String],
        agents: AgentRegistry,
        favouritesFirst: ([BranchRef]) -> (favourites: [BranchRef], others: [BranchRef])
    ) -> [Slot] {
        let isCopyBranch = { (ref: BranchRef) in Self.isCopyBranch(ref, agents: agents) }
        var slots: [Slot] = []
        let locals = refs.filter { $0.kind == .local }
        let recent = locals.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .filter { holders[$0.name] == nil && !isCopyBranch($0) }.prefix(TitleBarMetrics.recentBranches)
        // Branches named with slashes go into folders, as in the IDE: `feature/bots` is `bots` in
        // `feature`. Folders come first, each in the order its first branch comes.
        func tree(_ branches: [(ref: BranchRef, name: Substring)], depth: Int, inRecent: Bool = false) {
            var folders: [Substring] = []
            var nested: [Substring: [(ref: BranchRef, name: Substring)]] = [:]
            var leaves: [(ref: BranchRef, name: Substring)] = []
            for branch in branches {
                guard let slash = branch.name.firstIndex(of: "/") else {
                    leaves.append(branch)
                    continue
                }
                let folder = branch.name[..<slash]
                if nested[folder] == nil { folders.append(folder) }
                nested[folder, default: []].append((branch.ref, branch.name[branch.name.index(after: slash)...]))
            }
            // Recent holds a few branches and shows them; the folders of Local and Remote open on a click.
            for folder in folders {
                slots.append(.group(title: String(folder), depth: depth, isFolder: true, isCollapsed: !inRecent))
                tree(nested[folder] ?? [], depth: depth + 2, inRecent: inRecent)
            }
            for leaf in leaves {
                slots.append(.branch(leaf.ref, depth: depth, title: String(leaf.name), inRecent: inRecent))
            }
        }
        if !recent.isEmpty {
            slots.append(.group(title: "Recent", depth: 0, isFolder: false, isCollapsed: false))
            tree(recent.map { ($0, Substring($0.name)) }, depth: 1, inRecent: true)
        }
        // Favourites lead their group under their full name, out of their folder: one branch, one place.
        func branches(_ refs: [BranchRef]) {
            let parts = favouritesFirst(refs)
            for ref in parts.favourites {
                slots.append(.branch(ref, depth: 1, title: ref.name, inRecent: false))
            }
            let copies = parts.others.filter { Self.isCopyBranch($0, agents: agents) }
            let mine = parts.others.filter { !Self.isCopyBranch($0, agents: agents) }
            tree(mine.map { ($0, Substring($0.name)) }, depth: 1)
            slots += copies.map { Slot.searchOnly($0, depth: 1) }
        }
        if !locals.isEmpty {
            slots.append(.group(title: "Local", depth: 0, isFolder: false, isCollapsed: true))
            branches(locals)
        }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        if !remotes.isEmpty {
            slots.append(.group(title: "Remote", depth: 0, isFolder: false, isCollapsed: true))
            // `origin/feature/bots` is `feature/bots` in the `origin` folder.
            branches(remotes)
        }
        return slots
    }

    /// True for the branch of an agent's copy (``AgentRegistry/isCopyBranch(_:)``), local or on a remote.
    static func isCopyBranch(_ ref: BranchRef, agents: AgentRegistry) -> Bool {
        guard ref.kind == .remote else { return agents.isCopyBranch(ref.name) }
        guard let slash = ref.name.firstIndex(of: "/") else { return false }
        return agents.isCopyBranch(String(ref.name[ref.name.index(after: slash)...]))
    }
}
