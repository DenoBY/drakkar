import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the scrolling tab strips and their ▾.
enum TabOverflowMetrics {
    /// The ▾: at least 28 wide, `padding: 0 7px; gap: 5px` around the dot and the 12-point chevron.
    static let buttonMinWidth: CGFloat = DesignTokens.Size.s28
    static let buttonPadding: CGFloat = DesignTokens.Space.s7
    static let dotGap: CGFloat = DesignTokens.Space.s5
    static let chevron: CGFloat = 12
    /// Room before the ▾, after the divider line in front of it.
    static let leadingPadding: CGFloat = DesignTokens.Space.s4
    /// Gap between the ▾ and "+".
    static let gap: CGFloat = DesignTokens.Space.s2
    /// Points one line of a mouse wheel moves the strip; trackpads give points themselves.
    ///
    /// About one short tab name per few lines.
    static let wheelLine: CGFloat = 16
    /// A dragged tab within this far of a cut edge moves the strip by `edgeStep` each frame.
    static let edgeZone: CGFloat = 24
    static let edgeStep: CGFloat = 8
    /// A frame of the strip following a dragged tab.
    static let edgeFrame: TimeInterval = 1.0 / 60
}

/// The arithmetic of a tab strip whose tabs keep their width and scroll sideways.
enum StripScroll {
    /// `offset` kept inside `content` for a strip `viewport` wide.
    static func clamp(_ offset: CGFloat, content: CGFloat, viewport: CGFloat) -> CGFloat {
        min(max(0, offset), max(0, content - viewport))
    }

    /// The offset nearest to `offset` that shows `span` whole; a span wider than the strip shows
    /// its start.
    static func revealing(_ span: ClosedRange<CGFloat>, offset: CGFloat, viewport: CGFloat) -> CGFloat {
        if span.lowerBound < offset || span.upperBound - span.lowerBound > viewport { return span.lowerBound }
        if span.upperBound > offset + viewport { return span.upperBound - viewport }
        return offset
    }

    /// Indices of the spans not wholly inside the strip scrolled to `offset`.
    static func hidden(_ spans: [ClosedRange<CGFloat>], offset: CGFloat, viewport: CGFloat) -> [Int] {
        // Half a point of slack: frames and offsets are not always whole points.
        let slack: CGFloat = 0.5
        return spans.indices.filter {
            spans[$0].lowerBound < offset - slack || spans[$0].upperBound > offset + viewport + slack
        }
    }

    /// How far a wheel or trackpad event moves the strip: along the axis it moves most on, the
    /// vertical wheel too, in points; positive moves towards the end of the strip.
    static func wheelShift(deltaX: CGFloat, deltaY: CGFloat, precise: Bool) -> CGFloat {
        let delta = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
        return -(precise ? delta : delta * TabOverflowMetrics.wheelLine)
    }

    /// The most important status among the hidden tabs, `nil` when none of them shows a status.
    static func hiddenStatus(_ statuses: [AgentStatus]) -> AgentStatus? {
        let top = AgentStatus.rollup(statuses)
        return top.category > .idle ? top : nil
    }

    /// The tooltip of the ▾: `All tabs: 5 out of sight, 1 working`.
    ///
    /// - Parameters:
    ///   - noun: What the strip holds, `tabs` or `projects`.
    ///   - hidden: How many are out of sight.
    ///   - statuses: Statuses of the hidden ones; the most important is counted.
    /// - Returns: The tooltip text.
    static func hint(noun: String, hidden: Int, statuses: [AgentStatus]) -> String {
        var text = "All \(noun): \(hidden) out of sight"
        if let top = hiddenStatus(statuses) {
            let count = statuses.count(where: { $0.category == top.category })
            // Error, exited and not found are one category; several of them read as errors, as in the
            // status bar. Agents waiting for theirs read as the status bar counts them.
            let word =
                top.isFailure && count > 1 ? "errors" : top.isWaiting ? "waiting" : top.word
            text += ", \(count) \(word)"
        }
        return text
    }

    /// How a strip that scrolls is laid out: its width, how far it is scrolled, what is out of sight.
    struct Fit: Equatable {
        let viewport: CGFloat
        let offset: CGFloat
        /// Indices of the tabs out of sight.
        let hidden: [Int]
        /// Statuses of the tabs out of sight.
        let hiddenStatuses: [AgentStatus]

        /// The dot of the ▾.
        var status: AgentStatus? { StripScroll.hiddenStatus(hiddenStatuses) }
    }

    /// The tabs of a strip that scrolls, as its layout sees them.
    struct Row {
        /// The tabs along the strip, from 0.
        let spans: [ClosedRange<CGFloat>]
        /// Width of all the tabs, with any gap opened among them.
        let content: CGFloat
        /// The status of each tab.
        let statuses: [AgentStatus]

        /// Lays the row out: the ▾ is wider with a dot, which may hide one more tab, so the strip
        /// is as wide as `viewports.plain` unless a tab out of sight at that width shows a status.
        ///
        /// Every width starts from the same `offset`, so a narrower strip keeps an offset a wider
        /// one would have to pull back.
        ///
        /// - Parameters:
        ///   - offset: How far the strip is scrolled now.
        ///   - active: The tab to scroll into view, or `nil` to leave the offset alone.
        ///   - viewports: Widths of the strip before a ▾ without and with a dot.
        /// - Returns: The width, offset and tabs out of sight.
        func fit(offset: CGFloat, revealing active: Int?, viewports: (plain: CGFloat, withDot: CGFloat)) -> Fit {
            let plain = fit(offset: offset, revealing: active, viewport: viewports.plain)
            return plain.status == nil ? plain : fit(offset: offset, revealing: active, viewport: viewports.withDot)
        }

        private func fit(offset: CGFloat, revealing active: Int?, viewport width: CGFloat) -> Fit {
            let viewport = max(0, width)
            var shift = clamp(offset, content: content, viewport: viewport)
            if let active, spans.indices.contains(active) {
                shift = clamp(
                    revealing(spans[active], offset: shift, viewport: viewport),
                    content: content,
                    viewport: viewport
                )
            }
            let hidden = hidden(spans, offset: shift, viewport: viewport)
            let hiddenStatuses = hidden.compactMap { statuses.indices.contains($0) ? statuses[$0] : nil }
            return Fit(viewport: viewport, offset: shift, hidden: hidden, hiddenStatuses: hiddenStatuses)
        }
    }
}

/// When a strip scrolls its active tab into view: each time another tab becomes active, the active
/// one grows, shrinks or moves along the strip, or the strip gets more or less room; in between the
/// wheel, which moves no tab, takes the strip away from it freely.
struct RevealTrigger<ID: Equatable> {
    private var id: ID?
    private var span: ClosedRange<CGFloat>?
    private var room: CGFloat?

    /// True when the active tab `id`, at `span` of a strip with `room`, has not been scrolled into
    /// view yet.
    func isDue(id: ID?, span: ClosedRange<CGFloat>?, room: CGFloat) -> Bool {
        id != self.id || span != self.span || room != self.room
    }

    /// Notes that the active tab `id` at `span` is in view in a strip with `room`.
    mutating func done(id: ID?, span: ClosedRange<CGFloat>?, room: CGFloat) {
        self.id = id
        self.span = span
        self.room = room
    }

    /// Makes the next layout scroll the active tab into view, as when it is picked again from the ▾.
    mutating func reset() {
        self = RevealTrigger()
    }
}

/// The clipped, sideways-scrolling part of a tab strip: tabs keep their width, the wheel (the
/// vertical one too) and the trackpad move them, and no scroller shows.
///
/// Its subviews are laid out from 0 to ``contentWidth`` as if nothing scrolled; the bounds shift
/// by ``offset``, so their frames and points converted into it need no correction.
package final class TabScroller: FlippedView {
    /// Runs after the wheel or ``scroll(by:)`` moved the strip.
    var onScroll: (() -> Void)?
    /// Width of all the tabs side by side.
    var contentWidth: CGFloat = 0 {
        didSet { if contentWidth != oldValue { apply(offset) } }
    }
    private(set) var offset: CGFloat = 0

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True when the tabs do not fit and the strip scrolls.
    var overflows: Bool { contentWidth > bounds.width + 0.5 }

    /// Sets the frame, the width of the tabs and the offset at once; the offset is kept inside them.
    func place(_ frame: NSRect, content: CGFloat, offset: CGFloat) {
        // Each step clamps the offset to what it allows so far; the offset asked for comes last,
        // so a narrower frame set on the way does not pull it back for good.
        self.frame = frame
        contentWidth = content
        apply(offset)
    }

    /// Moves the strip `delta` points towards its end; true when it moved.
    @discardableResult
    func scroll(by delta: CGFloat) -> Bool {
        let before = offset
        apply(offset + delta)
        guard offset != before else { return false }
        onScroll?()
        return true
    }

    /// Moves the strip a step towards the cut edge that `x` along the tabs is near, as for a tab dragged there;
    /// true when it moved.
    @discardableResult
    func scrollAtEdge(near x: CGFloat) -> Bool {
        let visible = x - bounds.minX
        if visible < TabOverflowMetrics.edgeZone { return scroll(by: -TabOverflowMetrics.edgeStep) }
        if visible > bounds.width - TabOverflowMetrics.edgeZone { return scroll(by: TabOverflowMetrics.edgeStep) }
        return false
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        apply(offset)
    }

    override package func scrollWheel(with event: NSEvent) {
        let shift = StripScroll.wheelShift(
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            precise: event.hasPreciseScrollingDeltas
        )
        guard overflows, shift != 0 else {
            super.scrollWheel(with: event)
            return
        }
        scroll(by: shift)
    }

    private func apply(_ value: CGFloat) {
        offset = StripScroll.clamp(value, content: contentWidth, viewport: bounds.width)
        if bounds.origin.x != offset { setBoundsOrigin(NSPoint(x: offset, y: 0)) }
    }
}

/// The ▾ after a strip whose tabs do not all fit: lists every tab; a dot before the chevron shows
/// the most important status among the tabs out of sight.
package final class TabOverflowButton: ChromeButton {
    private let dot = StatusDotView(diameter: Metrics.dotSmall)
    private let chevron = IconView(.chevronDown, size: TabOverflowMetrics.chevron, color: Theme.Color.textMuted)

    // Muted while closed and lit while the list is open, as the other toolbar icons.
    override package var isOn: Bool {
        didSet { chevron.color = isOn ? Theme.Color.textBody : Theme.Color.textMuted }
    }

    init() {
        super.init(style: .toolbar)
        dot.isHidden = true
        [dot, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the dot of `status`, or none.
    func show(status: AgentStatus?) {
        dot.isHidden = status == nil
        if let status { dot.style = status.dotStyle }
        needsLayout = true
    }

    /// The width with the dot of a status or without one.
    static func width(withDot: Bool) -> CGFloat {
        typealias Dims = TabOverflowMetrics
        guard withDot else { return Dims.buttonMinWidth }
        return Dims.buttonPadding * 2 + Metrics.dotSmall + Dims.dotGap + Dims.chevron
    }

    var fittingWidth: CGFloat { Self.width(withDot: !dot.isHidden) }

    override package func layout() {
        super.layout()
        typealias Dims = TabOverflowMetrics
        let height = bounds.height
        let content = dot.isHidden ? Dims.chevron : Metrics.dotSmall + Dims.dotGap + Dims.chevron
        var x = ((bounds.width - content) / 2).rounded()
        if !dot.isHidden {
            dot.frame = NSRect(
                x: x,
                y: (height - Metrics.dotSmall) / 2,
                width: Metrics.dotSmall,
                height: Metrics.dotSmall
            )
            x += Metrics.dotSmall + Dims.dotGap
        }
        chevron.frame = NSRect(x: x, y: (height - Dims.chevron) / 2, width: Dims.chevron, height: Dims.chevron)
    }
}
