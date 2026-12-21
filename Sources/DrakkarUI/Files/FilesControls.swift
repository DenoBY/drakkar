import AppKit
import DrakkarCore

/// A small square button that strokes an SVG path, by default filled while hovered or pressed.
final class PathButton: NSControl {
    /// How the button draws besides its path and size; the default fits a path on 24 points.
    struct Look {
        /// When the rounded square behind the path is filled.
        enum Fill {
            case whileHoveredOrPressed
            case whileHovered
            case never
        }

        /// How thick the path is stroked.
        enum Stroke {
            /// In the path's own units, scaled with it.
            case viewBox(CGFloat)
            /// In points, whatever the scale.
            case points(CGFloat)
        }

        /// The side of the square the path is drawn on.
        var viewBox: CGFloat = 24
        var stroke = Stroke.viewBox(2)
        var fill = Fill.whileHoveredOrPressed
        var fillRadius = CGFloat(DesignTokens.Radius.sm)
        /// The path's colour under the mouse; `nil` keeps ``PathButton/color``.
        var hoverColor: RGBA?
    }

    var onPress: (() -> Void)?
    var color: RGBA = Theme.Color.textBody {
        didSet { needsDisplay = true }
    }
    private let path: CGPath
    private let iconSize: CGFloat
    private let look: Look
    private var hovering = false
    private var pressing = false

    init(path data: String, iconSize: CGFloat, look: Look) {
        path = SVGPath.path(data)
        self.iconSize = iconSize
        self.look = look
        super.init(frame: .zero)
    }

    convenience init(path data: String, iconSize: CGFloat, lineWidth: CGFloat = 2) {
        self.init(path: data, iconSize: iconSize, look: Look(stroke: .viewBox(lineWidth)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let filled =
            switch look.fill {
            case .whileHoveredOrPressed: hovering || pressing
            case .whileHovered: hovering
            case .never: false
            }
        if isEnabled, filled {
            Theme.Color.surfaceSelected.nsColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: look.fillRadius, yRadius: look.fillRadius).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = iconSize / look.viewBox
        let stroke: RGBA
        if !isEnabled {
            stroke = Theme.Color.textDisabled
        } else {
            stroke = hovering ? look.hoverColor ?? color : color
        }
        context.saveGState()
        context.translateBy(x: (bounds.width - iconSize) / 2, y: (bounds.height - iconSize) / 2)
        context.scaleBy(x: scale, y: scale)
        context.addPath(path)
        context.setStrokeColor(stroke.nsColor.cgColor)
        switch look.stroke {
        case .viewBox(let width): context.setLineWidth(width)
        case .points(let width): context.setLineWidth(width / scale)
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override var isEnabled: Bool {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        if isEnabled { addPointingHand() }
    }

    override func mouseDown(with event: NSEvent) {
        pressing = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        pressing = false
        needsDisplay = true
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? toolTip }

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

/// A transparent view that draws with a closure; clicks go to the view under it.
///
/// ``Surface`` draws its fill through its layer and never calls `draw(_:)`, so a surface that
/// draws content of its own puts one of these on top.
final class DrawingView: FlippedView {
    private let drawing: (NSRect) -> Void

    init(_ drawing: @escaping (NSRect) -> Void) {
        self.drawing = drawing
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        drawing(dirtyRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A mono toggle of the find options: `Aa`, `W`, `.*`.
final class OptionToggle: NSControl {
    var onToggle: ((Bool) -> Void)?
    var isOn = false {
        didSet { needsDisplay = true }
    }
    /// The shortcut Settings › Keymap gives the toggle, which its tooltip names.
    var keys: String? {
        didSet { toolTip = keys.map { "\(hint) (\($0))" } ?? hint }
    }
    private let label: String
    private let hint: String
    private let style: TextStyle

    init(_ label: String, hint: String, style: TextStyle) {
        self.label = label
        self.hint = hint
        self.style = style
        super.init(frame: .zero)
        toolTip = hint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if isOn {
            Theme.Color.surfacePressed.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.xs)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.nsFont,
            .foregroundColor: (isOn ? Theme.Color.textPrimary : Theme.Color.textMuted).nsColor,
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseDown(with event: NSEvent) {
        toggle()
    }

    /// Flips the option as a click does.
    func toggle() {
        isOn.toggle()
        onToggle?(isOn)
    }
}

extension SyntaxLanguage {
    /// The language as people write it, for the status bar: `Python`, `TypeScript`.
    var displayName: String {
        let names = [
            "javascript": "JavaScript", "typescript": "TypeScript", "tsx": "TSX", "php": "PHP", "csharp": "C#",
            "sql": "SQL", "json": "JSON", "yaml": "YAML", "toml": "TOML", "c": "C", "cpp": "C++", "html": "HTML",
            "css": "CSS", "dotenv": ".env",
        ]
        return names[name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension Icon {
    /// Strokes the icon into `rect` of the current flipped context, as ``IconView`` does.
    func draw(in rect: NSRect, color: RGBA) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(rect.width, rect.height) / 24
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        context.addPath(path)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }
}
