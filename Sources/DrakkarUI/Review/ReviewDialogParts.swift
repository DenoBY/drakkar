import AppKit
import DrakkarCore

/// A button filled with a colour other than the accent: the red Rollback and Delete buttons.
package final class FilledButton: ChromeButton {
    /// Creates a button with dark semibold text on `fill`; disabled it turns grey like a primary button.
    init(_ title: String, fill: RGBA) {
        super.init(title, style: .plain)
        textFont = Typography.button
        textColor = Theme.Color.onAccent
        fillColor = fill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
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
            box.lineWidth = Metrics.borderWidth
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
        Theme.Color.onAccent.nsColor.setStroke()
        mark.stroke()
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
        TextLabel(text, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    }

    /// Wrapped 12-point text, muted unless coloured.
    static func note(_ text: String, color: RGBA = Theme.Color.textMuted) -> TextLabel {
        TextLabel(marked: text, style: DesignTokens.Text.small, color: color).wraps()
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
        ChromeButton("Cancel", style: .plain, onPress: action)
    }
}
