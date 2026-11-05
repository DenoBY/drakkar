import AppKit
import DrakkarCore
import DrakkarState

/// A problem a report found, on a chrome card of its own: what it is and what to do, with the buttons that take it.
///
/// The text is drawn natively, so that a report of many problems is no page for each. A page stands only under an
/// open `Details`, and goes as `Details` closes.
package final class InboxProblemCard: Surface {
    let startButton = ChromeButton("Start agent", style: .secondary)
    let addButton = ChromeButton("Add to Backlog", style: .secondary)
    var onStart: (() -> Void)?
    var onAdd: (() -> Void)?
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    /// `Details` was pressed.
    var onDetails: (() -> Void)?
    private let details: ChromeButton?
    private let dot: StatusDotView?
    private let name: TextLabel
    /// The chips, at the right edge of the title's first line while the title has room beside them.
    private let chips: [InboxRepositoryChip]
    private let texts: [SelectableText]
    private let taken: InboxTakenLine?
    private let refusal: InboxRefusalLine?
    private let divider = Surface(background: Theme.Color.borderDivider)
    private var page: InboxBodyView?

    /// Creates the card of `point`.
    ///
    /// - Parameters:
    ///   - point: The problem.
    ///   - needsProject: The item has no project, so its buttons open a menu.
    ///   - isBeingTaken: Its buttons take no click while that goes on.
    ///   - refusal: Why taking it last did nothing.
    ///   - link: Where the link of its agent leads now, `nil` for none.
    ///   - onEscape: Runs on Esc in its text.
    init(
        point: InboxPlanPoint,
        needsProject: Bool,
        isBeingTaken: Bool,
        refusal: String?,
        link: InboxPlanPoint.Taken.Link?,
        onEscape: @escaping () -> Void
    ) {
        let isUrgent = point.isUrgent && point.taken == nil
        name = TextLabel(
            point.title,
            style: point.taken == nil ? DesignTokens.Text.bodyStrong : DesignTokens.Text.body,
            color: isUrgent
                ? Theme.Color.statusError : (point.taken == nil ? Theme.Color.textPrimary : Theme.Color.textBody)
        ).wraps()
        dot = isUrgent ? StatusDotView(.error, diameter: Metrics.dotLarge) : nil
        chips = ([point.tag].compactMap(\.self) + point.repositories).map(InboxRepositoryChip.init(name:))
        texts = point.taken == nil ? Self.texts(of: point, onEscape: onEscape) : []
        taken = point.taken.map { InboxTakenLine(taken: $0, link: link) }
        self.refusal = refusal.map(InboxRefusalLine.init(reason:))
        details = point.analysis.map { _ in ChromeButton("Details", icon: .chevronRight, style: .plain) }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: InboxMetrics.boxRadius
        )
        [dot, name].compactMap(\.self).forEach(addSubview)
        chips.forEach(addSubview)
        texts.forEach(addSubview)
        if let taken {
            addSubview(taken)
            taken.onUndo = { [weak self] in self?.onUndo?() }
            taken.onGo = { [weak self] in self?.onGo?() }
        } else {
            startButton.trailingIcon = .chevronDown
            if needsProject { addButton.trailingIcon = .chevronDown }
            startButton.isEnabled = !isBeingTaken
            addButton.isEnabled = !isBeingTaken
            startButton.onPress = { [weak self] in self?.onStart?() }
            addButton.onPress = { [weak self] in self?.onAdd?() }
            [startButton, addButton].forEach(addSubview)
        }
        if let details {
            details.iconSize = InboxMetrics.detailsChevron
            details.onPress = { [weak self] in self?.onDetails?() }
            addSubview(details)
        }
        if let line = self.refusal { addSubview(line) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func texts(of point: InboxPlanPoint, onEscape: @escaping () -> Void) -> [SelectableText] {
        var texts: [SelectableText] = []
        func add(_ text: NSAttributedString, font: NSFont) {
            let view = SelectableText(font: font, color: Theme.Color.textBody)
            view.show(text)
            view.linkTextAttributes = [
                .foregroundColor: Theme.Color.syntaxHyperlink.nsColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .cursor: NSCursor.pointingHand,
            ]
            view.onEscape = onEscape
            texts.append(view)
        }
        if let summary = point.summary, !summary.isEmpty {
            let font = DesignTokens.Text.body.nsFont
            add(InboxInlineText.attributed(MarkdownInline.runs(summary), font: font), font: font)
        }
        if let solution = point.solution, !solution.isEmpty {
            let font = DesignTokens.Text.small.nsFont
            let line = NSMutableAttributedString(
                string: "Solution: ",
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
            line.append(InboxInlineText.attributed(MarkdownInline.runs(solution), font: font))
            add(line, font: font)
        }
        return texts
    }

    /// Shows the page of the point's analysis under the buttons, or none.
    func show(detail: InboxBodyView?) {
        page?.removeFromSuperview()
        page = detail
        details?.icon = detail == nil ? .chevronRight : .chevronDown
        details?.setAccessibilityExpanded(detail != nil)
        if detail == nil {
            divider.removeFromSuperview()
        } else {
            addSubview(divider)
        }
        if let detail { addSubview(detail) }
        needsLayout = true
    }

    /// The height of the card at `width`.
    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override package func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
    }

    /// Walks the card from top to bottom, setting the frames if it `places`.
    ///
    /// - Returns: The card's height at `width`.
    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        typealias Dims = InboxMetrics
        let side = Dims.problemSide
        let inner = max(0, width - side * 2)
        var y = Dims.problemTop
        y = arrangeHead(x: side, y: y, width: inner, places: places)
        for (index, text) in texts.enumerated() {
            y += index == 0 ? DesignTokens.Space.s6 : DesignTokens.Space.s2
            let height = text.height(forWidth: inner)
            if places { text.frame = NSRect(x: side, y: y, width: inner, height: height) }
            y += height
        }
        y += taken == nil ? Dims.problemActionsGap : DesignTokens.Space.s2
        y = arrangeActions(x: side, y: y, width: inner, places: places)
        if let refusal {
            y += DesignTokens.Space.s6
            let height = refusal.height(width: inner)
            if places { refusal.frame = NSRect(x: side, y: y, width: inner, height: height) }
            y += height
        }
        if let page {
            y += Dims.problemDetailGap
            if places { divider.frame = NSRect(x: side, y: y, width: inner, height: 1) }
            y += 1 + Dims.problemDetailGap
            if places { page.frame = NSRect(x: side, y: y, width: inner, height: page.contentHeight) }
            y += page.contentHeight
        }
        return y + Dims.problemTop
    }

    /// Arranges the title, with the dot of an urgent problem before it, and the chips.
    ///
    /// The chips stand at the right edge of the title's first line and the title wraps before them; they go on lines
    /// of their own under it when it would keep too little room.
    private func arrangeHead(x: CGFloat, y: CGFloat, width: CGFloat, places: Bool) -> CGFloat {
        typealias Chip = InboxRepositoryChipMetrics
        let room = dot == nil ? 0 : Metrics.dotLarge + DesignTokens.Space.s6
        let goUnder = InboxRepositoryChip.goUnder(chips, textWidth: room + name.fittingWidth, column: width)
        let lineWidth = InboxRepositoryChip.lineWidth(of: chips)
        let column = chips.isEmpty || goUnder ? width : width - lineWidth - DesignTokens.Space.s12
        let shownWidth = min(name.fittingWidth, max(0, column - room))
        let titleHeight = name.fittingHeight(width: shownWidth)
        let firstLine = InboxMetrics.decisionName
        if places {
            name.frame = NSRect(x: x + room, y: y, width: shownWidth, height: titleHeight)
            dot?.frame = NSRect(
                x: x,
                y: y + (firstLine - Metrics.dotLarge) / 2,
                width: Metrics.dotLarge,
                height: Metrics.dotLarge
            )
        }
        let bottom = y + max(titleHeight, firstLine)
        guard goUnder else {
            if places {
                InboxRepositoryChip.placeLine(chips, endingAt: x + width, y: y + (firstLine - Chip.height) / 2)
            }
            return bottom
        }
        let top = bottom + DesignTokens.Space.s2
        let origin = NSPoint(x: x, y: top)
        return top + InboxRepositoryChip.flow(chips, from: origin, width: width, lineHeight: firstLine, places: places)
    }

    /// The buttons, or the line of what became of the point, with `Details` at the right edge of the first line in
    /// either case, so that taking the point does not move it; what doesn't fit beside it wraps.
    private func arrangeActions(x: CGFloat, y: CGFloat, width: CGFloat, places: Bool) -> CGFloat {
        let gap = DesignTokens.Space.s6
        let height = DesignTokens.Size.control
        // The padding of a plain button: its text ends where the card's text does.
        let padding = DesignTokens.Space.s12
        let detailsWidth = details?.intrinsicContentSize.width ?? 0
        let room = details == nil ? width : max(0, width - (detailsWidth - padding) - gap)
        if places {
            details?.frame = NSRect(x: x + width + padding - detailsWidth, y: y, width: detailsWidth, height: height)
        }
        let items: [(view: NSView, width: CGFloat)] =
            taken.map { [($0, min($0.fittingWidth, room))] }
            ?? [startButton, addButton].map { ($0, $0.intrinsicContentSize.width) }
        var used: CGFloat = 0
        var top = y
        for item in items {
            if used > 0, used + gap + item.width > room {
                top += height + gap
                used = 0
            }
            let start = used > 0 ? used + gap : 0
            if places { item.view.frame = NSRect(x: x + start, y: top, width: item.width, height: height) }
            used = start + item.width
        }
        return top + height
    }
}

/// Why taking a point did nothing, at the point itself.
package final class InboxRefusalLine: FlippedView {
    private let icon = IconView(.warning, size: InboxRefusalLine.iconSize, color: Theme.Color.statusWaiting)
    private let text: TextLabel

    private static let iconSize: CGFloat = 12
    private static var textX: CGFloat { iconSize + DesignTokens.Space.s6 }

    init(reason: String) {
        text = TextLabel(reason, style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
        super.init(frame: .zero)
        [icon, text].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(width: CGFloat) -> CGFloat {
        text.fittingHeight(width: width - Self.textX)
    }

    override package func layout() {
        super.layout()
        let side = Self.iconSize
        let first = text.fittingHeight(width: .greatestFiniteMagnitude)
        icon.frame = NSRect(x: 0, y: (first - side) / 2, width: side, height: side)
        text.frame = NSRect(x: Self.textX, y: 0, width: bounds.width - Self.textX, height: bounds.height)
    }
}

/// Inline Markdown as attributed text, in a font and on the colours of a card.
enum InboxInlineText {
    /// Returns `runs` in `font` and `text-body`: bold stands out in `text-primary`, code in mono.
    static func attributed(_ runs: [MarkdownInlineRun], font: NSFont) -> NSAttributedString {
        let fonts = NSFontManager.shared
        let out = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: Theme.Color.textBody.nsColor,
            ]
            if run.isCode {
                attributes[.font] = DesignTokens.Text.monoSmall.nsFont
                attributes[.foregroundColor] = Theme.Color.textTerminal.nsColor
                attributes[.ligature] = 0
            } else {
                var look = font
                if run.isStrong {
                    look = fonts.convert(look, toHaveTrait: .boldFontMask)
                    attributes[.foregroundColor] = Theme.Color.textPrimary.nsColor
                }
                if run.isEmphasis { look = fonts.convert(look, toHaveTrait: .italicFontMask) }
                attributes[.font] = look
            }
            if let link = run.link { attributes[.link] = link }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return out
    }
}
