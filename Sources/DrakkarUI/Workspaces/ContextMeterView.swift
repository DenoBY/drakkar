import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the context meter, from the WORKSPACES row in `SettingsUpdates.dc.html` ("данные строки
/// в Drakkar": `width: 24px; height: 4px; border-radius: 2px`, `gap: 5px` to the text).
enum ContextMeterMetrics {
    static let barWidth: CGFloat = 24
    static let barHeight: CGFloat = 4
    static let barRadius: CGFloat = 2
    static let textGap: CGFloat = 5
    /// `NSTextField` keeps 2 points on each side of its text; gaps are measured from the text itself.
    static let labelInset: CGFloat = 2
}

/// `▬ context 81%` under a sidebar row's note: a short bar and the share, yellow from 50%, coral from 75%.
final class ContextMeterView: Surface {
    private let track = Surface(background: Theme.Color.surfacePressed, cornerRadius: ContextMeterMetrics.barRadius)
    private let fill = Surface()
    private let label = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.statusWaiting)
    private var meter: ContextMeter?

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
        label.stringValue = "context \(meter.percent)%"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = ContextMeterMetrics
        let height = bounds.height
        track.frame = NSRect(x: 0, y: (height - Dims.barHeight) / 2, width: Dims.barWidth, height: Dims.barHeight)
        let share = CGFloat(min(max(meter?.percent ?? 0, 0), 100)) / 100
        fill.frame = NSRect(x: 0, y: 0, width: (Dims.barWidth * share).rounded(), height: Dims.barHeight)
        let labelX = Dims.barWidth + Dims.textGap - Dims.labelInset
        label.frame = NSRect(x: labelX, y: 0, width: max(0, bounds.width - labelX), height: height)
    }
}
