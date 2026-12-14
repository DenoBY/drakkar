import AppKit
import DrakkarCore

/// A flipped, layer-backed view with a token background, border and corner radius.
///
/// The base of most chrome: bars, cards, rows, menu panels. Subclasses lay out their subviews
/// top-down in `layout()`.
package class Surface: NSView {
    /// Fill colour, `nil` for none.
    package var background: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Border colour, `nil` for none.
    package var border: RGBA? {
        didSet { needsDisplay = true }
    }
    /// Width of the border in points.
    package var borderWidth: CGFloat = 1 {
        didSet { needsDisplay = true }
    }
    /// Corner radius in points.
    package var cornerRadius: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    /// The corners ``cornerRadius`` rounds; the others stay square.
    package var roundedCorners: CACornerMask = .all {
        didSet { needsDisplay = true }
    }
    /// Edges that get a 1-point divider line, drawn inside the bounds.
    package var dividers: NSRectEdge.Set = [] {
        didSet { needsDisplay = true }
    }
    /// Colour of the divider lines.
    package var dividerColor: RGBA = Theme.Color.borderDivider {
        didSet { needsDisplay = true }
    }
    /// Points the fill keeps off the top and the bottom edge, as rows stacked edge to edge do: two filled rows in a
    /// row then read as two, not one shape with a notch where their rounded corners meet.
    package var fillInsetY: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    /// The drop shadow under the surface, `nil` for none.
    ///
    /// A shadowed surface no longer clips its subviews to its rounded corners, as the clip would cut
    /// the shadow off too; its subviews stay inside the corners themselves.
    package var dropShadow: ShadowStyle? {
        didSet { needsDisplay = true }
    }
    /// Shows the pointing hand over the whole surface, for rows and chips that act on a click.
    package var showsPointingHand = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            syncPointingHandArea(&pointingHandArea, enabled: showsPointingHand)
        }
    }
    private var pointingHandArea: NSTrackingArea?

    // Workaround: a `package` designated init makes Swift 6.3 synthesize, in every internal
    // subclass with its own init, an unimplemented-init stub plus a vtable thunk that calls itself
    // ("function call causes an infinite recursion"). Internal keeps subclasses of any access
    // level building; nothing outside DrakkarUI creates a Surface. Remove when
    // `package class B { package init(x: Int) {} }; final class S: B { init() { super.init(x: 1) } }`
    // compiles without that warning.
    /// Creates a surface with an optional fill.
    init(background: RGBA? = nil, border: RGBA? = nil, cornerRadius: CGFloat = 0) {
        self.background = background
        self.border = border
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    override package var wantsUpdateLayer: Bool { true }

    override package func resetCursorRects() {
        if showsPointingHand { addPointingHand() }
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
        if dropShadow != nil, let layer { layer.applyShadow(dropShadow, cornerRadius: cornerRadius) }
        if fillInsetY > 0 { needsDisplay = true }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
        // Which way is down for the shadow depends on the layers above, new in another window.
        if dropShadow != nil { needsDisplay = true }
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
    }

    // A cursor rect loses to the I-beam of an editor underneath; a cursor update goes to the view on top.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        syncPointingHandArea(&pointingHandArea, enabled: showsPointingHand)
    }

    override package func cursorUpdate(with event: NSEvent) {
        if showsPointingHand { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }

    override package func updateLayer() {
        guard let layer else { return }
        layer.backgroundColor = fillInsetY > 0 ? nil : background?.nsColor.cgColor
        updateInsetFill(in: layer)
        layer.borderColor = border?.nsColor.cgColor
        layer.borderWidth = border == nil ? 0 : borderWidth
        layer.cornerRadius = cornerRadius
        layer.maskedCorners = roundedCorners
        layer.masksToBounds = cornerRadius > 0 && dropShadow == nil
        layer.applyShadow(dropShadow, cornerRadius: cornerRadius)
        updateDividers(in: layer)
    }

    /// The fill drawn ``fillInsetY`` off the top and the bottom, under the subviews.
    private func updateInsetFill(in layer: CALayer) {
        let name = "inset-fill"
        let existing = layer.sublayers?.first { $0.name == name }
        guard fillInsetY > 0, let background else {
            existing?.removeFromSuperlayer()
            return
        }
        let fill = existing ?? CALayer()
        if existing == nil {
            fill.name = name
            layer.insertSublayer(fill, at: 0)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds.insetBy(dx: 0, dy: fillInsetY)
        fill.backgroundColor = background.nsColor.cgColor
        fill.cornerRadius = cornerRadius
        fill.maskedCorners = roundedCorners
        CATransaction.commit()
    }

    private func updateDividers(in layer: CALayer) {
        let names: [(NSRectEdge, String)] = [(.minY, "top"), (.maxY, "bottom"), (.minX, "left"), (.maxX, "right")]
        for (edge, name) in names {
            let existing = layer.sublayers?.first { $0.name == name }
            guard dividers.includes(edge) else {
                existing?.removeFromSuperlayer()
                continue
            }
            let line = existing ?? CALayer()
            line.name = name
            line.backgroundColor = dividerColor.nsColor.cgColor
            if existing == nil { layer.addSublayer(line) }
        }
        positionDividers()
    }

    override package func layout() {
        super.layout()
        positionDividers()
    }

    private func positionDividers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Vertical lines stop at the horizontal ones, so a corner is one 1-point pixel, not two.
        let top: CGFloat = dividers.includes(.minY) ? 1 : 0
        let bottom: CGFloat = dividers.includes(.maxY) ? 1 : 0
        let sideHeight = max(bounds.height - top - bottom, 0)
        for line in layer?.sublayers ?? [] {
            // AppKit flips the layer geometry of a flipped view, so y = 0 is the top edge here too.
            switch line.name {
            case "top": line.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
            case "bottom": line.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
            case "left": line.frame = CGRect(x: 0, y: top, width: 1, height: sideHeight)
            case "right": line.frame = CGRect(x: bounds.width - 1, y: top, width: 1, height: sideHeight)
            default: break
            }
        }
        CATransaction.commit()
    }
}

extension NSRectEdge {
    /// A set of edges for ``Surface/dividers``.
    package struct Set: OptionSet, Sendable {
        package let rawValue: Int

        package init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// The top edge in a flipped view.
        package static let top = Set(rawValue: 1 << 0)
        package static let bottom = Set(rawValue: 1 << 1)
        package static let left = Set(rawValue: 1 << 2)
        package static let right = Set(rawValue: 1 << 3)

        func includes(_ edge: NSRectEdge) -> Bool {
            switch edge {
            case .minY: contains(Set.top)
            case .maxY: contains(Set.bottom)
            case .minX: contains(Set.left)
            case .maxX: contains(Set.right)
            @unknown default: false
            }
        }
    }
}

/// A plain flipped container without drawing.
package class FlippedView: NSView {
    /// Shows the pointing hand over the whole view, for rows that act on a click.
    package var showsPointingHand = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            syncPointingHandArea(&pointingHandArea, enabled: showsPointingHand)
        }
    }
    private var pointingHandArea: NSTrackingArea?

    override package var isFlipped: Bool { true }

    override package func resetCursorRects() {
        if showsPointingHand { addPointingHand() }
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        if showsPointingHand { window?.invalidateCursorRects(for: self) }
    }

    // A cursor rect loses to the I-beam of an editor underneath; a cursor update goes to the view on top.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        syncPointingHandArea(&pointingHandArea, enabled: showsPointingHand)
    }

    override package func cursorUpdate(with event: NSEvent) {
        if showsPointingHand { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }
}

/// One line of text in a token style.
package final class TextLabel: NSTextField {
    /// Creates a single-line label that truncates at the tail.
    package convenience init(
        _ text: String = "",
        style: TextStyle = DesignTokens.Text.body,
        color: RGBA = Theme.Color.textBody
    ) {
        self.init(text, font: style.nsFont, color: color)
        kern = style.kern
        applyKern()
    }

    /// Creates a single-line label in a font that has no token style of its own.
    package init(_ text: String, font: NSFont, color: RGBA) {
        self.color = color
        super.init(frame: .zero)
        stringValue = text
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        self.font = font
        textColor = color.nsColor
        lineBreakMode = .byTruncatingTail
        maximumNumberOfLines = 1
        cell?.truncatesLastVisibleLine = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Text colour as a token.
    package var color: RGBA {
        didSet {
            textColor = color.nsColor
            applyKern()
            spellMarked()
        }
    }

    /// The letter spacing of the token style; a field's font and colour alone carry none.
    private var kern: CGFloat = 0
    /// False while the text is one a caller set as attributed: its attributes stay as given.
    private var hasPlainText = true
    /// The text given to ``showMarked(_:)``, its agent marks as text; `nil` for other text.
    private var markedText: String?
    /// True while the text holds drawn agent marks.
    private var hasDrawnMarks = false

    /// The text; drawn agent marks read as their text marks, such as `✻`.
    override package var stringValue: String {
        get { hasDrawnMarks ? super.attributedStringValue.agentMarksAsText : super.stringValue }
        set {
            markedText = nil
            hasDrawnMarks = false
            super.stringValue = newValue
            hasPlainText = true
            applyKern()
        }
    }

    override package var attributedStringValue: NSAttributedString {
        get { super.attributedStringValue }
        set {
            markedText = nil
            super.attributedStringValue = newValue
            hasDrawnMarks = newValue.hasDrawnAgentMarks
            hasPlainText = false
        }
    }

    /// Shows `text` in the label's font and colour with each agent mark in it drawn, such as claude's
    /// starburst for `✻` (``NSAttributedString/drawingAgentMarks()``).
    package func showMarked(_ text: String) {
        markedText = text
        hasPlainText = false
        spellMarked()
    }

    override package func draw(_ dirtyRect: NSRect) {
        // A mark alone fills a glyph column made for the narrower text glyph; the field's inset would cut it.
        if let markedText, let font, AgentMark.drawAlone(markedText, font: font, color: color, in: self) { return }
        super.draw(dirtyRect)
    }

    override package func accessibilityValue() -> String? {
        hasDrawnMarks ? AgentMark.spoken(stringValue) : super.accessibilityValue()
    }

    /// Switches to a token text style.
    package func use(_ style: TextStyle) {
        let wasSpaced = kern != 0
        font = style.nsFont
        kern = style.kern
        if wasSpaced, kern == 0, hasPlainText {
            // Plain text again: the spaced copy carries the old font and `.kern` until replaced.
            super.stringValue = super.stringValue
        }
        applyKern()
        spellMarked()
    }

    /// Draws the marked text again in the current font and colour.
    private func spellMarked() {
        guard let markedText, let font else { return }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor]
        if kern != 0 { attributes[.kern] = kern }
        let text = NSAttributedString(string: markedText, attributes: attributes).drawingAgentMarks()
        super.attributedStringValue = text
        hasDrawnMarks = text.hasDrawnAgentMarks
    }

    /// Spells the plain text out again with the style's letter spacing.
    private func applyKern() {
        guard kern != 0, hasPlainText, let font else { return }
        super.attributedStringValue = NSAttributedString(
            string: super.stringValue,
            attributes: [.font: font, .foregroundColor: color.nsColor, .kern: kern]
        )
    }

    /// Wraps onto several lines within the label's width.
    package func wraps(lines: Int = 0) -> TextLabel {
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = lines
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = lines > 0
        return self
    }

    /// The width the text needs on one line.
    package var fittingWidth: CGFloat {
        ceil(attributedStringValue.size().width) + 4
    }

    /// The width of the text cut down to its ellipsis: the least a label that truncates shows.
    package var ellipsisWidth: CGFloat {
        guard let font else { return 0 }
        return ceil(NSAttributedString(string: "…", attributes: [.font: font]).size().width) + 4
    }

    /// The width of the text cut in the middle down to `kept` characters on each side of `…`, as `feat…ents`:
    /// the least a label that truncates in the middle shows with both ends readable; a text no longer, whole.
    package func middleShortenedWidth(keeping kept: Int) -> CGFloat {
        let text = stringValue
        guard text.count > kept * 2 + 1, let font else { return fittingWidth }
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if kern != 0 { attributes[.kern] = kern }
        let short = NSAttributedString(string: text.prefix(kept) + "…" + text.suffix(kept), attributes: attributes)
        return min(fittingWidth, ceil(short.size().width) + 4)
    }

    /// The height of the text when wrapped to `width`.
    package func fittingHeight(width: CGFloat) -> CGFloat {
        ceil(cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
    }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSView {
    /// Keeps one cursor-update tracking area in `area` while `enabled`.
    ///
    /// The pointing hand then wins over the cursor rects of views underneath; other tracking areas stay.
    func syncPointingHandArea(_ area: inout NSTrackingArea?, enabled: Bool) {
        if let current = area, !enabled || !trackingAreas.contains(current) {
            if trackingAreas.contains(current) { removeTrackingArea(current) }
            area = nil
        }
        guard enabled, area == nil else { return }
        let created = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .inVisibleRect, .activeAlways], owner: self)
        addTrackingArea(created)
        area = created
    }

    /// Replaces all of the view's tracking areas with one over its visible part.
    func resetTrackingArea(
        _ options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
    ) {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    /// Shows the pointing hand, the cursor of everything clickable, over `rect` or the whole view.
    ///
    /// Cursor rects ignore the clipping of scroll views, so the rect is cut to the visible part.
    package func addPointingHand(over rect: NSRect? = nil) {
        let visible = (rect ?? bounds).intersection(visibleRect)
        if !visible.isEmpty { addCursorRect(visible, cursor: .pointingHand) }
    }

    /// Centres `child` vertically in a band of `height` starting at `top`, at horizontal `x`.
    package func place(_ child: NSView, x: CGFloat, top: CGFloat = 0, height: CGFloat, width: CGFloat? = nil) {
        let size = child.fittingSize
        let childWidth = width ?? size.width
        let childHeight = min(size.height, height)
        child.frame = NSRect(x: x, y: top + (height - childHeight) / 2, width: childWidth, height: childHeight)
    }

    /// True when the mouse is over the view in the key window.
    ///
    /// A view made under a resting mouse gets no `mouseEntered`, so hover tracking asks this when
    /// its tracking area is set up.
    package var isMouseInside: Bool {
        guard let window, window.isKeyWindow else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}

extension CALayer {
    /// Casts `shadow` from the layer's bounds rounded by `cornerRadius`, or takes the shadow off for `nil`.
    ///
    /// The shape is given as a path, so the layer may be see-through and the shadow needs no offscreen pass.
    func applyShadow(_ shadow: ShadowStyle?, cornerRadius: CGFloat) {
        guard let shadow else {
            shadowOpacity = 0
            shadowPath = nil
            return
        }
        shadowColor = shadow.color.nsColor.withAlphaComponent(1).cgColor
        shadowOpacity = Float(shadow.color.alpha)
        shadowRadius = shadow.radius
        // The offset is in the layer's own space; AppKit flips the layers of flipped views, so the sign
        // that points down depends on how many layers above flip.
        shadowOffset = CGSize(width: shadow.offsetX, height: contentsAreFlipped() ? shadow.offsetY : -shadow.offsetY)
        let radius = min(cornerRadius, bounds.width / 2, bounds.height / 2)
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

extension CACornerMask {
    /// All four corners.
    package static let all: CACornerMask = [
        .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
    ]
    /// The top corners of a ``Surface``: AppKit flips the layer geometry of a flipped view, so min y is the top.
    package static let top: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    /// The bottom corners of a ``Surface``.
    package static let bottom: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
}
