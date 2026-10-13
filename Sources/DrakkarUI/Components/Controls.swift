import AppKit
import DrakkarCore

/// A text field in the form look: 34 points tall, terminal surface, control border, 6-point corners.
///
/// The border turns accent while editing and red when ``isInvalid`` is set.
package final class FieldBox: Surface {
    /// The editable text field inside.
    package let field = NSTextField()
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
    package init(
        text: String = "",
        placeholder: String = "",
        font: NSFont = Typography.monoRow,
        padding: CGFloat = DesignTokens.Space.s10
    ) {
        horizontalPadding = padding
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

/// A 14-point checkbox with a label: accent fill and a dark tick when on.
package final class Checkbox: FlippedView {
    /// Whether the box is checked.
    package var isOn: Bool {
        didSet { box.needsDisplay = true }
    }
    /// Runs after a click changed ``isOn``.
    package var onChange: ((Bool) -> Void)?
    private let box = CheckboxBox()
    private let label: TextLabel
    private let note: TextLabel?

    /// Creates a checkbox with a label and an optional mono note after it.
    package init(_ title: String, note: String? = nil, isOn: Bool, font: NSFont = Typography.row) {
        self.isOn = isOn
        label = TextLabel(title, font: font, color: Theme.Color.textBody)
        self.note = note.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        super.init(frame: .zero)
        box.owner = self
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
        return NSSize(width: width, height: 22)
    }

    override package func layout() {
        super.layout()
        let side = Metrics.checkboxSize
        box.frame = NSRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        let x = side + DesignTokens.Space.s8
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
        if let note {
            place(
                note,
                x: x + label.fittingWidth + DesignTokens.Space.s6,
                height: bounds.height,
                width: note.fittingWidth
            )
        }
    }

    override package func mouseDown(with event: NSEvent) {
        isOn.toggle()
        onChange?(isOn)
    }

    override package func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override package func accessibilityValue() -> Any? { isOn }

    override package func accessibilityLabel() -> String? { label.stringValue }

    fileprivate final class CheckboxBox: NSView {
        weak var owner: Checkbox?

        override func draw(_ dirtyRect: NSRect) {
            let on = owner?.isOn ?? false
            let radius = DesignTokens.Radius.xs
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            if on {
                Theme.Color.accent.nsColor.setFill()
                path.fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: bounds.width * 0.25, y: bounds.height * 0.52))
                tick.line(to: NSPoint(x: bounds.width * 0.43, y: bounds.height * 0.32))
                tick.line(to: NSPoint(x: bounds.width * 0.76, y: bounds.height * 0.70))
                tick.lineWidth = 1.8
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                Theme.Color.backdrop.nsColor.setStroke()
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

    private var inset: CGFloat { compact ? 1 : DesignTokens.Space.s2 }

    override package var fittingSize: NSSize {
        let widths = buttons.map(\.fittingWidth).reduce(0, +)
        let gaps = CGFloat(max(0, buttons.count - 1)) * (compact ? 1 : DesignTokens.Space.s2)
        return NSSize(width: widths + gaps + inset * 2 + 2, height: compact ? 26 : DesignTokens.Size.field)
    }

    override package func layout() {
        super.layout()
        var x = inset + 1
        let gap = compact ? 1 : DesignTokens.Space.s2
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: x, y: inset + 1, width: width, height: bounds.height - (inset + 1) * 2)
            x += width + gap
        }
    }

    private func updateSegments() {
        for (index, button) in buttons.enumerated() { button.isSelected = index == selectedIndex }
    }

    private final class SegmentButton: Surface {
        var onPress: (() -> Void)?
        var isSelected = false {
            didSet {
                background = isSelected ? Theme.Color.surfacePressed : nil
                title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
            }
        }
        private let title: TextLabel
        private let glyph: TextLabel?
        private let compact: Bool

        init(segment: Segment, compact: Bool) {
            self.compact = compact
            let font = compact ? DesignTokens.Text.caption.resized(to: 11.5) : Typography.row
            title = TextLabel(segment.title, font: font, color: Theme.Color.textBody)
            glyph = segment.glyph.map { TextLabel($0, font: font, color: segment.glyphColor) }
            super.init(cornerRadius: compact ? 5 : DesignTokens.Radius.sm)
            addSubview(title)
            if let glyph { addSubview(glyph) }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        var padding: CGFloat { compact ? 7 : DesignTokens.Space.s12 }

        var fittingWidth: CGFloat {
            let glyphWidth = glyph.map { $0.fittingWidth + DesignTokens.Space.s6 - 4 } ?? 0
            return padding * 2 + glyphWidth + title.fittingWidth - 4
        }

        override func layout() {
            super.layout()
            var x = padding - 2
            if let glyph {
                let width = glyph.fittingWidth
                place(glyph, x: x, height: bounds.height, width: width)
                x += width + DesignTokens.Space.s6 - 4
            }
            place(title, x: x, height: bounds.height, width: bounds.width - x)
        }

        override func mouseDown(with event: NSEvent) {
            onPress?()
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
            button.iconSize = 10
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
        NSSize(width: label.fittingWidth + 12 + (remove == nil ? 0 : 16), height: 18)
    }

    override package func layout() {
        super.layout()
        place(label, x: 6, height: bounds.height, width: label.fittingWidth)
        remove?.frame = NSRect(x: bounds.width - 18, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }
}

/// The `+56 −8` chip of a sidebar row; it opens the review of that copy.
package final class DiffStatChip: Surface {
    package var onPress: (() -> Void)?
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)

    /// Creates an empty chip; set the counts with ``show(additions:deletions:muted:)``.
    package init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
        toolTip = "Review changes (⌘R)"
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
    ///   - muted: Both counts in body colour, as on the selected row.
    package func show(additions: Int, deletions: Int, muted: Bool) {
        let text = NSMutableAttributedString()
        let font = DesignTokens.Text.monoSmall.nsFont
        let add = muted ? Theme.Color.textBody : Theme.Color.statusDone
        let del = muted ? Theme.Color.textBody : Theme.Color.statusError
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
        NSSize(width: label.fittingWidth + 8, height: 24)
    }

    override package func layout() {
        super.layout()
        place(label, x: 4, height: bounds.height, width: bounds.width - 6)
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override package func mouseDown(with event: NSEvent) {}
}
