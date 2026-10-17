import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the scrolling tab strips and their ▾, from the block "Proposal: many tabs scroll" of
/// `Details.dc.html`.
enum TabOverflowMetrics {
    /// The ▾: at least 28 wide, `padding: 0 7px; gap: 5px` around the dot and the 12-point chevron.
    static let buttonMinWidth: CGFloat = 28
    static let buttonPadding: CGFloat = 7
    static let dotGap: CGFloat = 5
    static let chevron: CGFloat = 12
    /// Room before the ▾, after the divider line in front of it.
    static let leadingPadding: CGFloat = 4
    /// Gap between the ▾ and "+".
    static let gap: CGFloat = 2
    /// Points one line of a mouse wheel moves the strip; trackpads give points themselves.
    ///
    /// Not on the board, which draws no motion: about one short tab name per few lines.
    static let wheelLine: CGFloat = 16
    /// A dragged tab within this far of a cut edge moves the strip by `edgeStep` each frame.
    ///
    /// Not on the board either: the board says only that the strip follows a tab dragged to its edge.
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
        return top.rollupRank > 0 ? top : nil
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
            let count = statuses.count(where: { $0.rollupRank == top.rollupRank })
            text += ", \(count) \(top.word)"
        }
        return text
    }
}

/// When a strip scrolls its active tab into view: each time another tab becomes active or the
/// strip gets more or less room; in between the wheel moves the strip away from it freely.
struct RevealTrigger<ID: Equatable> {
    private var id: ID?
    private var room: CGFloat?

    /// True when the active tab `id` of a strip with `room` has not been scrolled into view yet.
    func isDue(id: ID?, room: CGFloat) -> Bool {
        id != self.id || room != self.room
    }

    /// Notes that the active tab `id` is in view in a strip with `room`.
    mutating func done(id: ID?, room: CGFloat) {
        self.id = id
        self.room = room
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

    /// Indices of the spans not wholly in sight.
    func hidden(_ spans: [ClosedRange<CGFloat>]) -> [Int] {
        StripScroll.hidden(spans, offset: offset, viewport: bounds.width)
    }

    /// Scrolls just enough to show `frame`, a tab's frame, whole.
    func reveal(_ frame: NSRect) {
        apply(StripScroll.revealing(frame.minX...frame.maxX, offset: offset, viewport: bounds.width))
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
    private let chevron = IconView(.chevronDown, size: TabOverflowMetrics.chevron, color: Theme.Color.textBody)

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
