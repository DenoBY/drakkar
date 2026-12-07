import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the inner tab strip; the × of a tab is the one of the editor's file tabs, so every
/// tab closes the same way; the window of a host's log draws its one tab with them too.
enum StripMetrics {
    /// Split buttons: 32×28.
    static let splitWidth = Scale.length(32)
    static let button = Scale.length(28)
    /// The "+" button: 28×26, 4 points after the last tab.
    static let newHeight = Scale.length(26)
    static let newGap = Scale.length(4)
    static let icon: CGFloat = 13
    /// After "+" of a strip that scrolls, before the split buttons; the ▾ before it is 26 tall,
    /// as "+".
    static let overflowTrailing = Scale.length(2)
    /// A tab: `padding: 0 14px`, glyph column 14 points.
    static let tabPadding = Scale.length(14)
    static let glyphColumn = Scale.length(14)
    /// The longest a tab's name gets before it ends in "…": a long agent title would take the strip from the others.
    static let nameMaxWidth = Scale.length(160)
    /// The rename field inside a tab.
    static let renameMinWidth = Scale.length(180)
    static let renameHeight = Scale.length(24)
    static let renamePull = Scale.length(4)
    static let renameRight = Scale.length(10)
    /// The × of a tab: a 20-point button with a 12-point icon, 6 after the name, 8 from the
    /// right edge (`padding: 0 8px 0 14px; gap: 6px`, as the editor's file tab).
    static let closeButton: CGFloat = 20
    static let closeIcon: CGFloat = 12
    static let closeGap = Scale.length(6)
    static let closeRightPadding = Scale.length(8)
    /// How long the other tabs take to slide aside for a dragged one, and the dropped one to settle,
    /// as a browser's tab strip does.
    static let slideDuration: TimeInterval = 0.15
    /// A tab pulled past the edge of its group goes this share of the way the mouse goes, and at
    /// most `resistanceLimit` points: it shows there is nowhere to go and springs back on release.
    static let resistance: CGFloat = 0.3
    static let resistanceLimit: CGFloat = 24
}

/// A tab being dragged along the strip to a new place.
private struct TabDrag {
    let tab: TabModel
    /// Where along the tab the mouse holds it.
    let grip: CGFloat
    /// The tab's place in the strip when the drag began, where Esc returns it.
    let origin: Int
    /// The left edge of the dragged tab, following the mouse.
    var x: CGFloat
    /// The place in the strip it would drop at.
    var target: Int
}

/// A tab just dropped and where every tab was seen as it was let go, for the slide into their places.
private struct TabLanding {
    let tab: TabModel
    let shown: [UUID: CGFloat]
}

/// The tabs of a project above its panes: tab buttons, "+" for a new tab and split buttons.
package final class TabStripView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    /// Tells × and Close tab what runs in the tabs' terminals.
    private let pool: TerminalPool
    private var tabButtons: [TabButton] = []
    /// The tabs the buttons show, of every place of the project's tab.
    private var strip = PlaceStrip(tabs: [])
    /// The tabs, scrolled sideways when they do not fit.
    private let scroller = TabScroller()
    private let overflowLine = Surface(background: Theme.Color.borderDivider)
    private let overflowButton = TabOverflowButton()
    private var reveal = RevealTrigger<UUID>()
    private let newButton = ChromeButton(icon: .plus, style: .toolbar)
    private let splitRightButton = ChromeButton(icon: .splitRight, style: .toolbar)
    private let splitDownButton = ChromeButton(icon: .splitDown, style: .toolbar)
    private var draggedPane: PaneModel?
    private var paneDrop: PaneDrop = .none
    /// The tab a dragged pane rests on and how far its wait to open has gone, from 0 to 1.
    private var hoverProgress: (tab: UUID, fraction: CGFloat)?
    private let dropMarker = PaneDropMarker()
    private var tabDrag: TabDrag?
    private var landing: TabLanding?
    private var loop: ObservationLoop?

    init(project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.project = project
        self.pool = pool
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        newButton.iconSize = StripMetrics.icon
        newButton.onPress = { [weak self] in self?.showNewTabMenu() }
        splitRightButton.onPress = { [weak self] in self?.showSplitMenu(.sideBySide) }
        splitDownButton.onPress = { [weak self] in self?.showSplitMenu(.stacked) }
        overflowButton.onPress = { [weak self] in self?.showAllTabsMenu() }
        scroller.onScroll = { [weak self] in self?.needsLayout = true }
        // Over the strip, not inside the scroller, which would cut the marker at its edges.
        [scroller, overflowLine, overflowButton, newButton, splitRightButton, splitDownButton, dropMarker]
            .forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        // The tabs of every place of the project's tab; those of this one act here, the others show their place.
        strip = project.strip
        // The buttons are made again on every change, a status of any agent too: what the rename
        // field holds goes over to the new one, read before the old field leaves the window.
        let renamed = tabButtons.lazy.compactMap { button in button.renameDraft.map { (tab: button.tab, draft: $0) } }
            .first
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons = strip.tabs.map { entry in
            let tab = entry.tab
            let isOwn = entry.store === project
            let button = TabButton(
                tab: tab,
                project: entry.store,
                hooks: hooks,
                isSelected: isOwn && project.activeTabID == tab.id,
                renameDraft: renamed?.tab === tab ? renamed?.draft : nil
            )
            if isOwn {
                button.onSelect = { [weak project] in project?.activate(tab) }
                // A file's tab has no menu: × closes it, and it neither splits nor takes a pane.
                if !tab.isFile { button.onMenu = { [weak self] point in self?.showTabMenu(for: tab, at: point) } }
                button.onClose = { [weak self] in self?.close(tab) }
                button.onPress = { [weak self] event in self?.trackPress(on: tab, from: event) }
            } else {
                wireOtherPlace(button, store: entry.store)
            }
            scroller.addSubview(button)
            return button
        }
        let keymap = project.app?.settings.keymap ?? [:]
        let folder = ": a shell or \(AgentKind.defaultAgent.name) in this tab's folder"
        newButton.toolTip = Keymap.tip("New tab", command: "newTab", in: keymap)
        splitRightButton.toolTip = Keymap.tip("Split right", command: "splitr", in: keymap) + folder
        splitDownButton.toolTip = Keymap.tip("Split down", command: "splitd", in: keymap) + folder
        let hasPanes = project.activeTab?.content == .panes && project.activeTab?.retirement == nil
        splitRightButton.isEnabled = hasPanes
        splitDownButton.isEnabled = hasPanes
        let showsFile = project.activeTab?.isFile == true
        splitRightButton.isHidden = showsFile
        splitDownButton.isHidden = showsFile
        applyPaneDrag()
        if let raised = tabDrag?.tab ?? landing?.tab, let button = tabButtons.first(where: { $0.tab === raised }) {
            // Above the others it slides over; the buttons are made again on every change.
            scroller.addSubview(button)
        }
        needsLayout = true
    }

    // MARK: - Dragging a tab

    /// Follows a press on a tab: a move of more than a few points along the strip drags the tab.
    ///
    /// It goes to a new place in its group, Esc puts it back; past the group's edge it pulls stiffly
    /// and springs back, a tab alone in its group too. A press that does not move is the click that
    /// already selected it.
    ///
    /// The press is kept in window coordinates: the strip may scroll the pressed tab into view under it.
    private func trackPress(on tab: TabModel, from mouseDown: NSEvent) {
        guard let window, tabDrag == nil else { return }
        let press = mouseDown.locationInWindow.x
        var mouse = press
        var lastEdgeStep = Date.distantPast
        let stepEdge = { [weak self] in
            lastEdgeStep = Date()
            self?.followEdge(mouse)
        }
        // A loop of its own, as the pane drag: the strip is the whole drop target and Esc must cancel.
        while true {
            // While a tab is dragged the loop wakes every frame, so a tab held at a cut edge keeps
            // the strip moving.
            let wake = tabDrag == nil ? Date.distantFuture : Date(timeIntervalSinceNow: TabOverflowMetrics.edgeFrame)
            guard
                let event = window.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                    until: wake,
                    inMode: .eventTracking,
                    dequeue: true
                )
            else {
                stepEdge()
                continue
            }
            if event.type == .leftMouseDragged { mouse = event.locationInWindow.x }
            if handle(event, pressing: tab, at: press) { return }
            // A mouse moving at the edge sends events faster than the loop wakes: one step a frame.
            if event.type == .leftMouseDragged, -lastEdgeStep.timeIntervalSinceNow >= TabOverflowMetrics.edgeFrame {
                stepEdge()
            }
        }
    }

    /// Handles one event of a press on `tab` that began at window x `press`; true when the press is over.
    private func handle(_ event: NSEvent, pressing tab: TabModel, at press: CGFloat) -> Bool {
        let x = contentX(ofWindowX: event.locationInWindow.x)
        switch event.type {
        case .leftMouseDragged:
            if tabDrag == nil, abs(event.locationInWindow.x - press) > PaneDragMetrics.threshold {
                beginTabDrag(of: tab, pressedAt: contentX(ofWindowX: press))
            }
            if tabDrag != nil { followTabDrag(to: x) }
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

    /// Where window x `x` falls along the tabs, the strip's scroll included.
    private func contentX(ofWindowX x: CGFloat) -> CGFloat {
        scroller.convert(NSPoint(x: x, y: 0), from: nil).x
    }

    /// Moves the strip while the dragged tab is held at a cut edge, the mouse at window x `mouse`,
    /// and keeps the tab under the mouse.
    private func followEdge(_ mouse: CGFloat) {
        // A tab alone in its group has nowhere to go: the strip stays.
        guard let drag = tabDrag, let span = strip.span(of: drag.tab), span.count > 1
        else { return }
        let visible = contentX(ofWindowX: mouse) - scroller.bounds.minX
        let zone = TabOverflowMetrics.edgeZone
        let step: CGFloat =
            if visible < zone {
                -TabOverflowMetrics.edgeStep
            } else if visible > scroller.bounds.width - zone {
                TabOverflowMetrics.edgeStep
            } else {
                0
            }
        guard step != 0, scroller.scroll(by: step) else { return }
        followTabDrag(to: contentX(ofWindowX: mouse))
    }

    /// Starts dragging `tab`; `x` is where it was pressed along the tabs.
    private func beginTabDrag(of tab: TabModel, pressedAt x: CGFloat) {
        guard let index = tabButtons.firstIndex(where: { $0.tab === tab }) else { return }
        let frame = tabButtons[index].frame
        let grip = min(max(0, x - frame.minX), frame.width)
        tabDrag = TabDrag(tab: tab, grip: grip, origin: index, x: frame.minX, target: index)
        scroller.addSubview(tabButtons[index])
    }

    /// Moves the dragged tab under the mouse at `x`, within its group and stiffly past its edge, and
    /// slides the others aside when the place it would drop at changes.
    private func followTabDrag(to x: CGFloat) {
        guard var drag = tabDrag, let span = strip.span(of: drag.tab), span.upperBound < tabButtons.count,
            let index = tabButtons.firstIndex(where: { $0.tab === drag.tab })
        else { return }
        let natural = naturalTabFrames()
        let width = natural[index].width
        let lowest = natural[span.lowerBound].minX
        let highest = natural[span.upperBound].maxX - width
        let inGroup = min(max(x - drag.grip, lowest), max(lowest, highest))
        // Over the neighbours past the group's edge, but not past the strip's own edges, which cut it.
        let stripEnd = max(0, (natural.last?.maxX ?? 0) - width)
        drag.x = min(max(inGroup + Self.resistance(to: x - drag.grip - inGroup), 0), stripEnd)
        // The dragged tab passes another once its middle is past the middle of the room both take.
        var start = lowest
        var target = span.lowerBound
        for other in span where other != index {
            let otherWidth = natural[other].width
            if inGroup + width / 2 > start + (otherWidth + width) / 2 { target += 1 }
            start += otherWidth
        }
        let moved = target != drag.target
        drag.target = target
        tabDrag = drag
        placeTabs(animated: moved)
    }

    /// How far a tab pulled `overshoot` points past the edge of its group goes, signed as the pull.
    static func resistance(to overshoot: CGFloat) -> CGFloat {
        let pull = min(abs(overshoot) * StripMetrics.resistance, StripMetrics.resistanceLimit)
        return overshoot < 0 ? -pull : pull
    }

    /// Ends the drag at once: the new order goes to the project and the tabs take their places, the
    /// dropped one where it is dropped or back where it was; they only look as if they slide there.
    ///
    /// Nothing waits for the slide: in a window off the current Space or on a sleeping display its
    /// animation never runs.
    private func settleTabDrag(commit: Bool) {
        guard let drag = tabDrag else { return }
        landing = TabLanding(
            tab: drag.tab,
            shown: Dictionary(uniqueKeysWithValues: tabButtons.map { ($0.tab.id, $0.frame.minX) })
        )
        tabDrag = nil
        strip.move(drag.tab, to: commit ? drag.target : drag.origin)
        // The buttons in the new order and in their places now, not on the next turns.
        loop?.renderNow()
        layoutSubtreeIfNeeded()
    }

    /// Slides the tabs of a drag that just ended from where they were seen into their places, where
    /// their frames already are.
    private func slideLandedTabs() {
        guard let landing else { return }
        self.landing = nil
        for button in tabButtons {
            guard let shown = landing.shown[button.tab.id], shown != button.frame.minX else { continue }
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.isAdditive = true
            slide.fromValue = shown - button.frame.minX
            slide.toValue = 0
            slide.duration = StripMetrics.slideDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            button.layer?.add(slide, forKey: "slide")
        }
    }

    /// Lays the tabs out for the drag; the others slide when `animated`.
    private func placeTabs(animated: Bool) {
        let frames = tabFrames()
        for (button, frame) in zip(tabButtons, frames) where button.frame != frame {
            if animated, button.tab !== tabDrag?.tab {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = StripMetrics.slideDuration
                    button.animator().frame = frame
                }
            } else {
                button.frame = frame
            }
        }
    }

    /// Frames of the tab buttons as the strip lays them out, one after another, each as wide as
    /// its name needs: a strip they do not fit scrolls.
    private func naturalTabFrames() -> [NSRect] {
        let height = bounds.height - 1
        var x: CGFloat = 0
        return tabButtons.map { button in
            let width = button.fittingWidth
            defer { x += width }
            return NSRect(x: x, y: 0, width: width, height: height)
        }
    }

    /// Frames of the tab buttons: during a drag the dragged one where the mouse holds it and the others
    /// in order around its place.
    private func tabFrames() -> [NSRect] {
        let natural = naturalTabFrames()
        guard let drag = tabDrag, let index = tabButtons.firstIndex(where: { $0.tab === drag.tab }),
            drag.target < natural.count
        else { return natural }
        var order = Array(natural.indices)
        order.remove(at: index)
        order.insert(index, at: drag.target)
        var frames = natural
        var x: CGFloat = 0
        for slot in order {
            frames[slot].origin.x = x
            x += natural[slot].width
        }
        frames[index].origin.x = drag.x
        return frames
    }

    /// Previews a drag of `tab` moved `offset` points along the strip from its place, for the window
    /// harness and scenarios; a preview of the same tab goes on with its drag.
    package func previewTabDrag(of tab: TabModel, by offset: CGFloat) {
        layoutSubtreeIfNeeded()
        guard let index = tabButtons.firstIndex(where: { $0.tab === tab }) else { return }
        let x = naturalTabFrames()[index].midX
        if tabDrag?.tab !== tab { beginTabDrag(of: tab, pressedAt: x) }
        followTabDrag(to: x + offset)
    }

    /// Lets go of a previewed drag as Esc does: the tab slides back to its place.
    package func cancelTabDrag() {
        settleTabDrag(commit: false)
    }

    // MARK: - Dragging a pane

    /// Starts showing what a dragged pane can drop on: tabs that do not take it fade.
    func beginPaneDrag(_ pane: PaneModel) {
        draggedPane = pane
        paneDrop = .none
        applyPaneDrag()
    }

    /// Lights the gap or tab of `drop`.
    func showPaneDrop(_ drop: PaneDrop) {
        guard drop != paneDrop else { return }
        paneDrop = drop
        applyPaneDrag()
        needsLayout = true
    }

    /// Back to the plain strip.
    func endPaneDrag() {
        draggedPane = nil
        paneDrop = .none
        hoverProgress = nil
        applyPaneDrag()
    }

    /// Fills the bar along the bottom of the tab a dragged pane rests on, `fraction` of the wait to
    /// open it; `nil` hides it.
    func showHoverProgress(_ progress: (tab: UUID, fraction: CGFloat)?) {
        hoverProgress = progress
        applyPaneDrag()
    }

    /// Where the dragged pane would go if dropped at `windowPoint`.
    ///
    /// Near the edge between two tabs it is a new tab there, when one of the two is a tab of the
    /// pane's copy and the pane is not alone in its tab (a lone pane is a tab already). Over a tab
    /// it is that tab's right half, if the tab is of the same copy; over its own tab nothing.
    func paneDrop(at windowPoint: NSPoint) -> PaneDrop {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else { return .none }
        let point = convert(windowPoint, from: nil)
        // Over the tabs, or "+" right after them; the ▾ of a strip that scrolls takes nothing.
        let reach = scroller.overflows ? scroller.frame.maxX : newButton.frame.maxX
        guard point.y >= 0, point.y <= bounds.height, point.x <= reach else { return .none }
        let x = contentX(ofWindowX: windowPoint.x)
        if source.orderedPanes.count > 1, let gap = gap(at: x, source: source, project: project) {
            return gap
        }
        guard let button = tabButtons.first(where: { $0.frame.minX <= x && x < $0.frame.maxX }),
            button.tab !== source
        else { return .none }
        return project.canMove(pane, to: .tab(button.tab.id)) ? .tab(button.tab.id) : .refused(button.tab.id)
    }

    /// The middle of a tab's button, or of the edge after it, in window coordinates.
    func windowPoint(of tab: TabModel, edgeAfter: Bool) -> NSPoint? {
        guard let button = tabButtons.first(where: { $0.tab === tab }) else { return nil }
        let x = edgeAfter ? button.frame.maxX : button.frame.midX
        return scroller.convert(NSPoint(x: x, y: button.frame.midY), to: nil)
    }

    private func gap(at x: CGFloat, source: TabModel, project: ProjectStore) -> PaneDrop? {
        let edges = [0] + tabButtons.map(\.frame.maxX)
        let reach = PaneDragMetrics.gapReach
        for (index, edge) in edges.enumerated() {
            // After the last tab the gap reaches to the end of "+", while "+" is right after it.
            let reachesNew = index == edges.count - 1 && !scroller.overflows
            let after = reachesNew ? max(reach, newButton.frame.maxX - edge) : reach
            guard x >= edge - reach, x <= edge + after else { continue }
            let left = index > 0 ? PaneDestination.newTabAfter(tabButtons[index - 1].tab.id) : nil
            let right = index < tabButtons.count ? PaneDestination.newTabBefore(tabButtons[index].tab.id) : nil
            let place = [left, right].compactMap(\.self).first { destination in
                draggedPane.map { project.canMove($0, to: destination) } ?? false
            }
            if let place { return .newTab(place, x: edge) }
        }
        return nil
    }

    private func applyPaneDrag() {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else {
            for button in tabButtons {
                button.alphaValue = 1
                button.isDropTarget = false
                button.hoverFraction = nil
            }
            dropMarker.isHidden = true
            return
        }
        let alone = source.orderedPanes.count == 1
        for button in tabButtons {
            let tab = button.tab
            // A lone pane's tab closes when the pane goes, so it fades with the tabs that take nothing.
            let fades = tab === source ? alone : !project.canMove(pane, to: .tab(tab.id))
            button.alphaValue = fades ? PaneDragMetrics.fadedAlpha : 1
            button.isDropTarget = paneDrop == .tab(tab.id)
            button.hoverFraction = hoverProgress?.tab == tab.id ? hoverProgress?.fraction : nil
        }
        placeDropMarker()
    }

    /// Puts the marker of a new-tab drop at its edge between tabs; an edge scrolled out of sight
    /// shows none.
    private func placeDropMarker() {
        guard case .newTab(_, let edge) = paneDrop else {
            dropMarker.isHidden = true
            return
        }
        // Half a point of slack, as for tabs out of sight.
        let visible = edge >= scroller.offset - 0.5 && edge <= scroller.offset + scroller.bounds.width + 0.5
        dropMarker.isHidden = !visible
        dropMarker.frame = PaneDropMarker.frame(
            at: scroller.frame.minX + edge - scroller.offset,
            height: bounds.height - 1
        )
    }

    /// The left edge of the split buttons, where the room for tabs and "+" ends.
    private var tabsRight: CGFloat {
        bounds.width - DesignTokens.Space.s8 - 2 * (StripMetrics.splitWidth + DesignTokens.Space.s2)
    }

    override package func layout() {
        super.layout()
        typealias Dims = StripMetrics
        // The bottom divider is not part of the strip.
        let height = bounds.height - 1
        let buttonTop = (height - Dims.button) / 2
        var right = bounds.width - DesignTokens.Space.s8
        for button in [splitDownButton, splitRightButton] {
            button.frame = NSRect(x: right - Dims.splitWidth, y: buttonTop, width: Dims.splitWidth, height: Dims.button)
            right -= Dims.splitWidth + DesignTokens.Space.s2
        }
        let frames = tabFrames()
        for (button, frame) in zip(tabButtons, frames) { button.frame = frame }
        let natural = naturalTabFrames()
        let content = natural.last?.maxX ?? 0
        if content + Dims.newGap + Dims.button <= tabsRight {
            scroller.place(NSRect(x: 0, y: 0, width: content, height: height), content: content, offset: 0)
            newButton.frame = NSRect(
                x: content + Dims.newGap,
                y: (height - Dims.newHeight) / 2,
                width: Dims.button,
                height: Dims.newHeight
            )
            overflowLine.isHidden = true
            overflowButton.isHidden = true
            if bounds.width > 0 {
                let span = activeTabIndex.map { natural[$0].minX...natural[$0].maxX }
                reveal.done(id: project?.activeTabID, span: span, room: tabsRight)
            }
        } else {
            layoutOverflow(natural: natural, height: height)
        }
        placeDropMarker()
        slideLandedTabs()
    }

    private var activeTabIndex: Int? {
        let activeID = project?.activeTabID
        return tabButtons.firstIndex { $0.tab.id == activeID }
    }

    /// Scrolls the active tab into view on the next layout, though it stays the active one.
    private func revealActive() {
        reveal.reset()
        needsLayout = true
    }

    /// Lays out a strip whose tabs do not fit: they scroll up to a line, then come ▾ and "+".
    private func layoutOverflow(natural: [NSRect], height: CGFloat) {
        typealias Dims = StripMetrics
        let activeID = project?.activeTabID
        let active = activeTabIndex
        let spans = natural.map { $0.minX...$0.maxX }
        let activeSpan = active.map { spans[$0] }
        let reveals = reveal.isDue(id: activeID, span: activeSpan, room: tabsRight) && tabDrag == nil
        func viewport(withDot: Bool) -> CGFloat {
            tabsRight
                - (1 + TabOverflowMetrics.leadingPadding + TabOverflowButton.width(withDot: withDot)
                    + TabOverflowMetrics.gap + Dims.button + Dims.overflowTrailing)
        }
        let content = spans.last?.upperBound ?? 0
        let row = StripScroll.Row(spans: spans, content: content, statuses: tabButtons.map(\.tab.status))
        let fit = row.fit(
            offset: scroller.offset,
            revealing: reveals ? active : nil,
            viewports: (viewport(withDot: false), viewport(withDot: true))
        )
        scroller.place(
            NSRect(x: 0, y: 0, width: fit.viewport, height: height),
            content: content,
            offset: fit.offset
        )
        if reveals, fit.viewport > 0 { reveal.done(id: activeID, span: activeSpan, room: tabsRight) }
        overflowLine.isHidden = false
        overflowButton.isHidden = false
        overflowButton.show(status: fit.status)
        overflowButton.toolTip = StripScroll.hint(noun: "tabs", hidden: fit.hidden.count, statuses: fit.hiddenStatuses)
        let x = scroller.frame.maxX
        overflowLine.frame = NSRect(x: x, y: 0, width: 1, height: height)
        let buttonY = (height - Dims.newHeight) / 2
        overflowButton.frame = NSRect(
            x: x + 1 + TabOverflowMetrics.leadingPadding,
            y: buttonY,
            width: overflowButton.fittingWidth,
            height: Dims.newHeight
        )
        newButton.frame = NSRect(
            x: overflowButton.frame.maxX + TabOverflowMetrics.gap,
            y: buttonY,
            width: Dims.button,
            height: Dims.newHeight
        )
    }

    // MARK: - Menus

    private func placeName(_ project: ProjectStore) -> (String, Icon) {
        project.repository.isGit ? ("IN YOUR BRANCH", .branch) : ("IN THIS FOLDER", .folder)
    }

    /// The rows of the agents and Shell in the "+" and split menus; `1`, `2`… pick them, as shown on the
    /// right and as in the menu of a row without tabs.
    ///
    /// The menus open with no row lit; ↵ opens a shell (`isReturnDefault`).
    static func agentRows(pick: @escaping (AgentKind) -> Void) -> [MenuEntry] {
        (AgentKind.agents + [.shell]).enumerated().map { index, kind in
            let key = Character(String(index + 1))
            var item = MenuItem(kind.name.capitalized, glyph: kind.mark, key: String(key)) { pick(kind) }
            item.iconColor = kind.markColor
            item.accessKey = key
            item.isReturnDefault = !kind.isAgent
            return .item(item)
        }
    }

    func showNewTabMenu() {
        guard let project, let window else { return }
        let entries: [MenuEntry]
        if let machines = newTabSections(of: project) {
            entries = NewTabMenu.entries(machines.sections, order: machines.order)
        } else {
            let (title, icon) = placeName(project)
            let place = project.repository.isGit ? project.mainName : project.project.name
            let rows = Self.agentRows { [weak project] kind in project?.newTab(kind) }
            entries = [.header(title, trailingIcon: icon, trailing: place)] + rows
        }
        let menu = PopupMenu(entries, width: Metrics.newTabMenuWidth)
        newButton.isOn = true
        let anchor = newButton.convert(newButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.newButton.isOn = false }
    }

    /// The machines of the "+" menu of `project` and their order in Settings › Machines; `nil` while the project
    /// lives only on this Mac, as then the menu has no machines.
    private func newTabSections(of project: ProjectStore) -> (sections: [NewTabSection], order: [String])? {
        let places = project.placeGroup
        guard let marks = hooks.machines, places.contains(where: \.isServerPlace) else { return nil }
        let sections = places.map { store in
            let root = store.project.root.path
            return NewTabSection(
                machine: marks.machineName(of: .branch(root)),
                branch: store.repository.isGit ? store.mainName : store.project.name,
                icon: store.repository.isGit ? .branch : .folder,
                refusal: marks.offline(place: root)?.refusal,
                isHere: store === project
            ) { [weak store] kind in
                // As New … tab of a row without tabs: the place shown, the tab in front.
                guard let store else { return }
                store.openNewTab(kind, in: store.main)
            }
        }
        return (sections, marks.machines.all.map(\.name))
    }

    func showSplitMenu(_ axis: SplitAxis) {
        guard let project, let window, let tab = project.activeTab, tab.content == .panes, tab.retirement == nil
        else { return }
        let button = axis == .sideBySide ? splitRightButton : splitDownButton
        let workspace = project.workspace(of: tab)
        let place = workspace.isMain ? project.mainName : workspace.name
        let rows = Self.agentRows { [weak project] kind in project?.split(axis, kind: kind, in: tab) }
        let title = axis == .sideBySide ? "SPLIT RIGHT" : "SPLIT DOWN"
        let icon: Icon = project.repository.isGit ? .branch : .folder
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place)] + rows,
            width: Metrics.rowMenuWidth
        )
        button.isOn = true
        let anchor = button.convert(button.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowTrailing) { [weak button] in button?.isOn = false }
    }

    /// A row of the ▾ of a strip that scrolls; the mouse, ↑↓ and ↵ pick it, a digit does not.
    static func allTabsRow(_ title: String, isCurrent: Bool, pick: @escaping () -> Void) -> MenuItem {
        var item = MenuItem(title, action: pick)
        item.isCurrent = isCurrent
        return item
    }

    /// The ▾ of a strip that scrolls: every tab in strip order, the active one highlighted.
    package func showAllTabsMenu() {
        guard let project, let window else { return }
        var entries: [MenuEntry] = [.header("TABS", trailing: project.project.name)]
        for entry in strip.tabs {
            let tab = entry.tab
            let pick = { [weak self, weak project, weak store = entry.store, weak tab] in
                guard let project, let store, let tab else { return }
                project.activate(PlaceTab(store: store, tab: tab))
                // ↵ right away picks the active tab, which the wheel may have taken out of sight.
                self?.revealActive()
            }
            let isCurrent = entry.store === project && tab.id == project.activeTabID
            var item = Self.allTabsRow(entry.store.title(of: tab), isCurrent: isCurrent, pick: pick)
            if let mark = TabMachineMark(of: entry.store, marks: hooks.machines) {
                item.titleCount = (mark.text, mark.color)
                item.hint = mark.tip
            }
            if tab.isFile, let files = entry.store.files, let document = files.document(id: tab.id) {
                let content = FileIconContent(fileName: document.name)
                item.makeLeading = {
                    FileIconView(content, outlineSize: FilesMetrics.tabIcon, outlineColor: Theme.Color.textBody)
                }
                item.titleDot = document.isDirty ? .quiet : nil
                let copy = FileTabLook.copyName(of: document, in: files)
                item.detail = copy.isEmpty ? nil : copy
                item.monoDetail = true
                entries.append(.item(item))
                continue
            }
            if let file = tab.commitFile {
                item.makeLeading = {
                    FileIconView(
                        FileIconContent(fileName: file.name),
                        outlineSize: FilesMetrics.tabIcon,
                        outlineColor: Theme.Color.textBody
                    )
                }
                item.detail = file.shortHash
                item.monoDetail = true
                entries.append(.item(item))
                continue
            }
            switch tab.content {
            case .custom(let content):
                item.glyph = content.glyph
                item.iconColor = Theme.Color.textMuted
            case .panes:
                item.glyph = tab.primaryKind.mark
                item.iconColor = tab.primaryKind.markColor
            }
            // The ring of an unseen event stays on the strip's tab.
            item.titleDot = tab.agentPane == nil ? nil : tab.status.dotStyle
            let panes = tab.orderedPanes.count
            item.detail = panes > 1 ? "\(panes) panes" : nil
            entries.append(.item(item))
        }
        overflowButton.isOn = true
        let anchor = overflowButton.convert(overflowButton.bounds, to: nil)
        PopupMenu(entries, width: Metrics.allTabsMenuWidth)
            .show(in: window, anchor: anchor, placement: .belowTrailing) { [weak self] in
                self?.overflowButton.isOn = false
            }
    }

    /// × on a tab and Close tab: asks first when its agent is busy or programs run in it, a server's as its host tells.
    private func close(_ tab: TabModel) {
        guard let project else { return }
        pool.closeTab(tab, in: project)
    }

    /// Wires the button of a tab of another place of the project's tab, `store`: a click shows that place with the
    /// tab in front, a right click shows the place and opens the tab's menu there, × closes it where it is.
    ///
    /// A press does not drag it: the strip that drags it is that place's, on screen once the click showed it.
    private func wireOtherPlace(_ button: TabButton, store: ProjectStore) {
        let tab = button.tab
        button.onSelect = { [weak project, weak store] in
            guard let project, let store else { return }
            project.activate(PlaceTab(store: store, tab: tab))
        }
        button.onMenu = { [weak self, weak store] point in
            guard let self, let store else { return }
            self.project?.showPlace(store)
            guard let root = self.window?.contentView else { return }
            Self.whenShown(store, in: root) { [weak store] strip in
                // The place may have closed the tab, or the user shown another place, while its view came up.
                guard let store, store.tabStore.shownStore === store, store.openTabs.contains(where: { $0 === tab })
                else { return }
                strip.showTabMenu(for: tab, at: point)
            }
        }
        button.onClose = { [weak self, weak store] in
            guard let self, let store else { return }
            self.pool.closeTab(tab, in: store) { [weak self, weak store] in
                // The window asks the questions of the place it shows.
                guard let store, store.dialog != nil else { return }
                self?.project?.showPlace(store)
            }
        }
    }

    /// Hands the strip of `store` under `root`, a window's content, `action` once the window shows it: at once for the
    /// place shown, after its view comes up for another place of the project's tab.
    static func whenShown(_ store: ProjectStore, in root: NSView, then action: @escaping (TabStripView) -> Void) {
        // The window shows the place's view as it lays out: at once when it can, else on one of its next passes.
        root.layoutSubtreeIfNeeded()
        if let strip = Self.shownStrip(of: store, in: root) {
            action(strip)
            return
        }
        Task { @MainActor [weak root, weak store] in
            for _ in 0..<Self.placePasses {
                try? await Task.sleep(for: .milliseconds(16))
                guard let root, let store else { return }
                if let strip = Self.shownStrip(of: store, in: root) {
                    action(strip)
                    return
                }
            }
        }
    }

    /// How many passes of the window a right click on another place's tab waits for that place's strip.
    private static let placePasses = 30

    /// The strip of `store` under `view` once it is on screen.
    private static func shownStrip(of store: ProjectStore, in view: NSView) -> TabStripView? {
        if let strip = view as? TabStripView, strip.project === store {
            return strip.isHiddenOrHasHiddenAncestor ? nil : strip
        }
        for subview in view.subviews {
            if let found = shownStrip(of: store, in: subview) { return found }
        }
        return nil
    }

    /// The menu of a tab of this strip's place at `point`, from its button or its row in the sidebar: Rename tab…
    /// edits the name where the menu came from, `rename`.
    func showTabMenu(for tab: TabModel, at point: NSPoint, rename target: RenameTarget? = nil) {
        guard let project, let window else { return }
        let isWorkspace = !project.workspace(of: tab).isMain
        var rename = MenuItem(
            "Rename tab…",
            icon: .pencil,
            hint: isWorkspace ? "Only the tab title; the workspace keeps its name" : nil
        ) { [weak project] in project?.beginRename(target ?? .tab(tab.id)) }
        rename.iconColor = Theme.Color.textBody
        let right = MenuItem("Split right", icon: .splitRight) { [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.sideBySide)
        }
        let down = MenuItem("Split down", icon: .splitDown) { [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.stacked)
        }
        let programs =
            project.askBeforeClosingRunningPane
            ? project.runningPrograms(in: tab, foregrounds: pool.foregrounds(in: [tab])) : nil
        let closeHint =
            if tab.isBusy {
                "Asks first: its agent is busy"
            } else if let programs {
                "Asks first: \(RunningPrograms.phrase(programs)) \(programs.count == 1 ? "is" : "are") running"
            } else if isWorkspace {
                "The workspace stays in the sidebar; click it to continue a session or open a new tab"
            } else {
                "Closes without asking"
            }
        // Close pane's key closes the focused pane of the tab in front: this tab only when it is that tab
        // and has one pane.
        let keyClosesTab = project.activeTab === tab && tab.orderedPanes.count == 1
        let closeKey = keyClosesTab ? Keymap.keys(ofCommand: "closep", in: project.app?.settings.keymap ?? [:]) : nil
        let close = MenuItem("Close tab", icon: .close, key: closeKey, hint: closeHint) { [weak self] in
            self?.close(tab)
        }
        let others = MenuItem("Close other tabs", icon: .closeOthers) { [weak self] in
            guard let self, let project = self.project else { return }
            self.pool.closeOtherTabs(than: tab, in: project)
        }
        let entries: [MenuEntry] =
            [
                .header(
                    "TAB",
                    trailingGlyph: tab.primaryKind.mark,
                    glyphColor: tab.primaryKind.markColor,
                    trailing: project.title(of: tab)
                ),
                .item(rename),
            ]
            // A retired tab's folder is gone: no split there.
            + (tab.retirement == nil ? [.item(right), .item(down)] : [])
            + [.divider, .item(close), .item(others)]
        let menu = PopupMenu(entries, width: Metrics.tabMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }
}

/// The text and selection of a rename field, for the field that takes its place.
struct RenameDraft: Equatable {
    let text: String
    /// The selection, while the field had the keyboard.
    let selection: NSRange?

    /// A rename that begins: the whole name selected.
    static func selectingAll(of text: String) -> RenameDraft {
        RenameDraft(text: text, selection: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Puts the text into `field`; focus and selection too when the old field had them, so a field
    /// left for another view does not take the keyboard back.
    func restore(into field: NSTextField) {
        field.stringValue = text
        guard let selection, field.window?.makeFirstResponder(field) == true else { return }
        field.currentEditor()?.selectedRange = selection
    }
}

extension RenameDraft {
    init(of field: NSTextField) {
        self.init(text: field.stringValue, selection: field.currentEditor()?.selectedRange)
    }
}

/// One tab of the strip: glyph, name, status dot, pane count, and × on the active tab or under the
/// mouse (an unsaved file's dot in its place until the pointer is on it); an inline field while renamed.
private final class TabButton: Surface {
    var onSelect: (() -> Void)?
    var onMenu: ((NSPoint) -> Void)?
    /// The × or a middle click: closes the tab as its menu's Close tab does.
    var onClose: (() -> Void)?
    /// A press that selected the tab; the strip follows it to drag the tab.
    var onPress: ((NSEvent) -> Void)?
    let tab: TabModel
    private weak var project: ProjectStore?
    private let icon: NSView
    private let name: TextLabel
    /// `· dev-1` after the name of a tab open on a server, as the branch button writes it; empty on this Mac.
    private let machine = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count: TextLabel
    private let accentLine = Surface(background: Theme.Color.accent)
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private var renameField: FieldBox?
    private let isSelected: Bool
    /// Lit while a dragged pane would go into this tab: the selected fill with an accent edge.
    var isDropTarget = false {
        didSet {
            guard isDropTarget != oldValue else { return }
            background = isDropTarget ? Theme.Color.surfaceSelected : (isSelected ? Theme.Color.surfaceTerminal : nil)
            border = isDropTarget ? Theme.Color.accent : nil
        }
    }
    /// How far a dragged pane's wait to open this tab has gone, as a bar filling along the bottom.
    var hoverFraction: CGFloat? {
        didSet {
            guard hoverFraction != oldValue else { return }
            hoverBar.isHidden = hoverFraction == nil
            needsLayout = true
        }
    }
    private let hoverBar = Surface(background: Theme.Color.statusWaiting)
    private var hovering = false {
        didSet { updateClose() }
    }

    /// Creates the button of `tab`, open in `project`, the selected tab of the strip when `isSelected`.
    init(tab: TabModel, project: ProjectStore, hooks: WindowHooks, isSelected: Bool, renameDraft draft: RenameDraft?) {
        self.tab = tab
        self.project = project
        self.isSelected = isSelected
        let nameColor =
            isSelected
            ? Theme.Color.textPrimary : (tab.primaryKind == .shell ? Theme.Color.textMuted : Theme.Color.textBody)
        let document = tab.isFile ? project.files?.document(id: tab.id) : nil
        let commitFile = tab.commitFile
        switch tab.content {
        case .custom where document != nil || commitFile != nil:
            icon = FileIconView(
                FileIconContent(fileName: document?.name ?? commitFile?.name ?? ""),
                outlineSize: FilesMetrics.tabIcon,
                outlineColor: nameColor
            )
        case .custom(let content):
            if let symbol = hooks.tabIcons[content.kind] {
                icon = IconView(symbol, size: StripMetrics.icon, color: nameColor)
            } else {
                icon = TextLabel(content.glyph, font: Typography.glyph, color: Theme.Color.textMuted)
            }
        case .panes where tab.primaryKind.isAgent:
            icon = TextLabel(mark: tab.primaryKind, font: Typography.glyph)
        case .panes:
            icon = IconView(.terminal, size: StripMetrics.icon, color: Theme.Color.textMuted)
        }
        name = TextLabel(project.title(of: tab), font: DesignTokens.Text.body.nsFont, color: nameColor)
        let panes = tab.orderedPanes.count
        count = TextLabel(
            panes > 1 ? "\(panes) panes" : "",
            style: DesignTokens.Text.caption,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceTerminal : nil)
        showsPointingHand = true
        dividers = [.right]
        let unseen = project.unseenEvent(of: tab)
        dot.style = tab.agentPane == nil ? .hidden : Self.dot(of: tab, in: project, marks: hooks.machines)
        // The ring draws in the gap around the dot, so the tab keeps its width when it goes.
        dot.unseenRing = unseen?.dotStyle
        dot.toolTip =
            tab.retirement?.note ?? tab.statusPane?.statusWord
        close.iconSize = StripMetrics.closeIcon
        // Close pane's key closes this tab only when it is the one in front and has one pane.
        let keyClosesTab = isSelected && tab.orderedPanes.count == 1
        let keymap = keyClosesTab ? project.app?.settings.keymap : nil
        close.toolTip = keymap.map { Keymap.tip("Close tab", command: "closep", in: $0) } ?? "Close tab"
        close.onPress = { [weak self] in self?.onClose?() }
        close.restingDot = document?.isDirty == true ? Theme.Color.textMuted : nil
        if let document, let files = project.files {
            machine.stringValue = FileTabLook.copyName(of: document, in: files)
            toolTip = FileTabLook.toolTip(of: document, in: files)
        } else if let commitFile {
            // The short hash marks a commit's diff, where a file's tab names its copy.
            machine.stringValue = commitFile.shortHash
            toolTip = commitFile.toolTip
        } else {
            showMachine(of: project, marks: hooks.machines)
            toolTip =
                project.titleTip(of: tab) ?? (name.fittingWidth > StripMetrics.nameMaxWidth ? name.stringValue : nil)
        }
        [icon, name, machine, dot, count, close, accentLine, hoverBar].forEach(addSubview)
        accentLine.isHidden = !isSelected
        hoverBar.isHidden = true
        if project.renaming == .tab(tab.id) { startRename(project, draft: draft) }
        updateClose()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Writes the server the tab is open on after its name, its state only in its colour: faint offline, yellow for
    /// attention, red for an error.
    private func showMachine(of project: ProjectStore, marks: MachineMarks?) {
        guard let mark = TabMachineMark(of: project, marks: marks) else { return }
        machine.stringValue = mark.text
        machine.color = mark.color
        machine.toolTip = mark.tip
    }

    /// The dot of an agent's tab: its status, grey while the machine of its copy does not answer, red once the
    /// agent's session there is lost or its sign-in expired, as the copy's row in the sidebar.
    private static func dot(of tab: TabModel, in project: ProjectStore, marks: MachineMarks?) -> DotStyle {
        let status = tab.status.dotStyle
        guard let marks, tab.content == .panes else { return status }
        if tab.orderedPanes.contains(where: { $0.endedWithMachine != nil && $0.exit != nil }) { return .error }
        let path = tab.workspacePath
        let isMain = path == project.main.path
        let root = project.project.root.path
        if let link = marks.link(ofCopy: path.path, place: root, onServer: project.isServerPlace) {
            switch link {
            case .lost, .signInExpired: return .error
            case .detached: return .quiet
            case .reconnecting, .updating: return status
            }
        }
        let thing: MarkedThing = isMain ? .branch(root) : .workspace(path.path)
        return marks.isOffline(thing) ? .quiet : status
    }

    /// What the rename field holds, while the tab is renamed.
    var renameDraft: RenameDraft? {
        pendingDraft ?? renameField.map { RenameDraft(of: $0.field) }
    }

    /// The draft the field takes once in the window; a button made again before that passes it on.
    private var pendingDraft: RenameDraft?

    private func startRename(_ project: ProjectStore, draft: RenameDraft?) {
        let draft = draft ?? .selectingAll(of: project.title(of: tab))
        // An empty name gives the tab back the automatic one.
        let field = FieldBox(
            text: draft.text,
            placeholder: project.automaticTitle(of: tab),
            font: DesignTokens.Text.body.nsFont,
            padding: DesignTokens.Space.s6
        )
        field.showsFocus = true
        field.field.delegate = self
        addSubview(field)
        renameField = field
        pendingDraft = draft
        updateClose()
        // In the window only once the strip adds the button.
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field else { return }
            self.pendingDraft = nil
            draft.restore(into: field.field)
        }
    }

    /// The column of the icon: a file's type icon takes its own slot, as in the tree.
    private var iconColumn: CGFloat {
        icon is FileIconView ? FileIcon.slot : StripMetrics.glyphColumn
    }

    var fittingWidth: CGFloat {
        typealias Dims = StripMetrics
        // The × keeps its room on every tab, so names do not move when it shows.
        var width =
            Dims.tabPadding + iconColumn + DesignTokens.Space.s8 + min(name.fittingWidth, Dims.nameMaxWidth)
            + Dims.closeGap
            + Dims.closeButton + Dims.closeRightPadding
        if !machine.stringValue.isEmpty { width += DesignTokens.Space.s6 + machine.fittingWidth }
        if dot.style != .hidden { width += DesignTokens.Space.s8 + Metrics.dotMedium }
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        if renameField != nil { width = max(width, Dims.renameMinWidth) }
        return ceil(width)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        let bar = PaneDragMetrics.hoverBarHeight
        hoverBar.frame = NSRect(x: 0, y: height - bar, width: bounds.width * (hoverFraction ?? 0), height: bar)
        typealias Dims = StripMetrics
        var x = Dims.tabPadding
        let iconSize = icon is IconView ? Dims.icon : iconColumn
        if let label = icon as? TextLabel {
            place(label, x: x, height: height, width: Dims.glyphColumn)
        } else {
            icon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        }
        x += iconColumn + DesignTokens.Space.s8
        let closeX = bounds.width - Dims.closeRightPadding - Dims.closeButton
        close.frame = NSRect(
            x: closeX,
            y: (height - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )
        if let renameField {
            renameField.frame = NSRect(
                x: x - Dims.renamePull,
                y: (height - Dims.renameHeight) / 2,
                width: bounds.width - x - Dims.renameRight,
                height: Dims.renameHeight
            )
            name.isHidden = true
            machine.isHidden = true
            return
        }
        let machineWidth = machine.stringValue.isEmpty ? 0 : DesignTokens.Space.s6 + machine.fittingWidth
        let trailing =
            machineWidth + (dot.style == .hidden ? 0 : DesignTokens.Space.s8 + Metrics.dotMedium)
            + (count.stringValue.isEmpty ? 0 : DesignTokens.Space.s8 + count.fittingWidth)
        // The name gives way before the machine.
        let nameWidth = min(name.fittingWidth, Dims.nameMaxWidth, max(0, closeX - Dims.closeGap - x - trailing))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth
        if machineWidth > 0 {
            place(machine, x: x + DesignTokens.Space.s6, height: height, width: machine.fittingWidth)
            x += machineWidth
        }
        if dot.style != .hidden {
            x += DesignTokens.Space.s8
            dot.frame = NSRect(
                x: x,
                y: (height - Metrics.dotMedium) / 2,
                width: Metrics.dotMedium,
                height: Metrics.dotMedium
            )
            x += Metrics.dotMedium
        }
        if !count.stringValue.isEmpty {
            place(count, x: x + DesignTokens.Space.s8, height: height, width: count.fittingWidth)
        }
    }

    private func updateClose() {
        close.isHidden = renameField != nil || !(isSelected || hovering || close.restingDot != nil)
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
        guard renameField == nil else { return }
        onSelect?()
        onPress?(event)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    /// The name, and the server of a tab open on one: `zsh · dev-1`.
    override func accessibilityLabel() -> String? {
        machine.stringValue.isEmpty ? name.stringValue : "\(name.stringValue) \(machine.stringValue)"
    }

    override func isAccessibilitySelected() -> Bool { isSelected }

    /// Opens the tab, as a click does.
    override func accessibilityPerformPress() -> Bool {
        guard renameField == nil, let onSelect else { return false }
        onSelect()
        return true
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, renameField == nil { onClose?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

extension TabButton: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            project?.rename(tab, to: control.stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            project?.cancelRename()
            return true
        default:
            return false
        }
    }
}
