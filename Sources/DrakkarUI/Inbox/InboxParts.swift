import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the small parts of an Inbox item: plates, chips, the level's edge.
enum InboxPartMetrics {
    /// A label's own inset at each side, which the padding around it takes in.
    static let labelInset: CGFloat = 2
    /// A plate: `small` on its line of 18, `padding: 1px 6px`.
    static let plaqueHeight: CGFloat = DesignTokens.Size.s20
    static let plaqueSide: CGFloat = DesignTokens.Space.s6 - labelInset
    /// A chip: 11 or 12 on a line of 16, `padding: 1px 6px`.
    static let chipHeight: CGFloat = DesignTokens.Size.s18
    static let chipSide: CGFloat = DesignTokens.Space.s6 - labelInset
    static let chipIcon: CGFloat = 12
    /// A project's name to `suggested` after it: the chip's 4 and the word's own 4.
    static let suggestedGap = DesignTokens.Space.s8
    /// The line of a group's head, `heading`.
    static let groupHeadHeight: CGFloat = DesignTokens.Size.s20
    /// The level's edge at the left of a problem's card.
    static let edgeWidth: CGFloat = 3
    /// The warning under an item's head: `padding: 8px 12px`, its lock 2 down the first line.
    static let warningTop = DesignTokens.Space.s8
    static let warningSide = DesignTokens.Space.s12
    static let warningIcon: CGFloat = 14
    static let warningIconTop: CGFloat = 2
    /// A line of quiet actions.
    static let actionsHeight: CGFloat = DesignTokens.Size.s18
}

/// Text on lines of a set height, as a page's `line-height` sets them: every line that tall, its letters in the middle.
enum InboxLines {
    /// Returns `text` on lines of `height`, its letters centred for `font`, the font of most of it; the paragraph
    /// style it has keeps its indents and tabs.
    static func set(_ text: NSAttributedString, height: CGFloat, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: out.length)
        guard whole.length > 0 else { return out }
        // TextKit puts what a line has over its letters' own height above them.
        let natural = NSLayoutManager().defaultLineHeight(for: font)
        out.addAttribute(.baselineOffset, value: max(0, (height - natural) / 2), range: whole)
        out.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            let paragraph =
                (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            out.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
        return out
    }

    /// Sets the text of `label` on the lines of `style`, the style it is in.
    static func set(_ label: TextLabel, style: TextStyle) {
        let text =
            label.attributedStringValue.length > 0
            ? label.attributedStringValue
            : NSAttributedString(string: label.stringValue, attributes: [.font: style.nsFont])
        label.attributedStringValue = set(text, height: style.lineHeight, font: style.nsFont)
    }
}

/// A plate over an item: `● 2 urgent` in red, `● 2 high` in yellow, `1 normal` and `3 tasks` in a frame.
final class InboxPlaque: Surface {
    /// How it looks.
    enum Look: Equatable {
        case urgent
        case high
        case neutral
    }

    private let label: TextLabel

    init(_ text: String, look: Look) {
        let color: RGBA
        switch look {
        case .urgent: color = Theme.Color.statusError
        case .high: color = Theme.Color.statusWaiting
        case .neutral: color = Theme.Color.textMuted
        }
        label = TextLabel(text, style: DesignTokens.Text.small, color: color)
        switch look {
        case .urgent: super.init(background: Theme.Color.statusErrorFill, cornerRadius: DesignTokens.Radius.xs)
        case .high: super.init(background: Theme.Color.promptFill, cornerRadius: DesignTokens.Radius.xs)
        case .neutral: super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        }
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What it says.
    var text: String { label.stringValue }

    var fittingWidth: CGFloat { label.fittingWidth + InboxPartMetrics.plaqueSide * 2 }

    override func layout() {
        super.layout()
        place(label, x: InboxPartMetrics.plaqueSide, height: bounds.height, width: label.fittingWidth)
    }
}

/// The plates under an item's title: each severity that occurs, then ` · ` and the tasks.
final class InboxCountsLine: FlippedView {
    private let parts: [NSView]

    /// What the line says of `counts` and `tasks`, in its order: none when there is nothing to count.
    static func plaques(of counts: InboxPlanLayout.Counts?, tasks: Int) -> [(text: String, look: InboxPlaque.Look)] {
        var plaques: [(String, InboxPlaque.Look)] = []
        if let counts {
            if counts.urgent > 0 { plaques.append(("● \(counts.urgent) urgent", .urgent)) }
            if counts.high > 0 { plaques.append(("● \(counts.high) high", .high)) }
            if counts.normal > 0 { plaques.append(("\(counts.normal) normal", .neutral)) }
        }
        if tasks > 0 { plaques.append((tasks == 1 ? "1 task" : "\(tasks) tasks", .neutral)) }
        return plaques
    }

    /// Creates the line, `nil` when it would say nothing.
    init?(counts: InboxPlanLayout.Counts?, tasks: Int) {
        let plaques = Self.plaques(of: counts, tasks: tasks)
        guard !plaques.isEmpty else { return nil }
        var parts: [NSView] = []
        for (index, plaque) in plaques.enumerated() {
            // The tasks are another kind of thing than the severities before them.
            if index > 0, index == plaques.count - 1, tasks > 0 {
                parts.append(TextLabel("·", style: DesignTokens.Text.small, color: Theme.Color.textMuted))
            }
            parts.append(InboxPlaque(plaque.text, look: plaque.look))
        }
        self.parts = parts
        super.init(frame: .zero)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The plates, in their order.
    var plaques: [InboxPlaque] { parts.compactMap { $0 as? InboxPlaque } }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for part in parts {
            let width = (part as? InboxPlaque)?.fittingWidth ?? (part as? TextLabel)?.fittingWidth ?? 0
            if part is InboxPlaque {
                part.frame = NSRect(x: x, y: 0, width: width, height: InboxPartMetrics.plaqueHeight)
            } else {
                place(part, x: x, height: InboxPartMetrics.plaqueHeight, width: width)
            }
            x += width + DesignTokens.Space.s8
        }
    }
}

/// A yellow warning under an item's head, with the action that settles it at its right: `Agent wasn't allowed to
/// use jira.search — …  Allow in Tools`.
final class InboxWarningBar: Surface {
    private let icon: IconView
    private let text: TextLabel
    /// The action, `nil` when there is nothing to do here.
    let action: ChromeButton?

    /// Creates the bar.
    ///
    /// - Parameters:
    ///   - text: What it says, its runs of code in mono.
    ///   - icon: Its icon, in the warning's colour.
    ///   - action: The words of its action, `nil` for none.
    ///   - onAction: Runs on the action.
    init(text: NSAttributedString, icon: Icon = .lock, action: String?, onAction: (() -> Void)? = nil) {
        self.icon = IconView(icon, size: InboxPartMetrics.warningIcon, color: Theme.Color.statusWaiting)
        let label = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        label.attributedStringValue = text
        self.text = label
        self.action = action.map { ChromeButton($0, style: .link, onPress: onAction) }
        self.action?.textFont = DesignTokens.Text.body.nsFont
        super.init(
            background: Theme.Color.promptFill,
            border: Theme.Color.promptBorder,
            cornerRadius: DesignTokens.Radius.sm
        )
        [self.icon, label].forEach(addSubview)
        if let button = self.action { addSubview(button) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The words, as shown.
    var words: String { text.stringValue }

    private typealias Dims = InboxPartMetrics

    private var actionWidth: CGFloat { action?.intrinsicContentSize.width ?? 0 }

    private func textWidth(in width: CGFloat) -> CGFloat {
        let used = Dims.warningSide * 2 + Dims.warningIcon + DesignTokens.Space.s8
        return max(0, width - used - (action == nil ? 0 : actionWidth + DesignTokens.Space.s8))
    }

    /// The height of the bar at `width`.
    func height(width: CGFloat) -> CGFloat {
        Dims.warningTop * 2 + max(Dims.actionsHeight, text.fittingHeight(width: textWidth(in: width)))
    }

    override func layout() {
        super.layout()
        let top = Dims.warningTop
        icon.frame = NSRect(
            x: Dims.warningSide,
            y: top + Dims.warningIconTop,
            width: Dims.warningIcon,
            height: Dims.warningIcon
        )
        let x = Dims.warningSide + Dims.warningIcon + DesignTokens.Space.s8
        let width = textWidth(in: bounds.width)
        text.frame = NSRect(x: x, y: top, width: width, height: text.fittingHeight(width: width))
        if let action {
            action.frame = NSRect(
                x: bounds.width - Dims.warningSide - actionWidth,
                y: top,
                width: actionWidth,
                height: Dims.actionsHeight
            )
        }
    }
}

/// The head of a group of an item: its name, how many it holds and a line to the edge.
final class InboxGroupHead: FlippedView {
    private let name: TextLabel
    private let count: TextLabel
    private let line = Surface(background: Theme.Color.borderDivider)

    init(name: String, count: Int) {
        self.name = TextLabel(name, style: DesignTokens.Text.heading, color: Theme.Color.textPrimary)
        self.count = TextLabel("\(count)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        [self.name, self.count, line].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let nameWidth = min(name.fittingWidth, bounds.width / 2)
        place(name, x: 0, height: height, width: nameWidth)
        var x = nameWidth + gap - InboxPartMetrics.labelInset * 2
        place(count, x: x, height: height, width: count.fittingWidth)
        x += count.fittingWidth + DesignTokens.Space.s12 - InboxPartMetrics.labelInset
        line.frame = NSRect(x: x, y: (height / 2).rounded(), width: max(0, bounds.width - x), height: 1)
    }
}

/// A short label of a point after its title or under its text: `#export` in mono in the colour its text picks, a
/// repository with a folder, a project the agent suggests.
final class InboxChip: Surface {
    /// What the chip shows.
    enum Kind: Equatable {
        /// The agent's label of a problem.
        case tag(String)
        /// A repository of a folder of several.
        case repository(String)
        /// The project the agent thinks a point is for.
        case suggested(String)
    }

    let kind: Kind
    private let icon: IconView?
    private let label: TextLabel
    private let note: TextLabel?

    init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .tag(let tag):
            icon = nil
            label = TextLabel("#\(tag)", style: DesignTokens.Text.monoSmall, color: TagPalette.color(of: tag))
            note = nil
        case .repository(let name):
            icon = IconView(.folder, size: InboxPartMetrics.chipIcon, color: Theme.Color.textMuted)
            label = TextLabel(name, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            note = nil
        case .suggested(let name):
            icon = IconView(.folder, size: InboxPartMetrics.chipIcon, color: Theme.Color.textMuted)
            label = TextLabel(name, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            note = TextLabel("suggested", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        }
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        [icon, label, note].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The text it shows.
    var text: String { label.stringValue }

    private typealias Dims = InboxPartMetrics

    private var iconRoom: CGFloat {
        icon == nil ? 0 : Dims.chipIcon + DesignTokens.Space.s4 - Dims.labelInset
    }

    var fittingWidth: CGFloat {
        let noteWidth = note.map { Dims.suggestedGap - Dims.labelInset * 2 + $0.fittingWidth } ?? 0
        return Dims.chipSide * 2 + (icon == nil ? 0 : Dims.labelInset) + iconRoom + label.fittingWidth + noteWidth
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = Dims.chipSide
        if let icon {
            x += Dims.labelInset
            icon.frame = NSRect(x: x, y: (height - Dims.chipIcon) / 2, width: Dims.chipIcon, height: Dims.chipIcon)
            x += iconRoom
        }
        place(label, x: x, height: height, width: label.fittingWidth)
        x += label.fittingWidth
        if let note {
            x += Dims.suggestedGap - Dims.labelInset * 2
            place(note, x: x, height: height, width: note.fittingWidth)
        }
    }

    /// Returns the width of `chips` in one line, `gap` between them.
    static func lineWidth(of chips: [InboxChip], gap: CGFloat) -> CGFloat {
        chips.reduce(0) { $0 + $1.fittingWidth } + gap * CGFloat(max(0, chips.count - 1))
    }

    /// Lays `chips` in lines from `origin` that wrap at `width`, `gap` apart, each no wider than that.
    ///
    /// - Returns: The height of the lines.
    static func flow(_ chips: [InboxChip], from origin: NSPoint, width: CGFloat, gap: CGFloat, places: Bool)
        -> CGFloat
    {
        guard !chips.isEmpty else { return 0 }
        var used: CGFloat = 0
        var top: CGFloat = 0
        for chip in chips {
            let chipWidth = min(chip.fittingWidth, width)
            if used > 0, used + gap + chipWidth > width {
                top += Dims.chipHeight + gap
                used = 0
            }
            let start = used > 0 ? used + gap : 0
            if places {
                chip.frame = NSRect(x: origin.x + start, y: origin.y + top, width: chipWidth, height: Dims.chipHeight)
            }
            used = start + chipWidth
        }
        return top + Dims.chipHeight
    }
}

/// A title that wraps with chips after its last word, as inline text would: 8 after it on its last line while they
/// fit there, else on lines of their own under it.
enum InboxTitleFlow {
    /// Arranges `title` and `chips` from `origin` within `width`, setting the frames if it `places`.
    ///
    /// - Returns: The height they take.
    static func arrange(
        _ title: TextLabel,
        chips: [InboxChip],
        at origin: NSPoint,
        width: CGFloat,
        places: Bool
    ) -> CGFloat {
        let gap = DesignTokens.Space.s8
        let line = title.fittingHeight(width: .greatestFiniteMagnitude)
        let chipsWidth = InboxChip.lineWidth(of: chips, gap: gap)
        // The label's inset after the text stands in the gap.
        let inset = InboxPartMetrics.labelInset
        if title.fittingWidth + gap - inset + chipsWidth <= width {
            if places {
                title.frame = NSRect(x: origin.x, y: origin.y, width: title.fittingWidth, height: line)
                var x = origin.x + title.fittingWidth + gap - inset
                for chip in chips {
                    chip.frame = NSRect(
                        x: x,
                        y: origin.y + ((line - InboxPartMetrics.chipHeight) / 2).rounded(),
                        width: chip.fittingWidth,
                        height: InboxPartMetrics.chipHeight
                    )
                    x += chip.fittingWidth + gap
                }
            }
            return max(line, chips.isEmpty ? 0 : InboxPartMetrics.chipHeight)
        }
        let height = title.fittingHeight(width: width)
        if places { title.frame = NSRect(x: origin.x, y: origin.y, width: width, height: height) }
        guard !chips.isEmpty else { return height }
        let last = lastLineEnd(of: title.attributedStringValue, width: width)
        let lastTop = origin.y + height - line
        if last + gap + chipsWidth <= width {
            if places {
                var x = origin.x + last + gap
                for chip in chips {
                    chip.frame = NSRect(
                        x: x,
                        y: lastTop + ((line - InboxPartMetrics.chipHeight) / 2).rounded(),
                        width: chip.fittingWidth,
                        height: InboxPartMetrics.chipHeight
                    )
                    x += chip.fittingWidth + gap
                }
            }
            return height
        }
        let top = height + DesignTokens.Space.s4
        let chipsHeight = InboxChip.flow(
            chips,
            from: NSPoint(x: origin.x + inset, y: origin.y + top),
            width: width - inset,
            gap: gap,
            places: places
        )
        return top + chipsHeight
    }

    /// Returns where the last line of `text` ends when wrapped to `width` as a label wraps it, its inset included.
    static func lastLineEnd(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = InboxPartMetrics.labelInset
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var end: CGFloat = 0
        let glyphs = NSRange(location: 0, length: manager.numberOfGlyphs)
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in end = used.maxX }
        return ceil(end)
    }
}

/// What can be done with a problem or a task, quiet until wanted: `Start agent ▾ · Add to Backlog`.
///
/// Muted at rest, body-coloured while the pointer is on the card or row they act on (``isLit``), accent on the
/// action under the pointer and on the one whose menu is open.
final class InboxQuietActions: FlippedView {
    let startButton = ChromeButton("Start agent", style: .quiet)
    let addButton = ChromeButton("Add to Backlog", style: .quiet)
    private let separator = TextLabel("·", style: DesignTokens.Text.small, color: Theme.Color.textMuted)

    /// Creates the actions.
    ///
    /// - Parameters:
    ///   - addOpensMenu: `Add to Backlog` asks which project first, so it wears a chevron.
    ///   - isEnabled: False while what they take is under way.
    init(addOpensMenu: Bool, isEnabled: Bool) {
        super.init(frame: .zero)
        startButton.trailingIcon = .chevronDown
        if addOpensMenu { addButton.trailingIcon = .chevronDown }
        startButton.isEnabled = isEnabled
        addButton.isEnabled = isEnabled
        [startButton, separator, addButton].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True while the pointer is on what they act on.
    var isLit = false {
        didSet {
            guard isLit != oldValue else { return }
            let color = isLit ? Theme.Color.textBody : nil
            startButton.textColor = color
            addButton.textColor = color
        }
    }

    private var separatorWidth: CGFloat { separator.fittingWidth - InboxPartMetrics.labelInset * 2 }

    var fittingWidth: CGFloat {
        startButton.intrinsicContentSize.width + addButton.intrinsicContentSize.width + separatorWidth
            + DesignTokens.Space.s8 * 2
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x: CGFloat = 0
        let startWidth = startButton.intrinsicContentSize.width
        startButton.frame = NSRect(x: x, y: 0, width: startWidth, height: height)
        x += startWidth + DesignTokens.Space.s8 - InboxPartMetrics.labelInset
        place(separator, x: x, height: height, width: separator.fittingWidth)
        x += separatorWidth + InboxPartMetrics.labelInset + DesignTokens.Space.s8
        addButton.frame = NSRect(x: x, y: 0, width: addButton.intrinsicContentSize.width, height: height)
    }
}

/// The level of a problem: its card's left edge coloured, top to bottom, cut by the card's rounding and over its
/// border.
final class InboxLevelEdge: NSView {
    private let color: RGBA

    init(color: RGBA) {
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = InboxMetrics.boxRadius
        // The card's own outline, of which only the first points show here.
        let card = NSRect(x: 0, y: 0, width: bounds.width + radius * 2, height: bounds.height)
        NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).addClip()
        color.nsColor.setFill()
        bounds.fill()
    }

    /// The edge of `severity`, `nil` for a normal one, which has none.
    static func of(_ severity: InboxPlanPoint.Severity?) -> InboxLevelEdge? {
        switch severity {
        case .urgent: InboxLevelEdge(color: Theme.Color.statusError)
        case .high: InboxLevelEdge(color: Theme.Color.statusWaiting)
        case .normal, nil: nil
        }
    }

    /// The colour it shows.
    var shownColor: RGBA { color }
}
