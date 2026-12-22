import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the small controls: checkbox, segmented control, the compact `All | Changes` control,
/// filter chips and the `+a −d` chips; the checkbox's tick for SwiftUI too.
enum ControlMetrics {
    /// Height of a checkbox row.
    static let checkboxRow: CGFloat = DesignTokens.Size.s22
    /// The tick inside a checked box, as fractions of the box.
    static let tickStart = CGPoint(x: 0.25, y: 0.52)
    static let tickCorner = CGPoint(x: 0.43, y: 0.32)
    static let tickEnd = CGPoint(x: 0.76, y: 0.70)
    static let tickWidth: CGFloat = 1.8
    static let filterBoxBorder: CGFloat = 1.5
    static let filterTickInset: CGFloat = 1.5
    static let filterTickWidth: CGFloat = 3.5
    /// The dash of a box some of whose items are on.
    static let dashStart = CGPoint(x: 0.29, y: 0.5)
    static let dashEnd = CGPoint(x: 0.71, y: 0.5)
    /// The small segmented control: 22-point segments in a 1-point inset track, 26 in all.
    static let smallSegmentsInset: CGFloat = 1
    static let smallSegmentsHeight: CGFloat = DesignTokens.Size.s26
    static let smallSegmentPadding: CGFloat = DesignTokens.Space.s7
    /// Segments sit inside the track's border.
    static let border = Metrics.borderWidth
    /// Labels in segments sit a little left of the padding.
    static let segmentPull: CGFloat = DesignTokens.Space.s2
    static let segmentTrim: CGFloat = DesignTokens.Space.s4
    static let floatingSegmentsInset: CGFloat = DesignTokens.Space.s2
    static let floatingSegmentHeight: CGFloat = DesignTokens.Size.s22
    static let floatingSegmentPadding: CGFloat = DesignTokens.Space.s7
    static let iconSegmentWidth: CGFloat = DesignTokens.Size.s26
    static let iconSegmentIcon: CGFloat = 14
    /// Filter chip: `padding: 0 6px`, 18 points tall, × 16 points.
    static let chipPadding: CGFloat = DesignTokens.Space.s6
    static let chipHeight: CGFloat = DesignTokens.Size.s18
    static let chipRemove: CGFloat = 16
    static let chipRemoveIcon: CGFloat = 10
    static let chipRemoveRight: CGFloat = DesignTokens.Space.s2
    /// The `+a −d` chip: `padding: 0 6px` around the text, 24 points tall.
    static let diffChipPadding: CGFloat = DesignTokens.Space.s4
    static let diffChipHeight: CGFloat = DesignTokens.Size.s24
}

/// The eye of a secure ``FieldBox``: a 16-point icon in a 20-point button, 6 from the right border, the text
/// stopping 8 before it.
private enum FieldBoxMetrics {
    static let revealIcon: CGFloat = 16
    static let revealSide: CGFloat = DesignTokens.Size.s20
    static let revealInset = DesignTokens.Space.s6
    static let revealGap = DesignTokens.Space.s8
}

/// A text field in the form look: 34 points tall, terminal surface, control border, 6-point corners.
///
/// The border turns accent while the field has the keyboard and red when ``isInvalid`` is set.
package final class FieldBox: FieldSurface {
    /// The editable text field inside.
    package let field: NSTextField
    /// Whether a secure field shows its value as plain text; flipped by the eye at the right end.
    package private(set) var isRevealed = false
    private let horizontalPadding: CGFloat
    private let isLiteral: Bool
    private let font: NSFont
    private let placeholder: String
    private let reveal: ChromeButton?

    /// Creates a field.
    ///
    /// - Parameters:
    ///   - text: Initial value.
    ///   - placeholder: Muted text shown while empty.
    ///   - font: Text font; mono for names and commands.
    ///   - padding: Inner left and right padding.
    ///   - isSecure: Shows dots for a value that must stay hidden.
    ///   - isLiteral: Takes the text exactly as typed, for a name, host or user: no predictions, completions,
    ///     corrections or replacements.
    ///   - canReveal: Puts the eye at the right end of a secure field, which shows and hides the value.
    package init(
        text: String = "",
        placeholder: String = "",
        font: NSFont = Typography.monoRow,
        padding: CGFloat = DesignTokens.Space.s10,
        isSecure: Bool = false,
        isLiteral: Bool = false,
        canReveal: Bool = false
    ) {
        horizontalPadding = padding
        self.isLiteral = isLiteral
        self.font = font
        self.placeholder = placeholder
        field = isSecure ? NSSecureTextField() : NSTextField()
        reveal = isSecure && canReveal ? ChromeButton(icon: .eye, style: .statusIcon) : nil
        super.init()
        input = field
        if isLiteral, !isSecure { field.cell = LiteralFieldCell(textCell: "") }
        field.focusRingType = .none
        dressCell(text: text)
        addSubview(field)
        if let reveal {
            reveal.iconSize = FieldBoxMetrics.revealIcon
            reveal.setAccessibilityLabel("Show value")
            reveal.onPress = { [weak self] in self?.toggleReveal() }
            addSubview(reveal)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        var right = horizontalPadding
        if let reveal {
            let side = FieldBoxMetrics.revealSide
            let x = bounds.width - FieldBoxMetrics.revealInset - side
            reveal.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
            right = bounds.width - x + FieldBoxMetrics.revealGap
        }
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: horizontalPadding,
            y: (bounds.height - height) / 2,
            width: max(0, bounds.width - horizontalPadding - right),
            height: height
        )
    }

    /// Shows a hidden value as plain text, or hides a shown one, keeping the keyboard and the selection.
    private func toggleReveal() {
        let editor = field.currentEditor()
        let hadKeyboard = editor != nil && window?.firstResponder === editor
        let selection = editor?.selectedRange
        if hadKeyboard { window?.endEditing(for: field) }
        let text = field.stringValue
        let label = field.accessibilityLabel()
        isRevealed.toggle()
        field.cell =
            isRevealed
            ? (isLiteral ? LiteralFieldCell(textCell: "") : NSTextFieldCell(textCell: ""))
            : NSSecureTextFieldCell(textCell: "")
        dressCell(text: text)
        field.setAccessibilityLabel(label)
        reveal?.icon = isRevealed ? .eyeOff : .eye
        reveal?.setAccessibilityLabel(isRevealed ? "Hide value" : "Show value")
        if hadKeyboard, window?.makeFirstResponder(field) == true, let selection {
            field.currentEditor()?.selectedRange = selection
        }
    }

    /// Gives the field's cell the form look and `text`.
    private func dressCell(text: String) {
        field.font = font
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.textColor = Theme.Color.textPrimary.nsColor
        field.cell?.isScrollable = true
        // The cell keeps whether completion is on, and the field turns it on in any editor it gets.
        if isLiteral { field.isAutomaticTextCompletionEnabled = false }
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: font]
        )
        field.stringValue = text
    }

    override package func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    /// The text typed, without what the field editor shows but the user did not type yet: an inline prediction
    /// stands in the field's text as marked text until it is taken or dropped.
    package var typedText: String {
        guard let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() else {
            return field.stringValue
        }
        let text = editor.string as NSString
        return text.replacingCharacters(in: editor.markedRange(), with: "")
    }
}

/// The cell of a literal ``FieldBox``: its own field editor, which predicts, completes, corrects and replaces
/// nothing, so the window's shared editor keeps its settings for the other fields.
private final class LiteralFieldCell: NSTextFieldCell {
    private lazy var editor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.inlinePredictionType = .no
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor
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
        // One line even for pasted text with line breaks: they become spaces instead of a second row.
        cell?.usesSingleLineMode = true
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
            Checkbox.drawBox(
                in: bounds,
                state: owner?.isOn == true ? .all : .none,
                isEnabled: owner?.isEnabled ?? true
            )
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension Checkbox {
    struct BoxLook {
        enum Tick {
            /// A line through points given as fractions of the box, y up.
            case line([CGPoint])
            /// ``Icon/tick`` inset from the box and stroked `lineWidth` wide on its grid, in a flipped context.
            case icon(inset: CGFloat, lineWidth: CGFloat)
        }

        var radius: CGFloat
        var border: CGFloat
        var offBorder: RGBA
        /// Outlines the box in its fill while on: it then covers what its outline covers while off.
        var outlinesFill: Bool
        var tick: Tick
        /// The dash of a box some of whose items are on, as the points of a line.
        var dash = [ControlMetrics.dashStart, ControlMetrics.dashEnd]

        static let control = BoxLook(
            radius: DesignTokens.Radius.xs,
            border: Metrics.borderWidth,
            offBorder: Theme.Color.borderControl,
            outlinesFill: false,
            tick: .line([ControlMetrics.tickStart, ControlMetrics.tickCorner, ControlMetrics.tickEnd])
        )
        /// The boxes of the Git log's filters: a slightly longer dash.
        static let filterRow = with(
            tick: [ControlMetrics.tickStart, ControlMetrics.tickCorner, ControlMetrics.tickEnd],
            dash: [CGPoint(x: 0.27, y: 0.5), CGPoint(x: 0.73, y: 0.5)]
        )
        /// The boxes of a ``CheckTree``: the tick a little lower.
        static let tree = with(
            tick: [CGPoint(x: 0.25, y: 0.48), CGPoint(x: 0.43, y: 0.30), CGPoint(x: 0.76, y: 0.68)],
            dash: [CGPoint(x: 0.28, y: 0.5), CGPoint(x: 0.72, y: 0.5)]
        )
        static let sessionsFilter = BoxLook(
            radius: DesignTokens.Radius.s2xs,
            border: ControlMetrics.filterBoxBorder,
            offBorder: Theme.Color.statusIdle,
            outlinesFill: true,
            tick: .icon(inset: ControlMetrics.filterTickInset, lineWidth: ControlMetrics.filterTickWidth)
        )

        private static func with(tick: [CGPoint], dash: [CGPoint]) -> BoxLook {
            var look = control
            look.tick = .line(tick)
            look.dash = dash
            return look
        }
    }

    /// Draws the box in the current context, flipped or not.
    static func drawBox(in rect: NSRect, state: GroupCheck, isEnabled: Bool = true, look: BoxLook = .control) {
        let inset = look.border / 2
        let shape = NSBezierPath(
            roundedRect: rect.insetBy(dx: inset, dy: inset),
            xRadius: look.radius,
            yRadius: look.radius
        )
        shape.lineWidth = look.border
        guard state != .none else {
            look.offBorder.nsColor.setStroke()
            shape.stroke()
            return
        }
        let fill = (isEnabled ? Theme.Color.accent : Theme.Color.fillDisabled).nsColor
        fill.setFill()
        shape.fill()
        if look.outlinesFill {
            fill.setStroke()
            shape.stroke()
        }
        let mark = (isEnabled ? Theme.Color.onAccent : Theme.Color.textMuted).nsColor
        switch (state, look.tick) {
        case (.some, _):
            stroke(look.dash, in: rect, color: mark)
        case (_, .line(let points)):
            stroke(points, in: rect, color: mark)
        case (_, .icon(let inset, let lineWidth)):
            Icon.tick.draw(in: rect.insetBy(dx: inset, dy: inset), color: mark, lineWidth: lineWidth)
        }
    }

    private static func stroke(_ fractions: [CGPoint], in rect: NSRect, color: NSColor) {
        let isFlipped = NSGraphicsContext.current?.isFlipped ?? false
        let line = NSBezierPath()
        for (index, fraction) in fractions.enumerated() {
            let y = isFlipped ? 1 - fraction.y : fraction.y
            let point = NSPoint(x: rect.minX + rect.width * fraction.x, y: rect.minY + rect.height * y)
            if index == 0 { line.move(to: point) } else { line.line(to: point) }
        }
        line.lineWidth = ControlMetrics.tickWidth
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        color.setStroke()
        line.stroke()
    }
}

/// The box of a ``Checkbox`` alone, for a row that lays out its own label and takes the clicks.
final class TickBox: NSView {
    private let state: GroupCheck
    private let look: Checkbox.BoxLook

    init(_ state: GroupCheck, look: Checkbox.BoxLook = .control) {
        self.state = state
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: Metrics.checkboxSize, height: Metrics.checkboxSize))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize { NSSize(width: Metrics.checkboxSize, height: Metrics.checkboxSize) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Checkbox.drawBox(in: bounds, state: state, look: look)
    }
}

/// One choice of a ``SegmentedControl``.
package struct Segment: Sendable {
    package var title: String
    /// The title's own font and colour, such as a Backlog label's mono in its colour; `nil` for the control's.
    package var titleFont: NSFont?
    package var titleColor: RGBA?
    /// Glyph before the title, such as `✻`.
    package var glyph: String?
    package var glyphColor: RGBA
    /// Key label in mono after the title, such as `w`.
    package var key: String?
    package var hint: String?
    /// An icon in place of the title, which VoiceOver still reads.
    package var icon: Icon?

    package init(
        _ title: String,
        titleFont: NSFont? = nil,
        titleColor: RGBA? = nil,
        glyph: String? = nil,
        glyphColor: RGBA = Theme.Color.textMuted,
        key: String? = nil,
        hint: String? = nil
    ) {
        self.title = title
        self.titleFont = titleFont
        self.titleColor = titleColor
        self.glyph = glyph
        self.glyphColor = glyphColor
        self.key = key
        self.hint = hint
    }

    package init(icon: Icon, named title: String, hint: String? = nil) {
        self.init(title, hint: hint)
        self.icon = icon
    }
}

/// A segmented control: a sunken track with the chosen segment raised.
package class SegmentedControl: SegmentTrack {
    /// How tall the control is and what it is for.
    package enum Size: Sendable {
        /// 34 points tall, for forms: `border-control`, radius 8.
        case large
        /// 30 points tall with a 2-point inset, for Review's header and Add to Backlog
        /// (`Whole file w | Changes c | Final f`): `border-divider`, radius 8.
        case medium
        /// 26 points tall with a 1-point inset, for panels and Settings (`All | Changes`): `border-divider`, radius 6.
        case small
        /// 18-point segments in a 1-point inset track, for a choice inside a list's row (`copy | sync` of Workspace
        /// settings): `border-divider`, radius 6, segments 4, no fill of its own, the unchosen labels `text-muted`.
        case row
        /// 22-point segments in a 2-point inset track, for a group floating over a file (Markdown's modes, the picture
        /// zoom): `surface-chrome`, `border-control`, radius 8, the unchosen `text-muted`.
        case floating

        /// Space between the track's border and the segments.
        package var inset: CGFloat {
            switch self {
            case .large, .medium: DesignTokens.Space.s2
            case .small, .row: ControlMetrics.smallSegmentsInset
            case .floating: ControlMetrics.floatingSegmentsInset
            }
        }

        /// From the track's outer edge to a segment: its inset and border.
        package var edge: CGFloat { inset + ControlMetrics.border }

        package var gap: CGFloat {
            switch self {
            case .large, .medium, .row: DesignTokens.Space.s2
            case .small: ControlMetrics.smallSegmentsInset
            case .floating: ControlMetrics.floatingSegmentsInset
            }
        }

        package var height: CGFloat {
            switch self {
            case .large: DesignTokens.Size.field
            case .medium: DesignTokens.Size.s24 + edge * 2
            case .small: ControlMetrics.smallSegmentsHeight
            case .row: DesignTokens.Size.s18 + edge * 2
            case .floating: ControlMetrics.floatingSegmentHeight + edge * 2
            }
        }

        /// The height of a segment inside the track.
        package var segmentHeight: CGFloat { height - edge * 2 }

        package var border: RGBA {
            self == .large || self == .floating ? Theme.Color.borderControl : Theme.Color.borderDivider
        }

        package var radius: CGFloat {
            self == .small || self == .row ? DesignTokens.Radius.sm : DesignTokens.Radius.md
        }

        /// The track's corner less its inset, so a segment's corner runs beside the track's; a row's segments are
        /// as round as a tab's ×.
        package var segmentRadius: CGFloat { self == .row ? DesignTokens.Radius.xs : radius - inset }

        /// The track's fill: none for a row, which stands on the row's own.
        package var track: RGBA? {
            switch self {
            case .large, .medium, .small: Theme.Color.surfaceTerminal
            case .row: nil
            case .floating: Theme.Color.surfaceChrome
            }
        }

        /// The colour of the labels not chosen.
        package var unchosenText: RGBA {
            self == .row || self == .floating ? Theme.Color.textMuted : Theme.Color.textBody
        }

        /// The fill of a segment not chosen under the pointer: one step over the track, well under the chosen one's.
        package var hoverFill: RGBA {
            self == .floating ? Theme.Color.surfaceSelectedInactive : Theme.Color.surfaceChrome
        }

        package var segmentPadding: CGFloat {
            switch self {
            case .large: DesignTokens.Space.s12
            case .medium: DesignTokens.Space.s10
            case .small, .row: ControlMetrics.smallSegmentPadding
            case .floating: ControlMetrics.floatingSegmentPadding
            }
        }

        /// How far labels sit left of the padding, and how much the gaps after them give back.
        fileprivate var pull: CGFloat { self == .medium || self == .floating ? 0 : ControlMetrics.segmentPull }
        fileprivate var trim: CGFloat { self == .medium || self == .floating ? 0 : ControlMetrics.segmentTrim }
        fileprivate var centersTitle: Bool { self == .floating }

        /// The text style of the labels.
        package var textStyle: TextStyle {
            switch self {
            case .large: DesignTokens.Text.row
            case .medium: DesignTokens.Text.small
            case .small, .floating: DesignTokens.Text.hint
            case .row: DesignTokens.Text.caption
            }
        }

        /// The font of the labels.
        package var font: NSFont { textStyle.nsFont }

        fileprivate func titleLabel(_ text: String, font: NSFont? = nil, color: RGBA = Theme.Color.textBody)
            -> TextLabel
        {
            TextLabel(text, font: font ?? self.font, color: color)
        }
    }

    /// The chosen segment, `nil` for none.
    package var choice: Int? {
        didSet { updateSegments() }
    }
    /// The chosen segment; with none chosen, the first.
    package var selectedIndex: Int {
        get { choice ?? 0 }
        set { choice = newValue }
    }
    /// True when a click on the chosen segment takes the choice off, as Add to Backlog's label.
    package var clearsOnRepeat = false
    /// False for a switch that shows what its owner holds: a press only reports, and the owner sets the choice.
    package var choosesOnPress = true
    /// Runs after the user picked another segment.
    package var onChange: ((Int) -> Void)?
    private var buttons: [SegmentButton] = []
    private var hints: [String?]

    /// Creates a control.
    ///
    /// - Parameters:
    ///   - segments: Choices left to right.
    ///   - selectedIndex: The chosen one.
    ///   - size: How tall it is; the default is 34 points for forms.
    package init(_ segments: [Segment], selectedIndex: Int?, size: Size = .large) {
        choice = selectedIndex
        hints = segments.map(\.hint)
        super.init(size: size)
        for (index, segment) in segments.enumerated() {
            let button = SegmentButton(segment: segment, size: size)
            button.toolTip = segment.hint
            button.onPress = { [weak self] in
                guard let self else { return }
                guard choice != index else {
                    if clearsOnRepeat { choice = nil }
                    return
                }
                if choosesOnPress { choice = index }
                onChange?(index)
            }
            buttons.append(button)
            addSubview(button)
        }
        updateSegments()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var fittingSize: NSSize {
        let widths = buttons.map(\.fittingWidth).reduce(0, +)
        let gaps = CGFloat(max(0, buttons.count - 1)) * size.gap
        return NSSize(width: widths + gaps + size.edge * 2, height: size.height)
    }

    override package func layout() {
        super.layout()
        let edge = size.edge
        var x = edge
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: x, y: edge, width: width, height: bounds.height - edge * 2)
            x += width + size.gap
        }
    }

    package func setHint(_ hint: String?, at index: Int) {
        guard buttons.indices.contains(index) else { return }
        hints[index] = hint
        if buttons[index].isEnabled { buttons[index].toolTip = hint }
    }

    private func updateSegments() {
        for (index, button) in buttons.enumerated() { button.isSelected = index == choice }
    }

    /// Gives a segment a new title, such as with a number that changed.
    package func setTitle(_ title: String, at index: Int) {
        guard buttons.indices.contains(index) else { return }
        buttons[index].setTitle(title)
        needsLayout = true
    }

    /// Shows a number after a segment's title, in its size and weight, muted (body on the chosen segment):
    /// `Inbox 3`; `nil` shows none.
    package func setCount(_ count: Int?, at index: Int) {
        guard buttons.indices.contains(index) else { return }
        buttons[index].setCount(count.map(String.init))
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

    final class SegmentButton: SegmentCell {
        var accessibilityName: String?
        private let title: TextLabel
        /// The title's own colour, kept whether chosen or not.
        private let titleColor: RGBA?
        private let icon: IconView?
        private let glyph: TextLabel?
        private let glyphColor: RGBA
        private let key: TextLabel?
        /// Made on the first number, so a segment without one keeps only its title and key.
        private var count: TextLabel?

        init(segment: Segment, size: Size, role: NSAccessibility.Role = .radioButton) {
            glyphColor = segment.glyphColor
            titleColor = segment.titleColor
            title = size.titleLabel(segment.title, font: segment.titleFont)
            icon = segment.icon.map { IconView($0, size: ControlMetrics.iconSegmentIcon) }
            glyph = segment.glyph.map { text in
                let label = size.titleLabel("")
                label.showMarked(text)
                return label
            }
            key = segment.key.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
            super.init(size: size, role: role)
            if size.centersTitle { title.alignment = .center }
            addSubview(icon ?? title)
            if let key { addSubview(key) }
            if let glyph { addSubview(glyph) }
            restyle()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        func setTitle(_ text: String) {
            if title.stringValue != text { title.stringValue = text }
            needsLayout = true
        }

        func setCount(_ text: String?) {
            guard let text else {
                count?.removeFromSuperview()
                count = nil
                needsLayout = true
                return
            }
            if let count {
                if count.stringValue != text { count.stringValue = text }
            } else {
                let label = size.titleLabel(text)
                addSubview(label)
                count = label
                restyle()
            }
            needsLayout = true
        }

        /// The number's width with its gap, none while it is hidden.
        private var countWidth: CGFloat {
            count.map { DesignTokens.Space.s6 + $0.fittingWidth - size.trim } ?? 0
        }

        override func tint(_ color: RGBA) {
            icon?.color = color
            guard isEnabled else {
                title.color = color
                glyph?.color = color
                key?.color = color
                count?.color = color
                return
            }
            title.color = titleColor ?? color
            glyph?.color = glyphColor
            key?.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
            // text-muted on the pressed surface of the chosen one would not read.
            count?.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        }

        var fittingWidth: CGFloat {
            if icon != nil { return ControlMetrics.iconSegmentWidth }
            let glyphWidth = glyph.map { $0.fittingWidth + DesignTokens.Space.s6 - size.trim } ?? 0
            let keyWidth = key.map { DesignTokens.Space.s6 + $0.fittingWidth } ?? 0
            return size.segmentPadding * 2 + glyphWidth + title.fittingWidth - size.trim + countWidth + keyWidth
        }

        override func layout() {
            super.layout()
            if let icon {
                let side = ControlMetrics.iconSegmentIcon
                let origin = NSPoint(
                    x: ((bounds.width - side) / 2).rounded(),
                    y: ((bounds.height - side) / 2).rounded()
                )
                icon.frame = NSRect(origin: origin, size: NSSize(width: side, height: side))
                return
            }
            var x = size.segmentPadding - size.pull
            if let glyph {
                let width = glyph.fittingWidth
                place(glyph, x: x, height: bounds.height, width: width)
                x += width + DesignTokens.Space.s6 - size.trim
            }
            guard key != nil || count != nil else {
                let left = glyph == nil && size.centersTitle ? 0 : x
                place(title, x: left, height: bounds.height, width: bounds.width - left)
                return
            }
            place(title, x: x, height: bounds.height, width: title.fittingWidth)
            x += title.fittingWidth
            if let count {
                x += DesignTokens.Space.s6 - size.trim
                place(count, x: x, height: bounds.height, width: count.fittingWidth)
                x += count.fittingWidth
            }
            guard let key else { return }
            x += DesignTokens.Space.s6
            place(key, x: x, height: bounds.height, width: key.fittingWidth)
        }

        override func accessibilityLabel() -> String? {
            accessibilityName ?? count.map { "\(title.stringValue) \($0.stringValue)" } ?? title.stringValue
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
///
/// Its border lightens under the pointer.
package final class DiffStatChip: Surface {
    package var onPress: (() -> Void)?
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private var hovering = false {
        didSet { border = hovering ? Theme.Color.textDisabled : Theme.Color.borderControl }
    }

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

    override package func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
        // A chip that a scroll or a layout moves from under a resting pointer gets no `mouseExited`, and one that
        // moves under it no `mouseEntered`.
        let inside = isMouseInside
        if hovering != inside { hovering = inside }
    }

    override package func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override package func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override package func mouseDown(with event: NSEvent) {}
}
