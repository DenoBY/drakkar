import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the context meter of a sidebar row: `width: 24px; height: 4px; border-radius: 2px`,
/// `gap: 5px` to the text.
enum ContextMeterMetrics {
    static let barWidth: CGFloat = 24
    static let barHeight: CGFloat = 4
    static let barRadius = DesignTokens.Radius.full(side: barHeight)
    static let textGap: CGFloat = DesignTokens.Space.s5
    /// `NSTextField` keeps 2 points on each side of its text; gaps are measured from the text itself.
    static let labelInset: CGFloat = 2
    /// The line it takes: the note's.
    static let height: CGFloat = DesignTokens.Space.s16
}

/// `▬ 81%` on a sidebar row: a short bar and the share, yellow from 50%, coral from 75%; its tooltip
/// says what it measures.
final class ContextMeterView: Surface {
    private let track = Surface(background: Theme.Color.surfacePressed, cornerRadius: ContextMeterMetrics.barRadius)
    private let fill = Surface()
    private let label = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.statusWaiting)
    private var meter: ContextMeter?
    /// False on a row too narrow for the bar: the share alone stays, with its tooltip.
    var showsBar = true {
        didSet {
            guard showsBar != oldValue else { return }
            track.isHidden = !showsBar
            needsLayout = true
        }
    }

    init() {
        super.init()
        track.addSubview(fill)
        track.clipsToBounds = true
        [track, label].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ meter: ContextMeter) {
        guard meter != self.meter else { return }
        self.meter = meter
        let color = meter.level == .critical ? Theme.Color.statusError : Theme.Color.statusWaiting
        fill.background = color
        label.color = color
        label.stringValue = "\(meter.percent)%"
        toolTip = Self.hint(meter)
        needsLayout = true
    }

    /// `Context 81% full`: the meter's tooltip, which VoiceOver reads too.
    static func hint(_ meter: ContextMeter) -> String {
        "Context \(meter.percent)% full"
    }

    /// The width from the bar to the end of the share's text.
    var fittingWidth: CGFloat {
        typealias Dims = ContextMeterMetrics
        return Dims.barWidth + Dims.textGap + shareWidth
    }

    /// The width of the share's text.
    var shareWidth: CGFloat { label.fittingWidth - ContextMeterMetrics.labelInset * 2 }

    override func isAccessibilityElement() -> Bool { meter != nil }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? { meter.map(Self.hint) }

    override func layout() {
        super.layout()
        typealias Dims = ContextMeterMetrics
        let height = bounds.height
        track.frame = NSRect(x: 0, y: (height - Dims.barHeight) / 2, width: Dims.barWidth, height: Dims.barHeight)
        let share = CGFloat(min(max(meter?.percent ?? 0, 0), 100)) / 100
        fill.frame = NSRect(x: 0, y: 0, width: (Dims.barWidth * share).rounded(), height: Dims.barHeight)
        let labelX = (showsBar ? Dims.barWidth + Dims.textGap : 0) - Dims.labelInset
        place(label, x: labelX, height: height, width: max(0, bounds.width - labelX + Dims.labelInset))
    }
}
