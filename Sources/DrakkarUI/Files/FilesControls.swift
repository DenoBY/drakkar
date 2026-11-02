import AppKit
import DrakkarCore

/// Icons of the Files mode that the shared icon set does not have, as SVG paths on 24 points.
enum FilesIcon {
    static let arrowUp = "M12 19V5M6 11l6-6 6 6"
    static let arrowDown = "M12 5v14M6 13l6 6 6-6"
    static let chevronUp = "m6 15 6-6 6 6"
    static let chevronDown = "m6 9 6 6 6-6"
    static let replace = "M4 7h11a4 4 0 0 1 0 8H8M11 12l-3 3 3 3"
    /// The circled `!` of the failed-save banner.
    static let alert = "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0zM12 7v6M12 16.5v.5"
}

/// A small square button that strokes an SVG path, filled while hovered or pressed.
final class PathButton: NSControl {
    var onPress: (() -> Void)?
    var color: RGBA = Theme.Color.textBody {
        didSet { needsDisplay = true }
    }
    private let path: CGPath
    private let iconSize: CGFloat
    private let lineWidth: CGFloat
    private var hovering = false
    private var pressing = false

    init(path data: String, iconSize: CGFloat, lineWidth: CGFloat = 2) {
        path = SVGPath.path(data)
        self.iconSize = iconSize
        self.lineWidth = lineWidth
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, hovering || pressing {
            Theme.Color.surfaceSelected.nsColor.setFill()
            let radius = CGFloat(DesignTokens.Radius.sm)
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = iconSize / 24
        context.saveGState()
        context.translateBy(x: (bounds.width - iconSize) / 2, y: (bounds.height - iconSize) / 2)
        context.scaleBy(x: scale, y: scale)
        context.addPath(path)
        context.setStrokeColor((isEnabled ? color : Theme.Color.textDisabled).nsColor.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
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
    private let fontSize: CGFloat

    init(_ label: String, hint: String, fontSize: CGFloat) {
        self.label = label
        self.hint = hint
        self.fontSize = fontSize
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
            .font: DesignTokens.Text.monoSmall.resized(to: fontSize),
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

/// A one-line text field without its own chrome, for the panels' query rows.
class PlainField: NSTextField {
    /// Keys the panel handles before the field: ↑ ↓ ↵ ⇥ Esc.
    var onCommand: ((Selector) -> Bool)?

    init(font: NSFont, placeholder: String) {
        super.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        self.font = font
        textColor = Theme.Color.textPrimary.nsColor
        cell?.isScrollable = true
        cell?.wraps = false
        placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
