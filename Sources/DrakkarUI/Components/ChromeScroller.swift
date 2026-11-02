import AppKit
import DrakkarCore

/// Sizes and times of every scroller in the app; its look comes from the `scroller-*` tokens.
package enum ScrollerMetrics {
    /// The strip a scroller lies in, over the content and taking no width from it.
    static let strip = CGFloat(DesignTokens.Space.s12)
    /// The shortest knob, however long the content.
    static let minKnob = Scale.length(20)
    /// How long it stays after the last scroll.
    package static let fadeDelay = Duration.seconds(1)
    /// How long it takes to fade in or out.
    static let fade: TimeInterval = 0.2
}

/// Where a scroller's knob is along its track.
struct ScrollerGeometry: Equatable {
    /// The length of the track in points.
    let track: CGFloat
    /// The share of the content on screen.
    let proportion: CGFloat
    /// Where the screen is in the content: 0 at its start, 1 at its end.
    let position: Double

    /// Whether there is more content than fits on screen.
    var isScrollable: Bool {
        proportion > 0 && proportion < 1 && track > 0
    }

    /// The knob's length: the screen's share of the content, at least ``ScrollerMetrics/minKnob``.
    var knobLength: CGFloat {
        guard isScrollable else { return track }
        return min(track, max(ScrollerMetrics.minKnob, track * proportion))
    }

    /// The knob's distance from the start of the track.
    var knobStart: CGFloat {
        guard isScrollable else { return 0 }
        return (track - knobLength) * CGFloat(min(max(position, 0), 1))
    }

    /// The position for the knob at `start`.
    func position(knobStart start: CGFloat) -> Double {
        let room = track - knobLength
        guard room > 0 else { return 0 }
        return Double(min(max(start, 0), room) / room)
    }

    /// The position that centres the screen on the track at `point`, and with it the knob on `point`.
    func position(centredOn point: CGFloat) -> Double {
        guard track > 0, proportion < 1 else { return 0 }
        return Double(min(max((point / track - proportion / 2) / (1 - proportion), 0), 1))
    }
}

/// When a scroller shows: while the user scrolls and a moment after, while the pointer is over it or drags
/// the knob; never for content that moves by itself.
struct ScrollerVisibility: Equatable {
    /// How it looks.
    enum Look: Equatable {
        case hidden
        /// The knob alone, thin.
        case thin
        /// The track and a wider knob, under the pointer or while dragged.
        case wide
    }

    var scrolledAt: ContinuousClock.Instant?
    var isHovered = false
    var isDragging = false
    /// Keeps the thin knob at rest instead of fading it: the system's "Show scroll bars: Always".
    var keepsKnobAtRest = false

    /// The look at `now`; a scroller with nothing to scroll is always hidden.
    func look(at now: ContinuousClock.Instant, scrollable: Bool) -> Look {
        guard scrollable else { return .hidden }
        if isDragging || isHovered { return .wide }
        if keepsKnobAtRest { return .thin }
        if let scrolledAt, now - scrolledAt < ScrollerMetrics.fadeDelay { return .thin }
        return .hidden
    }

    /// When the thin look ends, if it shows now.
    var fadesAt: ContinuousClock.Instant? {
        guard !keepsKnobAtRest else { return nil }
        return scrolledAt.map { $0 + ScrollerMetrics.fadeDelay }
    }
}

/// The system's "Show scroll bars" setting.
///
/// `NSScroller.preferredScrollerStyle` will not do: it is also legacy with Automatic and a mouse attached.
enum ScrollBarsSetting {
    private static let key = "AppleShowScrollBars"
    /// Posted by the system when the setting changes, also when the preferred style stays the same.
    static let didChange = Notification.Name("AppleShowScrollBarsSettingChanged")

    /// Whether the user asked for scroll bars to stay visible.
    static var isAlways: Bool {
        UserDefaults.standard.string(forKey: key) == "Always"
    }
}

/// The scroller of the whole app: lies over the content in a strip of its own, hidden at rest, thin while the
/// user scrolls, with a track and a wider knob under the pointer or while dragged.
///
/// In a scroll view of any kind it takes no width (the scroll view sees a scroller of width zero) and spreads
/// itself over the strip at that edge. On its own it fills the frame it is given and reports through its
/// target and action, with ``doubleValue`` the new position.
package class ChromeScroller: NSScroller {
    private var visibility = ScrollerVisibility()
    private var fadeTask: Task<Void, Never>?
    /// When the running fade task hides the scroller.
    private var scheduledFade: ContinuousClock.Instant?
    /// The look drawn last.
    private var shownLook = ScrollerVisibility.Look.hidden
    /// Whether the cursor rect is set, which it is while there is something to scroll.
    private var cursorScrollable = false
    /// Where the pointer holds the knob, from its start.
    private var grab: CGFloat = 0
    private var observesSetting = false

    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0
        // A scroller on its own stays disabled otherwise; a scroll view sets it for its own.
        isEnabled = true
        visibility.keepsKnobAtRest = ScrollBarsSetting.isAlways
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    /// The scroll view keeps its content the full size, whatever the system's scroller style.
    override package class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        0
    }

    /// The part the scroll view reads with the action: the knob, the only part there is.
    override package var hitPart: NSScroller.Part { .knob }

    override package var frame: NSRect {
        get { super.frame }
        set { super.frame = overStrip(newValue) }
    }

    /// `rect`, or in a scroll view the strip at this scroller's edge: the place the scroll view gives it has
    /// no width and stops short of the corner the system's scrollers leave.
    private func overStrip(_ rect: NSRect) -> NSRect {
        guard let scroll = superview as? NSScrollView else { return rect }
        let strip = ScrollerMetrics.strip
        let area = scroll.bounds
        if isVertical {
            return NSRect(x: area.maxX - strip, y: area.minY, width: strip, height: area.height)
        }
        return NSRect(x: area.minX, y: area.maxY - strip, width: area.width, height: strip)
    }

    private var isVertical: Bool {
        if let scroll = superview as? NSScrollView { return scroll.horizontalScroller !== self }
        return bounds.height >= bounds.width
    }

    // MARK: - State

    /// How it looks now.
    var look: ScrollerVisibility.Look {
        visibility.look(at: .now, scrollable: geometry.isScrollable)
    }

    /// Whether there is more content than fits on screen.
    package var isScrollable: Bool {
        geometry.isScrollable
    }

    /// Whether it shows now, thin or wide.
    package var isShown: Bool {
        look != .hidden
    }

    /// Whether it shows its track and wider knob now.
    package var isWide: Bool {
        look == .wide
    }

    /// Shows the scroller for a moment, as a scroll by the user does.
    package func noteUserScrolled() {
        visibility.scrolledAt = .now
        refresh()
    }

    override package var knobProportion: CGFloat {
        get { super.knobProportion }
        set {
            super.knobProportion = newValue
            refresh()
        }
    }

    override package var doubleValue: Double {
        get { super.doubleValue }
        set {
            let moved = newValue != super.doubleValue
            super.doubleValue = newValue
            if moved, superview is NSScrollView, Self.isUserScrolling {
                noteUserScrolled()
            } else {
                refresh()
            }
        }
    }

    override package var isEnabled: Bool {
        didSet { refresh() }
    }

    /// Whether the event at hand scrolls by hand: a scroll view sets the value for any scroll, also the
    /// program's, and those stay quiet.
    private static var isUserScrolling: Bool {
        // The last event stays current while nothing comes in: an old one says nothing about this scroll.
        guard let event = NSApp?.currentEvent, ProcessInfo.processInfo.systemUptime - event.timestamp < 0.1
        else { return false }
        switch event.type {
        case .scrollWheel: return true
        case .keyDown: return [.pageUp, .pageDown, .home, .end].contains(event.specialKey)
        default: return false
        }
    }

    private var hasMoreContent: Bool {
        isEnabled && knobProportion > 0 && knobProportion < 1
    }

    private var geometry: ScrollerGeometry {
        ScrollerGeometry(
            track: max(0, length - DesignTokens.Size.scrollerInset * 2 - cornerLength),
            proportion: isEnabled ? knobProportion : 1,
            position: doubleValue
        )
    }

    private var length: CGFloat {
        isVertical ? bounds.height : bounds.width
    }

    /// What the scroller across this one takes off the end of the track, where the two would meet.
    private var cornerLength: CGFloat {
        guard let scroll = superview as? NSScrollView else { return 0 }
        let across = isVertical ? scroll.horizontalScroller : scroll.verticalScroller
        guard let across = across as? ChromeScroller, across.superview != nil, !across.isHidden else { return 0 }
        return across.hasMoreContent ? ScrollerMetrics.strip : 0
    }

    func refresh() {
        let look = self.look
        let alpha: CGFloat = look == .hidden ? 0 : 1
        if alphaValue != alpha {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = ScrollerMetrics.fade
                animator().alphaValue = alpha
            }
        }
        if look != .hidden || look != shownLook { needsDisplay = true }
        shownLook = look
        let scrollable = geometry.isScrollable
        if scrollable != cursorScrollable {
            cursorScrollable = scrollable
            window?.invalidateCursorRects(for: self)
        }
        let fadesAt = look == .thin ? visibility.fadesAt : nil
        guard fadesAt != scheduledFade else { return }
        scheduledFade = fadesAt
        fadeTask?.cancel()
        guard let fadesAt else { return }
        fadeTask = Task { [weak self] in
            try? await Task.sleep(until: fadesAt)
            guard !Task.isCancelled, let self else { return }
            self.scheduledFade = nil
            self.refresh()
        }
    }

    // MARK: - The system's setting

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let inWindow = window != nil
        guard inWindow != observesSetting else { return }
        observesSetting = inWindow
        let selector = #selector(settingChanged)
        let distributed = DistributedNotificationCenter.default()
        if inWindow {
            NotificationCenter.default.addObserver(
                self,
                selector: selector,
                name: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil
            )
            distributed.addObserver(self, selector: selector, name: ScrollBarsSetting.didChange, object: nil)
            settingChanged()
        } else {
            NotificationCenter.default.removeObserver(
                self,
                name: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil
            )
            distributed.removeObserver(self, name: ScrollBarsSetting.didChange, object: nil)
        }
    }

    @objc private func settingChanged() {
        let keeps = ScrollBarsSetting.isAlways
        guard keeps != visibility.keepsKnobAtRest else { return }
        visibility.keepsKnobAtRest = keeps
        refresh()
    }

    // MARK: - Live scroll

    override package func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSScrollView.didLiveScrollNotification, object: nil)
        guard let scroll = superview as? NSScrollView else { return }
        // A trackpad's scroll runs apart from the events, so the wheel check in `doubleValue` does not see it.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(liveScrolled),
            name: NSScrollView.didLiveScrollNotification,
            object: scroll
        )
    }

    @objc private func liveScrolled() {
        noteUserScrolled()
    }

    // MARK: - Drawing

    /// A scroll invalidates only the old and new knob, but the knob is drawn off the system's place for it,
    /// where a thin line of the old one stayed.
    override package func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(bounds)
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    /// Where the knob is drawn, in the scroller's own flipped space.
    package var knobFrame: NSRect {
        let geometry = self.geometry
        let width = look == .wide ? DesignTokens.Size.scrollerKnobHover : DesignTokens.Size.scrollerKnob
        return alongEdge(start: geometry.knobStart, length: geometry.knobLength, width: width)
    }

    /// A span of the track at `start`, `width` across, an inset off the scroller's outer edge.
    private func alongEdge(start: CGFloat, length: CGFloat, width: CGFloat) -> NSRect {
        let inset = DesignTokens.Size.scrollerInset
        if isVertical {
            return NSRect(x: bounds.maxX - inset - width, y: inset + start, width: width, height: length)
        }
        return NSRect(x: inset + start, y: bounds.maxY - inset - width, width: length, height: width)
    }

    override package func draw(_ dirtyRect: NSRect) {
        let look = self.look
        guard look != .hidden else { return }
        if look == .wide {
            let width = DesignTokens.Size.scrollerSlot
            Theme.Color.scrollerSlot.nsColor.setFill()
            let slot = alongEdge(start: 0, length: geometry.track, width: width)
            NSBezierPath(roundedRect: slot, xRadius: width / 2, yRadius: width / 2).fill()
        }
        let knob = knobFrame
        let radius = min(knob.width, knob.height) / 2
        (look == .wide ? Theme.Color.scrollerKnobHover : Theme.Color.scrollerKnob).nsColor.setFill()
        NSBezierPath(roundedRect: knob, xRadius: radius, yRadius: radius).fill()
    }

    // MARK: - Mouse

    /// Clicks reach the content under the strip while there is nothing to scroll.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        geometry.isScrollable ? super.hitTest(point) : nil
    }

    override package func resetCursorRects() {
        if cursorScrollable { addCursorRect(bounds, cursor: .arrow) }
    }

    override package func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override package func mouseEntered(with event: NSEvent) {
        visibility.isHovered = true
        refresh()
    }

    override package func mouseExited(with event: NSEvent) {
        visibility.isHovered = false
        refresh()
    }

    /// The pointer's distance along the track from its start.
    private func trackPoint(of event: NSEvent) -> CGFloat {
        let point = convert(event.locationInWindow, from: nil)
        return (isVertical ? point.y : point.x) - DesignTokens.Size.scrollerInset
    }

    override package func mouseDown(with event: NSEvent) {
        let geometry = self.geometry
        guard geometry.isScrollable else { return }
        let point = trackPoint(of: event)
        visibility.isDragging = true
        beginMoves()
        if point >= geometry.knobStart, point <= geometry.knobStart + geometry.knobLength {
            grab = point - geometry.knobStart
        } else {
            // A click on the track centres the screen there, and a drag goes on from the knob's middle.
            grab = geometry.knobLength / 2
            move(to: geometry.position(centredOn: point))
        }
        refresh()
    }

    override package func mouseDragged(with event: NSEvent) {
        guard visibility.isDragging else { return }
        move(to: geometry.position(knobStart: trackPoint(of: event) - grab))
    }

    override package func mouseUp(with event: NSEvent) {
        guard visibility.isDragging else { return }
        visibility.isDragging = false
        noteUserScrolled()
    }

    /// Starts a press of the mouse, before its first ``move(to:)``.
    func beginMoves() {}

    /// Moves the content to `position`, from 0 to 1.
    func move(to position: Double) {
        doubleValue = position
        _ = sendAction(action, to: target)
    }
}
