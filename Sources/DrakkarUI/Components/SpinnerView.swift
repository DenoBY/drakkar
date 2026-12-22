import AppKit
import DrakkarCore
import QuartzCore

enum SpinnerMetrics {
    static let diameter: CGFloat = 12
    static let line: CGFloat = 1.5
    static let secondsPerTurn: CFTimeInterval = 1
}

/// A ring with a brighter arc going round it, still when the user asked for less motion.
final class SpinnerView: NSView {
    private static let animationKey = "spin"
    private let ring = CAShapeLayer()
    private let arc = CAShapeLayer()

    private let diameter: CGFloat
    private let lineWidth: CGFloat

    /// A spinner `diameter` across with a `line`-wide ring, its arc in `arc`.
    init(diameter: CGFloat, line: CGFloat, arc color: RGBA) {
        self.diameter = diameter
        lineWidth = line
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        for (shape, stroke) in [(ring, Theme.Color.borderControl), (arc, color)] {
            shape.fillColor = nil
            shape.strokeColor = stroke.nsColor.cgColor
            shape.lineWidth = line
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize { NSSize(width: diameter, height: diameter) }

    /// Starts or stops the arc.
    var isSpinning = false {
        didSet {
            guard isSpinning != oldValue else { return }
            arc.removeAnimation(forKey: Self.animationKey)
            guard isSpinning, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * CGFloat.pi
            turn.duration = SpinnerMetrics.secondsPerTurn
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            arc.add(turn, forKey: Self.animationKey)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = lineWidth / 2
        let circle = bounds.insetBy(dx: inset, dy: inset)
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: circle, transform: nil)
        arc.frame = bounds
        let path = CGMutablePath()
        // A quarter of the circle at the top.
        path.addArc(
            center: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: circle.width / 2,
            startAngle: .pi / 4,
            endAngle: .pi * 3 / 4,
            clockwise: false
        )
        arc.path = path
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
