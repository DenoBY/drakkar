import AppKit
import DrakkarCore
import DrakkarModel

enum TabStripAction {
    case newTab
    case allTabs
    case tab(UUID, TabAction)
}

enum TabAction {
    case activate
    /// A double click, after ``activate``.
    case keep
    case close
    case showMenu(at: NSPoint)
    /// ↵ in the rename field; an empty name gives the tab back its automatic one.
    case rename(to: String)
    case cancelRename
    /// A drag ended: the tab goes to this place of the row, back to where it was after Esc.
    ///
    /// The delegate shows the new order before it returns, or the dropped tab jumps.
    case move(to: Int)
}

@MainActor
protocol TabStripRowDelegate: AnyObject {
    func tabStripRow(_ row: TabStripRow, perform action: TabStripAction)
}

/// Tabs side by side, "+" after them, and ▾ while they do not all fit: the project's tab strip, the title bar of the
/// Scratch window.
///
/// The frame is the room for all of it. A click past "+" goes to the view behind.
final class TabStripRow: FlippedView {
    weak var delegate: (any TabStripRowDelegate)?
    let newButton = ChromeButton(icon: .plus, style: .toolbar)
    let overflowButton = TabOverflowButton()
    let scroller = TabScroller()
    private(set) var buttons: [TabButton] = []
    let takesFirstClick: Bool
    var dropEdge: CGFloat? {
        didSet { placeDropMarker() }
    }

    /// True when a tab wider than the room narrows, its name first, so the active one is whole in a small window.
    private let narrowsTabs: Bool
    private var activeID: UUID?
    private let overflowLine = Surface(background: Theme.Color.borderDivider)
    private let dropMarker = PaneDropMarker()
    private var reveal = RevealTrigger<UUID>()
    private var drag: TabDrag<UUID>?
    private var landing: TabLanding<UUID>?

    init(takesFirstClick: Bool = false, narrowsTabs: Bool = false) {
        self.takesFirstClick = takesFirstClick
        self.narrowsTabs = narrowsTabs
        super.init(frame: .zero)
        newButton.iconSize = StripMetrics.icon
        newButton.takesFirstClick = takesFirstClick
        overflowButton.takesFirstClick = takesFirstClick
        newButton.onPress = { [weak self] in self?.send(.newTab) }
        overflowButton.onPress = { [weak self] in self?.send(.allTabs) }
        scroller.onScroll = { [weak self] in self?.needsLayout = true }
        dropMarker.isHidden = true
        // Over the tabs, not inside the scroller, which would cut the marker at its edges.
        [scroller, overflowLine, overflowButton, newButton, dropMarker].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Tabs

    func show(_ tabs: [TabFace], activeID: UUID?) {
        self.activeID = activeID
        // The buttons are made again on every change, a status of any agent too: what the rename
        // field holds goes over to the new one, read before the old field leaves the window.
        let renamed = buttons.lazy.compactMap { button in button.renameDraft.map { (id: button.face.id, draft: $0) } }
            .first
        buttons.forEach { $0.removeFromSuperview() }
        buttons = tabs.map { face in
            let button = TabButton(
                face,
                isSelected: face.id == activeID,
                renameDraft: renamed?.id == face.id ? renamed?.draft : nil,
                row: self
            )
            scroller.addSubview(button)
            return button
        }
        if let raised = drag?.tab ?? landing?.tab, let button = button(of: raised) {
            scroller.addSubview(button)
        }
        needsLayout = true
    }

    func button(of id: UUID) -> TabButton? {
        buttons.first { $0.face.id == id }
    }

    /// True while a tab has its rename field open, whose keyboard the owner leaves alone.
    var isRenaming: Bool {
        buttons.contains { $0.renameDraft != nil }
    }

    /// Scrolls the active tab into view on the next layout, though it stays the active one.
    func revealActive() {
        reveal.reset()
        needsLayout = true
    }

    func contentX(ofWindowX x: CGFloat) -> CGFloat {
        scroller.convert(NSPoint(x: x, y: 0), from: nil).x
    }

    func send(_ action: TabStripAction) {
        delegate?.tabStripRow(self, perform: action)
    }

    // MARK: - Menus

    func openNewTabMenu(_ entries: [MenuEntry]) {
        open(PopupMenu(entries, width: Metrics.newTabMenuWidth), under: newButton, placement: .belowLeading)
    }

    func openAllTabsMenu(_ entries: [MenuEntry]) {
        open(PopupMenu(entries, width: Metrics.allTabsMenuWidth), under: overflowButton, placement: .belowTrailing)
    }

    private func open(_ menu: PopupMenu, under button: ChromeButton, placement: PopupMenu.Placement) {
        guard let window else { return }
        button.isOn = true
        let anchor = button.convert(button.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: placement) { [weak button] in button?.isOn = false }
    }

    // MARK: - Dragging a tab

    func trackPress(on tab: TabFace, from mouseDown: NSEvent) {
        guard let window, drag == nil, tab.reach != .fixed else { return }
        // In window coordinates: the row may scroll the pressed tab into view under the press.
        let press = mouseDown.locationInWindow.x
        TabPress.track(
            in: window,
            from: mouseDown,
            isDragging: { drag != nil },
            followEdge: followEdge,
            handle: { event in handle(event, pressing: tab.id, at: press) }
        )
    }

    private func handle(_ event: NSEvent, pressing id: UUID, at press: CGFloat) -> Bool {
        let x = contentX(ofWindowX: event.locationInWindow.x)
        switch event.type {
        case .leftMouseDragged:
            if drag == nil, abs(event.locationInWindow.x - press) > PaneDragMetrics.threshold {
                beginDrag(of: id, pressedAt: contentX(ofWindowX: press))
            }
            if drag != nil { followDrag(to: x) }
            return false
        case .leftMouseUp:
            if drag != nil { settleDrag(commit: true) }
            return true
        case .keyDown where event.keyCode == PaneDragMetrics.escapeKey && drag != nil:
            settleDrag(commit: false)
            return true
        default:
            return false
        }
    }

    private func followEdge(_ mouse: CGFloat) {
        guard let drag, let span = span(of: drag.tab), span.count > 1 else { return }
        guard scroller.scrollAtEdge(near: contentX(ofWindowX: mouse)) else { return }
        followDrag(to: contentX(ofWindowX: mouse))
    }

    private func span(of id: UUID) -> ClosedRange<Int>? {
        switch button(of: id)?.face.reach {
        case .row: 0...(buttons.count - 1)
        case .places(let span): span
        case .fixed, nil: nil
        }
    }

    private func beginDrag(of id: UUID, pressedAt x: CGFloat) {
        guard let index = buttons.firstIndex(where: { $0.face.id == id }) else { return }
        drag = TabDrag(tab: id, at: index, frame: buttons[index].frame, pressedAt: x)
        scroller.addSubview(buttons[index])
    }

    private func followDrag(to x: CGFloat) {
        guard var drag, let span = span(of: drag.tab), span.upperBound < buttons.count,
            let index = buttons.firstIndex(where: { $0.face.id == drag.tab })
        else { return }
        let natural = naturalFrames()
        let width = natural[index].width
        let lowest = natural[span.lowerBound].minX
        let highest = natural[span.upperBound].maxX - width
        let inReach = min(max(x - drag.grip, lowest), max(lowest, highest))
        // Over the neighbours past the reach's edge, but not past the row's own edges, which cut it.
        let rowEnd = max(0, (natural.last?.maxX ?? 0) - width)
        drag.x = min(max(inReach + Self.resistance(to: x - drag.grip - inReach), 0), rowEnd)
        let moved = drag.aim(left: inReach, within: span, natural: natural, index: index)
        self.drag = drag
        TabSlide.place(buttons, at: shownFrames(natural: natural), animated: moved, dragged: buttons[index])
    }

    static func resistance(to overshoot: CGFloat) -> CGFloat {
        let pull = min(abs(overshoot) * StripMetrics.resistance, StripMetrics.resistanceLimit)
        return overshoot < 0 ? -pull : pull
    }

    /// Ends the drag at once: the new order goes to the delegate and the tabs take their places, the
    /// dropped one where it is dropped or back where it was; they only look as if they slide there.
    ///
    /// Nothing waits for the slide: in a window off the current Space or on a sleeping display its
    /// animation never runs.
    private func settleDrag(commit: Bool) {
        guard let drag else { return }
        landing = TabLanding(tab: drag.tab, shown: buttons.map { ($0.face.id, $0.frame.minX) })
        self.drag = nil
        send(.tab(drag.tab, .move(to: commit ? drag.target : drag.origin)))
        layoutSubtreeIfNeeded()
    }

    private func slideLandedTabs() {
        guard let landing else { return }
        self.landing = nil
        landing.slide(buttons) { $0.face.id }
    }

    func previewDrag(of id: UUID, by offset: CGFloat) {
        layoutSubtreeIfNeeded()
        guard let index = buttons.firstIndex(where: { $0.face.id == id }) else { return }
        let x = naturalFrames()[index].midX
        if drag?.tab != id { beginDrag(of: id, pressedAt: x) }
        followDrag(to: x + offset)
    }

    func endPreviewedDrag(dropping: Bool) {
        settleDrag(commit: dropping)
    }

    // MARK: - Layout

    private func naturalFrames() -> [NSRect] {
        var widths = buttons.map(\.fittingWidth)
        if narrowsTabs, !fits(widths.reduce(0, +)) {
            let widest = widths.count == 1 ? bounds.width - Self.newRoom : viewport(withDot: true)
            widths = widths.map { min($0, max(0, widest)) }
        }
        var x: CGFloat = 0
        return widths.map { width in
            defer { x += width }
            return NSRect(x: x, y: 0, width: width, height: bounds.height)
        }
    }

    private func shownFrames(natural: [NSRect]) -> [NSRect] {
        guard let drag, let index = buttons.firstIndex(where: { $0.face.id == drag.tab }) else { return natural }
        return drag.frames(natural: natural, index: index)
    }

    private static let newRoom = StripMetrics.newGap + StripMetrics.button

    private func fits(_ content: CGFloat) -> Bool {
        content + Self.newRoom <= bounds.width
    }

    private func viewport(withDot: Bool) -> CGFloat {
        bounds.width
            - (1 + TabOverflowMetrics.leadingPadding + TabOverflowButton.width(withDot: withDot)
                + TabOverflowMetrics.gap + StripMetrics.button + StripMetrics.overflowTrailing)
    }

    override func layout() {
        super.layout()
        let natural = naturalFrames()
        for (button, frame) in zip(buttons, shownFrames(natural: natural)) { button.frame = frame }
        let content = natural.last?.maxX ?? 0
        if fits(content) {
            layoutWhole(natural: natural, content: content)
        } else {
            layoutOverflow(natural: natural, content: content)
        }
        placeDropMarker()
        slideLandedTabs()
    }

    private func layoutWhole(natural: [NSRect], content: CGFloat) {
        typealias Dims = StripMetrics
        let height = bounds.height
        scroller.place(NSRect(x: 0, y: 0, width: content, height: height), content: content, offset: 0)
        newButton.frame = NSRect(
            x: content + Dims.newGap,
            y: (height - Dims.newHeight) / 2,
            width: Dims.button,
            height: Dims.newHeight
        )
        overflowLine.isHidden = true
        overflowButton.isHidden = true
        let span = activeIndex.map { natural[$0].minX...natural[$0].maxX }
        reveal.done(id: activeID, span: span, room: bounds.width)
    }

    private var activeIndex: Int? {
        buttons.firstIndex { $0.face.id == activeID }
    }

    private func layoutOverflow(natural: [NSRect], content: CGFloat) {
        typealias Dims = StripMetrics
        let height = bounds.height
        let active = activeIndex
        let spans = natural.map { $0.minX...$0.maxX }
        let activeSpan = active.map { spans[$0] }
        let reveals = reveal.isDue(id: activeID, span: activeSpan, room: bounds.width) && drag == nil
        let row = StripScroll.Row(spans: spans, content: content, statuses: buttons.map(\.face.status))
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
        if reveals, fit.viewport > 0 { reveal.done(id: activeID, span: activeSpan, room: bounds.width) }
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

    private func placeDropMarker() {
        guard let dropEdge else {
            dropMarker.isHidden = true
            return
        }
        // Half a point of slack, as for tabs out of sight.
        let visible =
            dropEdge >= scroller.offset - 0.5 && dropEdge <= scroller.offset + scroller.bounds.width + 0.5
        dropMarker.isHidden = !visible
        dropMarker.frame = PaneDropMarker.frame(
            at: scroller.frame.minX + dropEdge - scroller.offset,
            height: bounds.height
        )
    }

    // MARK: - Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    // In a title bar a drag of a tab must not move the window.
    override var mouseDownCanMoveWindow: Bool { false }
}
