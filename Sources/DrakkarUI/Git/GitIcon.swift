import AppKit
import DrakkarCore

/// An ``Icon`` as the Git screens draw it: sized by its frame, every path at the common stroke, a solid icon filled
/// only when given a fill.
final class GitIconView: NSView {
    var icon: Icon {
        didSet { needsDisplay = true }
    }
    var color: RGBA {
        didSet { needsDisplay = true }
    }
    var fill: RGBA? {
        didSet { needsDisplay = true }
    }

    init(_ icon: Icon, color: RGBA = Theme.Color.textMuted, fill: RGBA? = nil) {
        self.icon = icon
        self.color = color
        self.fill = fill
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Self.draw(icon, color: color, fill: fill, in: bounds)
    }

    /// Draws `icon` centred in `rect` of the current flipped context, as the view shows it.
    static func draw(_ icon: Icon, color: RGBA, fill: RGBA? = nil, in rect: NSRect) {
        icon.draw(
            in: rect,
            color: color.nsColor,
            lineWidth: Metrics.iconStroke,
            fill: fill?.nsColor,
            fillRule: .winding
        )
    }
}
