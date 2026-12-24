import AppKit
import DrakkarCore

/// The thin bar of a background activity: the share done filled, or a segment that runs while the share is unknown.
///
/// `border-control` track, `status-working` fill, radius 2; the segment is 35% of the track and crosses it in 1.3 s
/// (`@keyframes slide`). It stands still when the user asked for less motion.
package final class ActivityBar: Surface {
    /// The share done, 0 to 1; `nil` runs the segment.
    package var fraction: Double? {
        didSet {
            guard fraction != oldValue else { return }
            if (fraction == nil) != (oldValue == nil) { updateRun() }
            needsLayout = true
        }
    }
    package var fillColor: RGBA? {
        get { fill.background }
        set { if fill.background != newValue { fill.background = newValue } }
    }
    private let fill: Surface
    /// The track's width the running segment last started across.
    private var runWidth: CGFloat?

    /// Makes a bar in the activities' colours, or in `track` and `fill`, such as an update's download.
    package init(track: RGBA = Theme.Color.borderControl, fill: RGBA = Theme.Color.statusWorking) {
        self.fill = Surface(background: fill, cornerRadius: ActivityBarMetrics.radius)
        super.init(background: track, cornerRadius: ActivityBarMetrics.radius)
        addSubview(self.fill)
        updateRun()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        runWidth = nil
        updateRun()
    }

    override package func layout() {
        super.layout()
        let width = fraction.map { bounds.width * $0 } ?? bounds.width * ActivityBarMetrics.segment
        fill.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        // A new layout of the same width leaves the segment running where it is.
        if runWidth != bounds.width { updateRun() }
    }

    /// Runs the segment across the track while the share is unknown.
    private func updateRun() {
        let key = "slide"
        fill.wantsLayer = true
        guard let layer = fill.layer else { return }
        layer.removeAnimation(forKey: key)
        runWidth = nil
        guard fraction == nil, window != nil, bounds.width > 0,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { return }
        let segment = bounds.width * ActivityBarMetrics.segment
        let slide = CABasicAnimation(keyPath: "position.x")
        // From just left of the track to just past its right end, wherever the view's layer has its anchor.
        let anchor = layer.anchorPoint.x * segment
        slide.fromValue = -segment + anchor
        slide.toValue = bounds.width + anchor
        slide.duration = ActivityBarMetrics.slide
        slide.repeatCount = .infinity
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(slide, forKey: key)
        runWidth = bounds.width
    }
}

/// Sizes of the bar of a background activity.
enum ActivityBarMetrics {
    static let radius = DesignTokens.Radius.full(side: Metrics.activityBarHeight)
    /// The running segment: `width: 35%`.
    static let segment: CGFloat = 0.35
    /// `animation: slide 1.3s ease-in-out infinite`.
    static let slide: CFTimeInterval = 1.3
}
