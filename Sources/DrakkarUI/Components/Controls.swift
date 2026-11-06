import AppKit
import DrakkarCore

/// Sizes of the small controls: checkbox, segmented control, the compact `All | Changes` control,
/// filter chips and the `+a −d` chips.
private enum ControlMetrics {
    /// Height of a checkbox row.
    static let checkboxRow = Scale.length(22)
    /// The tick inside a checked box, as fractions of the box.
    static let tickStart = CGPoint(x: 0.25, y: 0.52)
    static let tickCorner = CGPoint(x: 0.43, y: 0.32)
    static let tickEnd = CGPoint(x: 0.76, y: 0.70)
    static let tickWidth: CGFloat = 1.8
    /// Compact segmented control: 22-point segments in a 1-point inset track.
    static let compactInset: CGFloat = 1
    static let compactHeight = Scale.length(26)
    static let compactRadius: CGFloat = 5
    static let compactPadding = Scale.length(7)
    static let compactFont = Scale.font(11.5)
    /// Segments sit inside the track's border.
    static let border: CGFloat = 1
    /// Labels in segments sit a little left of the padding.
    static let segmentPull = Scale.length(2)
    static let segmentTrim = Scale.length(4)
    /// Filter chip: `padding: 0 6px`, 18 points tall, × 16 points.
    static let chipPadding = Scale.length(6)
    static let chipHeight = Scale.length(18)
    static let chipRemove: CGFloat = 16
    static let chipRemoveIcon: CGFloat = 10
    static let chipRemoveRight = Scale.length(2)
    /// The `+a −d` chip: `padding: 0 6px` around the text, 24 points tall.
    static let diffChipPadding = Scale.length(4)
    static let diffChipHeight = Scale.length(24)
}

/// A text field in the form look: 34 points tall, terminal surface, control border, 6-point corners.
///
/// The border turns accent while editing and red when ``isInvalid`` is set.
package final class FieldBox: Surface {
    /// The editable text field inside.
    package let field: NSTextField
    /// Red border, for a value that cannot be used.
    package var isInvalid = false {
        didSet { updateBorder() }
    }
    /// Accent border, as the inline rename field has while it is open.
    package var showsFocus = false {
        didSet { updateBorder() }
    }
    private let horizontalPadding: CGFloat

    /// Creates a field.
    ///
    /// - Parameters:
    ///   - text: Initial value.
    ///   - placeholder: Muted text shown while empty.
    ///   - font: Text font; mono for names and commands.
    ///   - padding: Inner left and right padding.
    ///   - isSecure: Shows dots for a value that must stay hidden.
    package init(
        text: String = "",
        placeholder: String = "",
        font: NSFont = Typography.monoRow,
        padding: CGFloat = DesignTokens.Space.s10,
        isSecure: Bool = false
    ) {
        horizontalPadding = padding
        field = isSecure ? NSSecureTextField() : NSTextField()
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        field.stringValue = text
        field.font = font
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateBorder() {
        border =
            isInvalid ? Theme.Color.statusError : (showsFocus ? Theme.Color.accent : Theme.Color.borderControl)
    }

    override package func layout() {
        super.layout()
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: horizontalPadding,
            y: (bounds.height - height) / 2,
            width: bounds.width - horizontalPadding * 2,
            height: height
        )
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}

/// A one-line text field without its own chrome, for the query rows of panels and bars.
class PlainField: NSTextField {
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

/// A 14-point checkbox with a label: accent fill and a dark tick when on.
package final class Checkbox: FlippedView {
    /// Whether the box is checked.
    package var isOn: Bool {
        didSet { box.needsDisplay = true }
    }
    /// Runs after a click changed ``isOn``.
    package var onChange: ((Bool) -> Void)?
    /// Whether a click toggles the box; a disabled one is drawn in the disabled colours.
    package var isEnabled = true {
        didSet {
            showsPointingHand = isEnabled
            label.color = isEnabled ? Theme.Color.textBody : Theme.Color.textDisabled
            note?.color = isEnabled ? Theme.Color.textMuted : Theme.Color.textDisabled
            box.needsDisplay = true
        }
    }
    private let box = CheckboxBox()
    private let label: TextLabel
    private let note: TextLabel?

    /// Creates a checkbox with a label and an optional mono note after it.
    package init(_ title: String, note: String? = nil, isOn: Bool, font: NSFont = Typography.row) {
        self.isOn = isOn
        label = TextLabel(title, font: font, color: Theme.Color.textBody)
        self.note = note.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        self.note?.lineBreakMode = .byTruncatingTail
        super.init(frame: .zero)
        box.owner = self
        showsPointingHand = true
        addSubview(box)
        addSubview(label)
        if let note = self.note { addSubview(note) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        var width = Metrics.checkboxSize + DesignTokens.Space.s8 + label.fittingWidth
        if let note { width += DesignTokens.Space.s6 + note.fittingWidth }
        return NSSize(width: width, height: ControlMetrics.checkboxRow)
    }

    override package func layout() {
        super.layout()
        let side = Metrics.checkboxSize
        box.frame = NSRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        let x = side + DesignTokens.Space.s8
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
        if let note {
            // A long note, such as the subject of the commit Amend takes, ends in … at the box's edge.
            let noteX = x + label.fittingWidth + DesignTokens.Space.s6
            place(note, x: noteX, height: bounds.height, width: max(0, min(note.fittingWidth, bounds.width - noteX)))
        }
    }

    override package func mouseDown(with event: NSEvent) {
        toggle()
    }

    private func toggle() {
        guard isEnabled else { return }
        isOn.toggle()
        onChange?(isOn)
    }

    override package func isAccessibilityElement() -> Bool { true }

    override package func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override package func isAccessibilityEnabled() -> Bool { isEnabled }

    override package func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        toggle()
        return true
    }

    override package func accessibilityValue() -> Any? { isOn }

    override package func accessibilityLabel() -> String? { label.stringValue }

    fileprivate final class CheckboxBox: NSView {
        weak var owner: Checkbox?

        override func draw(_ dirtyRect: NSRect) {
            let on = owner?.isOn ?? false
            let enabled = owner?.isEnabled ?? true
            let radius = DesignTokens.Radius.xs
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            if on {
                (enabled ? Theme.Color.accent : Theme.Color.fillDisabled).nsColor.setFill()
                path.fill()
                let tick = NSBezierPath()
                typealias Dims = ControlMetrics
                tick.move(to: NSPoint(x: bounds.width * Dims.tickStart.x, y: bounds.height * Dims.tickStart.y))
                tick.line(to: NSPoint(x: bounds.width * Dims.tickCorner.x, y: bounds.height * Dims.tickCorner.y))
                tick.line(to: NSPoint(x: bounds.width * Dims.tickEnd.x, y: bounds.height * Dims.tickEnd.y))
                tick.lineWidth = Dims.tickWidth
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                (enabled ? Theme.Color.backdrop : Theme.Color.textMuted).nsColor.setStroke()
                tick.stroke()
            } else {
                Theme.Color.borderControl.nsColor.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// One choice of a ``SegmentedControl``.
package struct Segment: Sendable {
    package var title: String
    /// Glyph before the title, such as `✻`.
    package var glyph: String?
    package var glyphColor: RGBA
    package var hint: String?

    package init(_ title: String, glyph: String? = nil, glyphColor: RGBA = Theme.Color.textMuted, hint: String? = nil) {
        self.title = title
        self.glyph = glyph
        self.glyphColor = glyphColor
        self.hint = hint
    }
}

/// A segmented control: a sunken track with the chosen segment raised.
package final class SegmentedControl: Surface {
    /// The chosen segment.
    package var selectedIndex: Int {
        didSet { updateSegments() }
    }
    /// Runs after the user picked another segment.
    package var onChange: ((Int) -> Void)?
    private var buttons: [SegmentButton] = []
    private let hints: [String?]
    private let compact: Bool

    /// Creates a control.
    ///
    /// - Parameters:
    ///   - segments: Choices left to right.
    ///   - selectedIndex: The chosen one.
    ///   - compact: The 22-point variant for panels (`All | Changes`); the default is 34 points for forms.
    package init(_ segments: [Segment], selectedIndex: Int, compact: Bool = false) {
        self.selectedIndex = selectedIndex
        self.compact = compact
        hints = segments.map(\.hint)
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: compact ? Theme.Color.borderDivider : Theme.Color.borderControl,
            cornerRadius: compact ? DesignTokens.Radius.sm : DesignTokens.Radius.md
        )
        for (index, segment) in segments.enumerated() {
            let button = SegmentButton(segment: segment, compact: compact)
            button.toolTip = segment.hint
            button.onPress = { [weak self] in
                guard let self, self.selectedIndex != index else { return }
                self.selectedIndex = index
                self.onChange?(index)
            }
            buttons.append(button)
            addSubview(button)
        }
        updateSegments()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var inset: CGFloat { compact ? ControlMetrics.compactInset : DesignTokens.Space.s2 }

    override package var fittingSize: NSSize {
        let widths = buttons.map(\.fittingWidth).reduce(0, +)
        let gaps = CGFloat(max(0, buttons.count - 1)) * (compact ? 1 : DesignTokens.Space.s2)
        let height = compact ? ControlMetrics.compactHeight : DesignTokens.Size.field
        return NSSize(width: widths + gaps + (inset + ControlMetrics.border) * 2, height: height)
    }

    override package func layout() {
        super.layout()
        let edge = inset + ControlMetrics.border
        var x = edge
        let gap = compact ? ControlMetrics.compactInset : DesignTokens.Space.s2
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: x, y: edge, width: width, height: bounds.height - edge * 2)
            x += width + gap
        }
    }

    private func updateSegments() {
        for (index, button) in buttons.enumerated() { button.isSelected = index == selectedIndex }
    }

    /// Gives a segment a new title, such as with a number that changed.
    package func setTitle(_ title: String, at index: Int) {
        guard buttons.indices.contains(index) else { return }
        buttons[index].setTitle(title)
        needsLayout = true
    }

    /// Greys out a segment that cannot be picked now, with a tooltip that says why; `nil` restores its hint.
    package func setDisabledReason(_ reason: String?, at index: Int) {
        guard buttons.indices.contains(index) else { return }
        let button = buttons[index]
        let enabled = reason == nil
        guard button.isEnabled != enabled || (reason != nil && button.toolTip != reason) else { return }
        button.isEnabled = enabled
        button.toolTip = reason ?? hints[index]
    }

    private final class SegmentButton: Surface {
        var onPress: (() -> Void)?
        var isEnabled = true {
            didSet {
                showsPointingHand = isEnabled
                updateColors()
            }
        }
        var isSelected = false {
            didSet {
                background = isSelected ? Theme.Color.surfacePressed : nil
                updateColors()
            }
        }
        private let title: TextLabel
        private let glyph: TextLabel?
        private let glyphColor: RGBA
        private let compact: Bool

        init(segment: Segment, compact: Bool) {
            self.compact = compact
            glyphColor = segment.glyphColor
            let font = compact ? DesignTokens.Text.caption.resized(to: ControlMetrics.compactFont) : Typography.row
            title = TextLabel(segment.title, font: font, color: Theme.Color.textBody)
            glyph = segment.glyph.map { TextLabel($0, font: font, color: segment.glyphColor) }
            super.init(cornerRadius: compact ? ControlMetrics.compactRadius : DesignTokens.Radius.sm)
            showsPointingHand = true
            addSubview(title)
            if let glyph { addSubview(glyph) }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        var padding: CGFloat { compact ? ControlMetrics.compactPadding : DesignTokens.Space.s12 }

        func setTitle(_ text: String) {
            if title.stringValue != text { title.stringValue = text }
            needsLayout = true
        }

        private func updateColors() {
            guard isEnabled else {
                title.color = Theme.Color.textDisabled
                glyph?.color = Theme.Color.textDisabled
                return
            }
            title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
            glyph?.color = glyphColor
        }

        var fittingWidth: CGFloat {
            let trim = ControlMetrics.segmentTrim
            let glyphWidth = glyph.map { $0.fittingWidth + DesignTokens.Space.s6 - trim } ?? 0
            return padding * 2 + glyphWidth + title.fittingWidth - trim
        }

        override func layout() {
            super.layout()
            var x = padding - ControlMetrics.segmentPull
            if let glyph {
                let width = glyph.fittingWidth
                place(glyph, x: x, height: bounds.height, width: width)
                x += width + DesignTokens.Space.s6 - ControlMetrics.segmentTrim
            }
            place(title, x: x, height: bounds.height, width: bounds.width - x)
        }

        override func mouseDown(with event: NSEvent) {
            if isEnabled { onPress?() }
        }

        override func isAccessibilityElement() -> Bool { true }

        override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }

        override func accessibilityLabel() -> String? { title.stringValue }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled, let onPress else { return false }
            onPress()
            return true
        }
    }
}

/// A small mono chip with a border, optionally with a × to remove it: `main ×`.
package final class Chip: Surface {
    private let label: TextLabel
    private let remove: ChromeButton?

    /// Creates a chip; `onRemove` adds the × button.
    package init(_ text: String, color: RGBA = Theme.Color.textBody, onRemove: (() -> Void)? = nil) {
        label = TextLabel(text, style: DesignTokens.Text.monoSmall, color: color)
        if let onRemove {
            let button = ChromeButton(icon: .close, style: .toolbar, onPress: onRemove)
            button.iconSize = ControlMetrics.chipRemoveIcon
            button.toolTip = "Remove"
            remove = button
        } else {
            remove = nil
        }
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
        if let remove { addSubview(remove) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        typealias Dims = ControlMetrics
        return NSSize(
            width: label.fittingWidth + Dims.chipPadding * 2 + (remove == nil ? 0 : Dims.chipRemove),
            height: Dims.chipHeight
        )
    }

    override package func layout() {
        super.layout()
        typealias Dims = ControlMetrics
        place(label, x: Dims.chipPadding, height: bounds.height, width: label.fittingWidth)
        remove?.frame = NSRect(
            x: bounds.width - Dims.chipRemoveRight - Dims.chipRemove,
            y: (bounds.height - Dims.chipRemove) / 2,
            width: Dims.chipRemove,
            height: Dims.chipRemove
        )
    }
}

/// The `+56 −8` chip of a sidebar row; it opens the review of that copy.
package final class DiffStatChip: Surface {
    package var onPress: (() -> Void)?
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)

    /// Creates an empty chip; set the counts with ``show(additions:deletions:)``.
    package init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `+a −d`, or `±0` when both are zero.
    ///
    /// - Parameters:
    ///   - additions: Lines added.
    ///   - deletions: Lines removed.
    package func show(additions: Int, deletions: Int) {
        let text = NSMutableAttributedString()
        let font = DesignTokens.Text.monoSmall.nsFont
        let add = Theme.Color.statusDone
        let del = Theme.Color.statusError
        if additions == 0 && deletions == 0 {
            text.append(NSAttributedString(string: "±0", attributes: [.font: font, .foregroundColor: add.nsColor]))
        } else {
            if additions > 0 {
                text.append(
                    NSAttributedString(
                        string: "+\(additions)",
                        attributes: [.font: font, .foregroundColor: add.nsColor]
                    )
                )
            }
            if deletions > 0 {
                let prefix = additions > 0 ? " " : ""
                text.append(
                    NSAttributedString(
                        string: "\(prefix)−\(deletions)",
                        attributes: [.font: font, .foregroundColor: del.nsColor]
                    )
                )
            }
        }
        label.attributedStringValue = text
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override package var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + ControlMetrics.diffChipPadding * 2, height: ControlMetrics.diffChipHeight)
    }

    override package func layout() {
        super.layout()
        let padding = ControlMetrics.diffChipPadding
        place(label, x: padding, height: bounds.height, width: bounds.width - padding - ControlMetrics.chipRemoveRight)
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override package func mouseDown(with event: NSEvent) {}
}
