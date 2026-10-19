import AppKit
import DrakkarCore
import DrakkarState

/// Icons of the Sessions mode that the shared ``Icon`` set does not have, on the 24-point grid.
enum SessionGlyph {
    static let chevronUp = "m6 15 6-6 6 6"
    static let chevronDown = "m6 9 6 6 6-6"
    static let chevronLeft = "m15 6-6 6 6 6"
    static let close = "M6 6l12 12M18 6 6 18"
    static let search = "M18 11a7 7 0 1 1-14 0 7 7 0 0 1 14 0zm2 9-3.5-3.5"
    static let tick = "m5 12 5 5 9-10"
    /// Stroke of the glyphs on their 24-point grid.
    static let lineWidth: CGFloat = 2

    /// Every glyph above, parsed once.
    private static let paths: [String: CGPath] = Dictionary(
        uniqueKeysWithValues: [chevronUp, chevronDown, chevronLeft, close, search, tick].map { ($0, SVGPath.path($0)) }
    )

    /// The parsed path of one of the glyphs above.
    static func path(_ data: String) -> CGPath {
        paths[data] ?? SVGPath.path(data)
    }

    /// Strokes `data` into `rect` with round caps and joins.
    static func draw(_ data: String, in rect: NSRect, color: NSColor, width: CGFloat = lineWidth) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(rect.width, rect.height) / 24
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        context.addPath(path(data))
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }
}

/// A button of the Sessions screens: 12-point text with an optional icon and key hint.
///
/// Sizes vary between the bars (24, 26 and 28 points tall, padding 8 to 14), so the owner sets the
/// frame from ``fittingWidth``.
final class SessionButton: NSControl {
    enum Look {
        /// Control border, primary text: Fork, View, Find.
        case bordered
        /// Accent fill, dark semibold text: Continue, Rename.
        case accent
        /// Icon only, no border: the arrows and × of the find bar.
        case icon
    }

    var title: String {
        didSet { changed() }
    }
    var keyHint: String? {
        didSet { changed() }
    }
    /// Pressed look, for a toggle that is on (Find while the find bar is open).
    var isOn = false {
        didSet { needsDisplay = true }
    }
    var onPress: (() -> Void)?
    /// Icon colour; muted for the × of the find bar, body for the arrows.
    var iconColor = Theme.Color.textBody {
        didSet { needsDisplay = true }
    }
    let look: Look
    private let glyph: String?
    private let glyphSize: CGFloat
    private let padding: CGFloat
    private var hovering = false
    private var pressing = false

    init(
        _ title: String = "",
        look: Look = .bordered,
        glyph: String? = nil,
        glyphSize: CGFloat = SessionScreenMetrics.buttonIcon,
        padding: CGFloat = SessionScreenMetrics.buttonPadding,
        onPress: (() -> Void)? = nil
    ) {
        self.title = title
        self.look = look
        self.glyph = glyph
        self.glyphSize = glyphSize
        self.padding = padding
        self.onPress = onPress
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var isEnabled: Bool {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private func changed() {
        needsDisplay = true
        superview?.needsLayout = true
    }

    private var labelFont: NSFont {
        look == .accent ? SessionFonts.accentButton : DesignTokens.Text.small.nsFont
    }

    private var textColor: RGBA {
        if !isEnabled { return look == .accent ? Theme.Color.textMuted : Theme.Color.textDisabled }
        return look == .accent ? Theme.Color.backdrop : Theme.Color.textPrimary
    }

    private var titleSize: NSSize {
        title.isEmpty ? .zero : (title as NSString).size(withAttributes: [.font: labelFont])
    }

    private var hintSize: NSSize {
        guard let keyHint else { return .zero }
        return (keyHint as NSString).size(withAttributes: [.font: DesignTokens.Text.monoSmall.nsFont])
    }

    /// Width of the title, icon and key hint with the padding on both sides.
    var fittingWidth: CGFloat {
        let gap = SessionScreenMetrics.buttonGap
        var width = padding * 2 + ceil(titleSize.width)
        if glyph != nil { width += glyphSize + (title.isEmpty ? 0 : gap) }
        if keyHint != nil { width += gap + ceil(hintSize.width) }
        return ceil(width)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = DesignTokens.Radius.sm
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        switch look {
        case .accent:
            (isEnabled ? Theme.Color.accent : Theme.Color.fillDisabled).nsColor.setFill()
            shape.fill()
        case .bordered, .icon:
            if isOn || (isEnabled && (pressing || hovering)) {
                (isOn || pressing ? Theme.Color.surfacePressed : Theme.Color.surfaceSelected).nsColor.setFill()
                shape.fill()
            }
            if look == .bordered {
                let border = NSBezierPath(
                    roundedRect: bounds.insetBy(dx: SessionLine.width / 2, dy: SessionLine.width / 2),
                    xRadius: radius,
                    yRadius: radius
                )
                Theme.Color.borderControl.nsColor.setStroke()
                border.lineWidth = SessionLine.width
                border.stroke()
            }
        }
        let gap = SessionScreenMetrics.buttonGap
        let content = fittingWidth - padding * 2
        var x = look == .icon ? (bounds.width - glyphSize) / 2 : (bounds.width - content) / 2
        if let glyph {
            let rect = NSRect(x: x, y: (bounds.height - glyphSize) / 2, width: glyphSize, height: glyphSize)
            let color = look == .icon && isEnabled ? iconColor : textColor
            SessionGlyph.draw(glyph, in: rect, color: color.nsColor)
            x += glyphSize + (title.isEmpty ? 0 : gap)
        }
        if !title.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: labelFont, .foregroundColor: textColor.nsColor,
            ]
            (title as NSString).draw(
                at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2),
                withAttributes: attributes
            )
            x += ceil(titleSize.width) + gap
        }
        if let keyHint {
            let quiet = isOn ? Theme.Color.textBody : Theme.Color.textMuted
            let color = isEnabled && look != .accent ? quiet : textColor
            let attributes: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: color.nsColor,
            ]
            (keyHint as NSString).draw(
                at: NSPoint(x: x, y: (bounds.height - hintSize.height) / 2),
                withAttributes: attributes
            )
        }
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

    override func resetCursorRects() {
        if isEnabled { addPointingHand() }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let fire = pressing && bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        needsDisplay = true
        if fire, isEnabled { onPress?() }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { title.isEmpty ? toolTip : title }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// A plain text field in the look of the Sessions bars: no border or background of its own.
final class BareField: NSTextField {
    init(font: NSFont, placeholder: String) {
        super.init(frame: .zero)
        self.font = font
        textColor = Theme.Color.textPrimary.nsColor
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        lineBreakMode = .byTruncatingTail
        cell?.isScrollable = true
        placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// One line of the status bars of the Sessions mode: mono 11, muted, with coloured marks.
enum StatusText {
    /// `text` in the status bar style, with `mark` before it in `markColor`.
    static func make(_ text: String, mark: String? = nil, markColor: RGBA = Theme.Color.statusRemote)
        -> NSAttributedString
    {
        let font = DesignTokens.Text.monoSmall.nsFont
        let result = NSMutableAttributedString()
        if let mark {
            result.append(
                NSAttributedString(string: mark + " ", attributes: [.font: font, .foregroundColor: markColor.nsColor])
            )
        }
        result.append(
            NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        return result
    }
}

/// A flipped view with a fill and 1-point divider lines on some edges, drawn inside its bounds.
///
/// The Sessions views derive from it rather than from the kit's `Surface`: an internal subclass
/// of that package class does not build (see the workaround note on `Surface`).
class Panel: NSView {
    var fill: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Edges with a divider line.
    var edges: NSRectEdge.Set = [] {
        didSet { needsDisplay = true }
    }
    /// A 1-point border all around, following the corners.
    var border: RGBA? {
        didSet { needsDisplay = true }
    }
    var radius: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    init(fill: RGBA? = nil, edges: NSRectEdge.Set = [], border: RGBA? = nil, radius: CGFloat = 0) {
        self.fill = fill
        self.edges = edges
        self.border = border
        self.radius = radius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let fill {
            fill.nsColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        if let border {
            let path = NSBezierPath(
                roundedRect: bounds.insetBy(dx: SessionLine.width / 2, dy: SessionLine.width / 2),
                xRadius: radius,
                yRadius: radius
            )
            border.nsColor.setStroke()
            path.lineWidth = SessionLine.width
            path.stroke()
        }
        Theme.Color.borderDivider.nsColor.setFill()
        if edges.contains(.top) { NSRect(x: 0, y: 0, width: bounds.width, height: SessionLine.width).fill() }
        if edges.contains(.bottom) {
            NSRect(x: 0, y: bounds.height - SessionLine.width, width: bounds.width, height: SessionLine.width).fill()
        }
        // Vertical lines stop at the horizontal ones, so a corner is not drawn twice.
        let top = edges.contains(.top) ? SessionLine.width : 0
        let sideHeight = max(bounds.height - top - (edges.contains(.bottom) ? SessionLine.width : 0), 0)
        if edges.contains(.left) { NSRect(x: 0, y: top, width: SessionLine.width, height: sideHeight).fill() }
        if edges.contains(.right) {
            NSRect(x: bounds.width - SessionLine.width, y: top, width: SessionLine.width, height: sideHeight).fill()
        }
    }
}

/// A status bar of the Sessions mode: the Git log toggle, labels on the left, labels on the right,
/// as the project's bar.
class SessionsBarView: Panel {
    private var left: [TextLabel] = []
    private var right: [TextLabel] = []

    init(project: ProjectStore) {
        super.init(fill: Theme.Color.surfaceTitlebar, edges: [.top])
    }

    /// Shows `left` from the left edge and `right` ending at the right edge.
    func show(left newLeft: [NSAttributedString], right newRight: [NSAttributedString]) {
        left = reuse(left, count: newLeft.count)
        right = reuse(right, count: newRight.count)
        zip(left, newLeft).forEach { $0.attributedStringValue = $1 }
        zip(right, newRight).forEach { $0.attributedStringValue = $1 }
        needsLayout = true
    }

    private func reuse(_ labels: [TextLabel], count: Int) -> [TextLabel] {
        var labels = labels
        while labels.count > count { labels.removeLast().removeFromSuperview() }
        while labels.count < count {
            let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
            addSubview(label)
            labels.append(label)
        }
        return labels
    }

    override func layout() {
        super.layout()
        typealias Dims = SessionStatusMetrics
        var x = Dims.padding
        for label in left {
            let width = label.fittingWidth
            place(label, x: x, height: bounds.height, width: width)
            x += width + Dims.gap - Dims.labelSlack
        }
        var end = bounds.width - Dims.padding
        for label in right.reversed() {
            let width = label.fittingWidth
            place(label, x: end - width, height: bounds.height, width: width)
            end -= width + Dims.gap - Dims.labelSlack
        }
    }
}

/// Renders a view through an ``ObservationLoop`` only while it is on screen.
///
/// A render that finds the view hidden reads nothing, so the loop stops following the stores;
/// ``viewDidUnhide()`` starts it again with a fresh render.
final class VisibleRendering {
    private weak var view: NSView?
    private let render: () -> Void
    private var loop: ObservationLoop?
    private var isStale = false

    /// Starts rendering `view`; `render` runs at once when the view is not hidden.
    init(_ view: NSView, render: @escaping () -> Void) {
        self.view = view
        self.render = render
        start()
    }

    /// Call from the view's `viewDidUnhide()`.
    func viewDidUnhide() {
        guard isStale else { return }
        isStale = false
        start()
    }

    private func start() {
        loop = ObservationLoop { [weak self] in self?.step() }
    }

    private func step() {
        guard let view else { return }
        if view.isHiddenOrHasHiddenAncestor {
            isStale = true
            return
        }
        render()
    }
}
