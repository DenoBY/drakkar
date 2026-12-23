import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the corner of background activities in the status bar.
enum ActivityCornerMetrics {
    /// `.bt { height: 20px; padding: 0 6px; margin: 0 -6px; border-radius: 4px }`: the hover square reaches 6 points
    /// past the content on each side.
    static let height: CGFloat = DesignTokens.Space.s20
    static let inset = DesignTokens.Space.s6
    static let radius = CGFloat(DesignTokens.Radius.xs)
    /// Between the bar and `3 tasks`.
    static let countGap = DesignTokens.Space.s6
    /// A text label draws its text this far inside its frame.
    static let labelInset = DesignTokens.Space.s2
}

/// The corner of the status bar while background activities run: the main one's bar and, with two or more, their
/// count; its tooltip names the main one, and a click opens the list of all of them (``ActivityPopover``).
///
/// It stands at the right of every status bar and never gives way: a bar places it with ``place(atRight:height:)``, a
/// project window's through ``StatusBarCorner``, and lays its own items out left of what it returns.
final class ActivityCorner: PressControl {
    private let center: ActivityCenter
    private let bar = ActivityBar()
    private let count = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private var loop: ObservationLoop?
    private weak var popover: ActivityPopover?
    /// What the bar shows: whether the corner is up, and its width.
    private var shown: (isUp: Bool, width: CGFloat) = (false, 0)

    init(center: ActivityCenter) {
        self.center = center
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = ActivityCornerMetrics.radius
        [bar, count].forEach(addSubview)
        isHidden = true
        setAccessibilityLabel("Background tasks")
        setAccessibilityIdentifier(Self.identifier)
        onPress = { [weak self] in self?.togglePopover() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The accessibility identifier the scenarios find the corner by.
    static let identifier = "backgroundTasks"

    /// True while an activity shows: the bar gives it its place.
    var isUp: Bool { !isHidden }

    /// The content's width: the bar, and the count with its gap.
    var contentWidth: CGFloat {
        guard isUp else { return 0 }
        let label =
            count.isHidden
            ? 0
            : ActivityCornerMetrics.countGap + count.fittingWidth
                - ActivityCornerMetrics.labelInset * 2
        return Metrics.activityBarWidth + label
    }

    /// Places the corner with its content ending at `right` of its bar, centred in `height`.
    ///
    /// - Returns: Where the content begins: the bar's items end a gap left of it; `right` when no activity shows.
    @discardableResult
    func place(atRight right: CGFloat, height: CGFloat) -> CGFloat {
        guard isUp else { return right }
        let inset = ActivityCornerMetrics.inset
        let content = contentWidth
        let side = ActivityCornerMetrics.height
        frame = NSRect(
            x: right - content - inset,
            y: ((height - side) / 2).rounded(),
            width: content + inset * 2,
            height: side
        )
        return right - content
    }

    private func render() {
        let main = center.main
        let total = center.shown.count
        bar.fraction = main?.progress?.fraction
        count.stringValue = total > 1 ? "\(total) tasks" : ""
        count.isHidden = total < 2
        toolTip = main.map { main in [main.summary] + (total > 1 ? ["+\(total - 1) more"] : []) }?
            .joined(separator: "\n")
        setAccessibilityValue(toolTip)
        isHidden = main == nil
        let now = (isUp, contentWidth)
        if now != shown {
            shown = now
            superview?.needsLayout = true
        }
        needsLayout = true
        paint()
    }

    override func layout() {
        super.layout()
        let inset = ActivityCornerMetrics.inset
        let height = bounds.height
        let barHeight = Metrics.activityBarHeight
        bar.frame = NSRect(
            x: inset,
            y: ((height - barHeight) / 2).rounded(),
            width: Metrics.activityBarWidth,
            height: barHeight
        )
        guard !count.isHidden else { return }
        let x = inset + Metrics.activityBarWidth + ActivityCornerMetrics.countGap - ActivityCornerMetrics.labelInset
        place(count, x: x, height: height, width: count.fittingWidth)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        paint()
    }

    /// The square under the pointer or the open list, the count bright with it.
    private func paint() {
        let isLit = hovering || popover != nil
        layer?.backgroundColor = isLit ? Theme.Color.surfaceSelected.nsColor.cgColor : nil
        count.color = isLit ? Theme.Color.textBody : Theme.Color.textMuted
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    // MARK: - The list

    /// Opens the list over the corner, or closes the open one.
    func togglePopover() {
        if let popover {
            popover.close()
            return
        }
        guard let window, isUp else { return }
        let popover = ActivityPopover(center: center)
        self.popover = popover
        popover.show(in: window, anchor: convert(bounds, to: nil)) { [weak self] in
            self?.popover = nil
            self?.paint()
        }
        paint()
    }
}
