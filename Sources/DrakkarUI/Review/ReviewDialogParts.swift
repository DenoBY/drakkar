import AppKit
import DrakkarCore

/// A button filled with a colour other than the accent: the red Rollback and Delete buttons.
package final class FilledButton: ChromeButton {
    private let fill: RGBA

    /// Creates a button with dark semibold text on `fill`; disabled it turns grey.
    init(_ title: String, fill: RGBA) {
        self.fill = fill
        super.init(title, style: .plain)
        textFont = Typography.button
        textColor = Theme.Color.backdrop
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isEnabled: Bool {
        didSet { textColor = isEnabled ? Theme.Color.backdrop : Theme.Color.textMuted }
    }

    override package func draw(_ dirtyRect: NSRect) {
        let radius = CGFloat(DesignTokens.Radius.sm)
        (isEnabled ? fill : Theme.Color.surfacePressed).nsColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        super.draw(dirtyRect)
    }
}

/// A 14-point check box that can also show a mixed state (`–`), for the Rollback tree.
final class TickBox: NSView {
    enum State { case off, on, mixed }

    var state: State = .off {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Metrics.checkboxSize, height: Metrics.checkboxSize)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = DesignTokens.Radius.xs
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        guard state != .off else {
            Theme.Color.borderControl.nsColor.setStroke()
            box.lineWidth = 1
            box.stroke()
            return
        }
        Theme.Color.accent.nsColor.setFill()
        box.fill()
        let mark = NSBezierPath()
        let width = bounds.width
        let height = bounds.height
        let points = (state == .on ? ReviewMetrics.tick : ReviewMetrics.dash).map {
            NSPoint(x: width * $0.x, y: height * $0.y)
        }
        for (index, point) in points.enumerated() {
            if index == 0 { mark.move(to: point) } else { mark.line(to: point) }
        }
        mark.lineWidth = Metrics.iconStroke
        mark.lineCapStyle = .round
        mark.lineJoinStyle = .round
        Theme.Color.backdrop.nsColor.setStroke()
        mark.stroke()
    }
}

/// An icon drawn from SVG path data the shared ``Icon`` set does not have, such as the warning sign.
final class PathIcon: NSView {
    /// The warning triangle of LOST WITH IT.
    static let warning = "M12 4 2.5 20h19zM12 10v4M12 17v.5"
    /// The fork of an agent's copy in the Delete plan.
    static let fork =
        "M8 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M20 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M14 19a2 2 0 1 1-4 0 2 2 0 0 1 4 0"
        + "M6 7v1a4 4 0 0 0 4 4h4a4 4 0 0 0 4-4V7M12 12v5"

    private let path: CGPath
    private let color: RGBA
    private let size: CGFloat

    init(_ data: String, size: CGFloat, color: RGBA) {
        path = SVGPath.path(data)
        self.color = color
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: size, height: size)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(bounds.width, bounds.height) / 24
        context.scaleBy(x: scale, y: scale)
        context.addPath(path)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(Metrics.iconStroke)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }
}

/// Views placed in one row left to right, sized to fit: the title accessories of the dialogs.
final class InlineRow: FlippedView {
    private let parts: [(NSView, CGFloat)]

    /// Creates the row; each part has the gap before it.
    init(_ parts: [(NSView, CGFloat)]) {
        self.parts = parts
        super.init(frame: .zero)
        parts.forEach { addSubview($0.0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func width(of view: NSView) -> CGFloat {
        if let label = view as? TextLabel { return label.fittingWidth }
        return view.fittingSize.width
    }

    override var fittingSize: NSSize {
        let width = parts.reduce(CGFloat(0)) { $0 + $1.1 + Self.width(of: $1.0) }
        let height = parts.map { $0.0.fittingSize.height }.max() ?? 0
        return NSSize(width: width, height: height)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (view, gap) in parts {
            x += gap
            let width = Self.width(of: view)
            place(view, x: x, height: bounds.height, width: width)
            x += width
        }
    }
}

/// Small views the review dialogs share.
enum DialogParts {
    /// A caps label: `REMOVED`, `LOST WITH IT`.
    static func caps(_ text: String) -> TextLabel {
        let style = DesignTokens.Text.labelCaps
        let label = TextLabel(text, style: style, color: Theme.Color.textMuted)
        label.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: style.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: style.tracking * style.size,
            ]
        )
        return label
    }

    /// Wrapped 12-point text, muted unless coloured.
    static func note(_ text: String, color: RGBA = Theme.Color.textMuted) -> TextLabel {
        TextLabel(text, style: DesignTokens.Text.small, color: color).wraps()
    }

    /// The purple branch icon and a mono name: `⑂ main`.
    static func branch(_ name: String, size: CGFloat = ReviewMetrics.branchIcon) -> InlineRow {
        InlineRow([
            (IconView(.branch, size: size, color: Theme.Color.statusRemote), 0),
            (TextLabel(name, font: Typography.monoRow, color: Theme.Color.textPrimary), DesignTokens.Space.s6),
        ])
    }

    /// The footer buttons: Cancel and the main action.
    static func cancel(_ action: @escaping () -> Void) -> ChromeButton {
        let button = ChromeButton("Cancel", style: .plain, onPress: action)
        button.toolTip = "Esc"
        return button
    }
}
