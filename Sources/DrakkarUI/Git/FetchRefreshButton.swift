import AppKit
import DrakkarCore
import QuartzCore

/// Fetch and refresh at the right end of the Git log's bar: the refresh icon on a 24-point square, as the tree
/// header buttons; while the fetch runs the icon turns and a click does nothing.
final class FetchRefreshButton: FlippedView {
    /// Runs on a click while no fetch runs.
    var onPress: (() -> Void)? {
        get { button.onPress }
        set { button.onPress = newValue }
    }

    private let button = ChromeButton(icon: .refresh, style: .statusIcon)
    private let turning = TurningIconView(icon: .refresh, side: TreeControlsMetrics.icon)

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.iconSize = TreeControlsMetrics.icon
        button.setAccessibilityLabel("Fetch and refresh")
        button.toolTip = Self.idleTip
        turning.isHidden = true
        addSubview(button)
        addSubview(turning)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The square it takes.
    static let side = TreeControlsMetrics.button
    private static let idleTip = "Fetch and refresh"
    private static let fetchingTip = "Fetching…"

    /// True while the fetch runs: the icon turns, muted, with no fill under the pointer.
    var isFetching = false {
        didSet {
            guard isFetching != oldValue else { return }
            // Not disabled-looking: the button is busy, not unavailable, so the turning copy stays muted.
            button.isEnabled = !isFetching
            button.icon = isFetching ? nil : .refresh
            button.toolTip = isFetching ? Self.fetchingTip : Self.idleTip
            turning.isHidden = !isFetching
            turning.isTurning = isFetching
        }
    }

    override func layout() {
        super.layout()
        button.frame = bounds
        let side = TreeControlsMetrics.icon
        turning.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
}

/// An icon drawn in a layer, so it can turn on its centre: clockwise, a turn a second, slower when the user asked
/// for less motion.
private final class TurningIconView: NSView {
    private static let period = 1.0
    private static let reducedPeriod = 3.0
    private static let animationKey = "turn"
    /// The grid ``Icon`` paths are drawn on.
    private static let iconGrid: CGFloat = 24
    private let shape = CAShapeLayer()
    private let icon: Icon

    init(icon: Icon, side: CGFloat) {
        self.icon = icon
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        shape.fillColor = nil
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isTurning = false {
        didSet {
            guard isTurning != oldValue else { return }
            shape.removeAnimation(forKey: Self.animationKey)
            guard isTurning else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            // Negative is clockwise in the layer's y-up space.
            turn.toValue = -2 * CGFloat.pi
            turn.duration =
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Self.reducedPeriod : Self.period
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            shape.add(turn, forKey: Self.animationKey)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        let scale = bounds.width / Self.iconGrid
        // The icon's grid is y-down; the layer's is y-up.
        var flip = CGAffineTransform(translationX: 0, y: bounds.height).scaledBy(x: scale, y: -scale)
        shape.path = icon.path.copy(using: &flip)
        shape.lineWidth = icon.strokeWidth * scale
        paint()
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The stroke in the view's own appearance: a layer's colour is a fixed `CGColor` and does not follow it.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            shape.strokeColor = Theme.Color.textMuted.nsColor.cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
