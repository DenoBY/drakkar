import AppKit
import DrakkarCore
import DrakkarTerminal

/// Sizes and times of the scroller over a terminal; its look comes from the `scroller-*` tokens.
enum TerminalScrollerMetrics {
    /// The strip it lives in: the terminal's right padding (`window-padding-x`), so it takes no column.
    static let width = DesignTokens.Space.Base.s12
    /// The shortest knob, however long the scrollback.
    static let minKnob: CGFloat = 20
    /// How long it stays after the last scroll.
    static let fadeDelay = Duration.seconds(1)
    /// How long it takes to fade in or out.
    static let fade: TimeInterval = 0.2
}

/// Where the knob of a terminal's scroller is, from the rows libghostty reports.
struct TerminalScrollerGeometry: Equatable {
    let bar: TerminalScrollbar
    /// The length of the track in points.
    let track: CGFloat

    /// Whether there is more output than fits on screen.
    var isScrollable: Bool {
        bar.length > 0 && bar.total > bar.length && track > 0
    }

    /// The knob's length: the screen's share of all rows, at least ``TerminalScrollerMetrics/minKnob``.
    var knobLength: CGFloat {
        guard isScrollable else { return track }
        return min(track, max(TerminalScrollerMetrics.minKnob, track * CGFloat(bar.length) / CGFloat(bar.total)))
    }

    /// The knob's distance from the top of the track.
    var knobTop: CGFloat {
        guard lastTopRow > 0 else { return 0 }
        return (track - knobLength) * CGFloat(min(bar.offset, lastTopRow)) / CGFloat(lastTopRow)
    }

    /// The row to put at the top of the screen for the knob at `top`.
    func row(knobTop top: CGFloat) -> Int {
        let room = track - knobLength
        guard room > 0 else { return 0 }
        return Int((min(max(top, 0), room) / room * CGFloat(lastTopRow)).rounded())
    }

    /// The row to put at the top of the screen so the screen is centred on the track at `point`.
    func row(centredOn point: CGFloat) -> Int {
        guard track > 0 else { return 0 }
        let centre = point / track * CGFloat(bar.total) - CGFloat(bar.length) / 2
        return min(max(Int(centre.rounded()), 0), lastTopRow)
    }

    /// The top row of the screen at the bottom of the output.
    private var lastTopRow: Int {
        max(0, bar.total - bar.length)
    }
}

/// When a terminal's scroller shows: while the user scrolls and a moment after, while the pointer is at
/// the edge or drags the knob; never for output the program prints.
struct TerminalScrollerVisibility: Equatable {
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

    /// The look at `now`; a scroller with nothing to scroll is always hidden.
    func look(at now: ContinuousClock.Instant, scrollable: Bool) -> Look {
        guard scrollable else { return .hidden }
        if isDragging || isHovered { return .wide }
        if let scrolledAt, now - scrolledAt < TerminalScrollerMetrics.fadeDelay { return .thin }
        return .hidden
    }

    /// When the thin look ends, if it shows now.
    var fadesAt: ContinuousClock.Instant? {
        scrolledAt.map { $0 + TerminalScrollerMetrics.fadeDelay }
    }
}

/// A thin scroller over a terminal's right padding: it shows where the screen is in the scrollback while
/// the user scrolls or points at the edge, drags the screen by its knob and jumps it by a click on the
/// track.
package final class TerminalScroller: NSView {
    /// Puts the row at the top of the screen.
    var onScrollToRow: ((Int) -> Void)?
    /// Takes the wheel over the scroller, which scrolls the terminal.
    var onWheel: ((NSEvent) -> Void)?

    private var bar: TerminalScrollbar?
    private var visibility = TerminalScrollerVisibility()
    private var fadeTask: Task<Void, Never>?
    /// When the running fade task hides the scroller.
    private var scheduledFade: ContinuousClock.Instant?
    /// The look drawn last.
    private var shownLook = TerminalScrollerVisibility.Look.hidden
    /// Whether the cursor rect is set, which it is while there is something to scroll.
    private var cursorScrollable = false
    /// Where the pointer holds the knob, from its top.
    private var grab: CGFloat = 0
    private var lastSentRow: Int?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    /// How it looks now.
    var look: TerminalScrollerVisibility.Look {
        visibility.look(at: .now, scrollable: geometry.isScrollable)
    }

    /// Whether the terminal has more output than fits on screen.
    package var isScrollable: Bool {
        geometry.isScrollable
    }

    /// Whether it shows now, thin or wide.
    package var isShown: Bool {
        look != .hidden
    }

    /// Takes the terminal's new position; `byUser` shows the scroller for a moment.
    func update(_ new: TerminalScrollbar?, byUser: Bool) {
        // libghostty reports nearly every frame while a program prints; most reports change nothing here.
        guard new != bar || byUser else { return }
        bar = new
        if byUser { visibility.scrolledAt = .now }
        refresh()
    }

    private var geometry: TerminalScrollerGeometry {
        TerminalScrollerGeometry(
            bar: bar ?? TerminalScrollbar(total: 0, offset: 0, length: 0),
            track: max(0, bounds.height - DesignTokens.Size.scrollerInset * 2)
        )
    }

    private func refresh() {
        let look = self.look
        let alpha: CGFloat = look == .hidden ? 0 : 1
        if alphaValue != alpha {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = TerminalScrollerMetrics.fade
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

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    /// Where the knob is drawn, in the scroller's own flipped space.
    package var knobFrame: NSRect {
        let geometry = self.geometry
        let inset = DesignTokens.Size.scrollerInset
        let width = look == .wide ? DesignTokens.Size.scrollerKnobHover : DesignTokens.Size.scrollerKnob
        return NSRect(
            x: bounds.maxX - inset - width,
            y: inset + geometry.knobTop,
            width: width,
            height: geometry.knobLength
        )
    }

    // MARK: - Drawing

    override package func draw(_ dirtyRect: NSRect) {
        let look = self.look
        guard look != .hidden else { return }
        let inset = DesignTokens.Size.scrollerInset
        if look == .wide {
            let width = DesignTokens.Size.scrollerSlot
            let slot = NSRect(x: bounds.maxX - inset - width, y: inset, width: width, height: geometry.track)
            Theme.Color.scrollerSlot.nsColor.setFill()
            NSBezierPath(roundedRect: slot, xRadius: width / 2, yRadius: width / 2).fill()
        }
        let knob = knobFrame
        let width = knob.width
        (look == .wide ? Theme.Color.scrollerKnobHover : Theme.Color.scrollerKnob).nsColor.setFill()
        NSBezierPath(roundedRect: knob, xRadius: width / 2, yRadius: width / 2).fill()
    }

    // MARK: - Mouse

    /// Clicks reach the terminal under the strip while there is nothing to scroll.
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

    override package func scrollWheel(with event: NSEvent) {
        onWheel?(event)
    }

    override package func mouseDown(with event: NSEvent) {
        let geometry = self.geometry
        guard geometry.isScrollable else { return }
        let y = convert(event.locationInWindow, from: nil).y - DesignTokens.Size.scrollerInset
        visibility.isDragging = true
        lastSentRow = nil
        if y >= geometry.knobTop, y <= geometry.knobTop + geometry.knobLength {
            grab = y - geometry.knobTop
        } else {
            // A click on the track centres the screen there, and a drag goes on from the knob's middle.
            grab = geometry.knobLength / 2
            send(geometry.row(centredOn: y))
        }
        refresh()
    }

    override package func mouseDragged(with event: NSEvent) {
        guard visibility.isDragging else { return }
        let y = convert(event.locationInWindow, from: nil).y - DesignTokens.Size.scrollerInset
        send(geometry.row(knobTop: y - grab))
    }

    override package func mouseUp(with event: NSEvent) {
        guard visibility.isDragging else { return }
        visibility.isDragging = false
        visibility.scrolledAt = .now
        refresh()
    }

    private func send(_ row: Int) {
        guard row != lastSentRow else { return }
        lastSentRow = row
        onScrollToRow?(row)
    }
}
