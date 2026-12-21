import AppKit
import DrakkarCore

enum RadioMetrics {
    static let size: CGFloat = 14
    static let dot: CGFloat = 6
    static let thickRing: CGFloat = 4
}

/// The ring of a radio choice with an accent dot when chosen.
final class RadioRing: NSView {
    var isOn = false {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: RadioMetrics.size, height: RadioMetrics.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        (isOn ? Theme.Color.accent : Theme.Color.borderControl).nsColor.setStroke()
        ring.lineWidth = Metrics.borderWidth
        ring.stroke()
        guard isOn else { return }
        let inset = (bounds.width - RadioMetrics.dot) / 2
        Theme.Color.accent.nsColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
