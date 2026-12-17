import AppKit
import DrakkarCore

/// The ring of a radio choice with an accent dot when chosen.
final class RadioRing: NSView {
    var isOn = false {
        didSet { needsDisplay = true }
    }

    /// The dot's diameter.
    private let dot: CGFloat

    init(dot: CGFloat) {
        self.dot = dot
        super.init(frame: .zero)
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
        let inset = (bounds.width - dot) / 2
        Theme.Color.accent.nsColor.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
