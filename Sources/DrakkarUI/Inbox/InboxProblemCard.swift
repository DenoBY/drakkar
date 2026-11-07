import AppKit
import DrakkarCore
import DrakkarState

/// A problem a report found, on a card of its own: its title and tag, what is wrong, `Fix:` and what to do, then
/// `› Details` and the quiet `Start agent ▾ · Add to Backlog`, or what became of it.
///
/// An urgent or high problem has its level's colour down the card's left edge. The text is drawn natively, so that
/// a report of many problems is no page for each: a page stands only under an open `Details`, and goes as it closes.
package final class InboxProblemCard: Surface {
    var onStart: (() -> Void)?
    var onAdd: (() -> Void)?
    var onUndo: (() -> Void)?
    var onGo: (() -> Void)?
    /// `Details` was pressed.
    var onDetails: (() -> Void)?
    /// `Start agent ▾ · Add to Backlog`, `nil` once the point is taken.
    let actions: InboxQuietActions?
    private let details: ChromeButton?
    private let edge: InboxLevelEdge?
    private let name: TextLabel
    /// The tag, the repositories and the suggested project, after the title's last word.
    private let chips: [InboxChip]
    private let summary: SelectableText?
    private let solution: SelectableText?
    private let taken: InboxTakenLine?
    private let refusal: InboxRefusalLine?
    private let divider = Surface(background: Theme.Color.borderDivider)
    private var page: InboxBodyView?

    /// Creates the card of `point`.
    ///
    /// - Parameters:
    ///   - point: The problem.
    ///   - needsProject: The item has no project, so `Add to Backlog` opens a menu.
    ///   - isBeingTaken: Its actions take no click while that goes on.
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
        name = TextLabel(point.title, style: DesignTokens.Text.heading, color: Theme.Color.textPrimary).wraps()
        InboxLines.set(name, style: DesignTokens.Text.heading)
        edge = InboxLevelEdge.of(point.severity)
        chips = Self.chips(of: point)
        summary = point.summary.flatMap { Self.summaryText($0, onEscape: onEscape) }
        solution = point.solution.flatMap { Self.solutionText($0, onEscape: onEscape) }
        taken = point.taken.map { InboxTakenLine(taken: $0, link: link) }
        actions =
            point.taken == nil ? InboxQuietActions(addOpensMenu: needsProject, isEnabled: !isBeingTaken) : nil
        self.refusal = refusal.map(InboxRefusalLine.init(reason:))
        details = point.analysis.map { _ in InboxDetailsButton.make() }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderDivider,
            cornerRadius: InboxMetrics.boxRadius
        )
        addSubview(name)
        chips.forEach(addSubview)
        [summary, solution].compactMap(\.self).forEach(addSubview)
        if let taken {
            addSubview(taken)
            taken.onUndo = { [weak self] in self?.onUndo?() }
            taken.onGo = { [weak self] in self?.onGo?() }
        }
        if let actions {
            actions.startButton.onPress = { [weak self] in self?.onStart?() }
            actions.addButton.onPress = { [weak self] in self?.onAdd?() }
            addSubview(actions)
        }
        if let details {
            details.onPress = { [weak self] in self?.onDetails?() }
            addSubview(details)
        }
        if let line = self.refusal { addSubview(line) }
        // Over the border, which it covers at the left.
        if let edge { addSubview(edge) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `Start agent`, `nil` once the point is taken.
    var startButton: ChromeButton? { actions?.startButton }
    /// `Add to Backlog`, `nil` once the point is taken.
    var addButton: ChromeButton? { actions?.addButton }
    /// The colour down its left edge, `nil` for a normal problem.
    package var edgeColor: RGBA? { edge?.shownColor }

    private static func chips(of point: InboxPlanPoint) -> [InboxChip] {
        var chips = point.tag.map { [InboxChip(.tag($0))] } ?? []
        chips += point.repositories.map { InboxChip(.repository($0)) }
        if let suggested = point.suggestedProject { chips.append(InboxChip(.suggested(suggested))) }
        return chips
    }

    private static func text(_ attributed: NSAttributedString, font: NSFont, onEscape: @escaping () -> Void)
        -> SelectableText
    {
        let view = SelectableText(font: font, color: Theme.Color.textBody)
        view.show(attributed)
        view.linkTextAttributes = [
            .foregroundColor: Theme.Color.syntaxHyperlink.nsColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        view.onEscape = onEscape
        return view
    }

    private static func summaryText(_ summary: String, onEscape: @escaping () -> Void) -> SelectableText? {
        guard !summary.isEmpty else { return nil }
        let style = DesignTokens.Text.body
        let font = style.nsFont
        return text(
            InboxLines.set(
                InboxInlineText.attributed(MarkdownInline.runs(summary), font: font),
                height: style.lineHeight,
                font: font
            ),
            font: font,
            onEscape: onEscape
        )
    }

    /// `Fix:` and what to do, the lines after the first under the first letter of what to do.
    private static func solutionText(_ solution: String, onEscape: @escaping () -> Void) -> SelectableText? {
        guard !solution.isEmpty else { return nil }
        let font = DesignTokens.Text.body.nsFont
        let label = InboxProblemCardMetrics.fixLabel
        let labelFont = DesignTokens.Text.small.nsFont
        let indent = ceil((label as NSString).size(withAttributes: [.font: labelFont]).width) + DesignTokens.Space.s4
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        paragraph.headIndent = indent
        let line = NSMutableAttributedString(
            string: label + "\t",
            attributes: [.font: labelFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        line.append(InboxInlineText.attributed(MarkdownInline.runs(solution), font: font))
        line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
        return text(
            InboxLines.set(line, height: DesignTokens.Text.body.lineHeight, font: font),
            font: font,
            onEscape: onEscape
        )
    }

    /// Shows the page of the point's analysis under the actions, or none.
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
        if let edge { addSubview(edge, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }

    // MARK: - Pointer

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.options.contains(.mouseEnteredAndExited) }
            .forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
    }

    override package func mouseEntered(with event: NSEvent) {
        actions?.isLit = true
    }

    override package func mouseExited(with event: NSEvent) {
        actions?.isLit = false
    }

    // MARK: - Layout

    /// The height of the card at `width`.
    func height(width: CGFloat) -> CGFloat {
        arrange(width: width, places: false)
    }

    override package func layout() {
        super.layout()
        _ = arrange(width: bounds.width, places: true)
        edge?.frame = NSRect(x: 0, y: 0, width: InboxPartMetrics.edgeWidth, height: bounds.height)
    }

    /// Walks the card from top to bottom, setting the frames if it `places`.
    ///
    /// - Returns: The card's height at `width`.
    private func arrange(width: CGFloat, places: Bool) -> CGFloat {
        typealias Dims = InboxProblemCardMetrics
        let side = Dims.padding
        // The labels' and texts' own inset stands in the padding: their letters start 16 in.
        let x = side - InboxPartMetrics.labelInset
        let inner = max(0, width - x * 2)
        var y = side
        y += InboxTitleFlow.arrange(name, chips: chips, at: NSPoint(x: x, y: y), width: inner, places: places)
        for text in [summary, solution].compactMap(\.self) {
            y += Dims.textGap
            let height = text.height(forWidth: inner)
            if places { text.frame = NSRect(x: x, y: y, width: inner, height: height) }
            y += height
        }
        y += Dims.actionsGap
        y = arrangeActions(x: side, y: y, width: max(0, width - side * 2), places: places)
        if let refusal {
            y += DesignTokens.Space.s6
            let height = refusal.height(width: inner)
            if places { refusal.frame = NSRect(x: side, y: y, width: inner, height: height) }
            y += height
        }
        if let page {
            y += Dims.detailGap
            if places { divider.frame = NSRect(x: side, y: y, width: width - side * 2, height: 1) }
            y += 1 + Dims.detailGap
            if places { page.frame = NSRect(x: x, y: y, width: inner, height: page.contentHeight) }
            y += page.contentHeight
        }
        return y + side
    }

    /// `› Details` at the left, the actions or what became of the point at the right; what doesn't fit beside
    /// `Details` goes under it.
    private func arrangeActions(x: CGFloat, y: CGFloat, width: CGFloat, places: Bool) -> CGFloat {
        let height = InboxPartMetrics.actionsHeight
        let detailsWidth = details?.intrinsicContentSize.width ?? 0
        if places { details?.frame = NSRect(x: x, y: y, width: detailsWidth, height: height) }
        let gap = DesignTokens.Space.s16
        let room = details == nil ? width : max(0, width - detailsWidth - gap)
        let right: NSView? = actions ?? taken
        let rightWidth = min(actions?.fittingWidth ?? taken?.fittingWidth ?? 0, width)
        guard let right else { return y + height }
        let top = rightWidth <= room ? y : y + height + DesignTokens.Space.s6
        if places { right.frame = NSRect(x: x + width - rightWidth, y: top, width: rightWidth, height: height) }
        return top + height
    }
}

enum InboxProblemCardMetrics {
    static let padding = DesignTokens.Space.s16
    /// Title to what is wrong, and that to `Fix:`.
    static let textGap = DesignTokens.Space.s6
    static let actionsGap = DesignTokens.Space.s12
    /// Above and below the line over an open `Details`.
    static let detailGap = DesignTokens.Space.s12
    static let fixLabel = "Fix:"
}

/// `› Details`: a muted chevron and word that turn body-coloured under the pointer, the chevron down while open.
enum InboxDetailsButton {
    static func make(title: String = "Details") -> ChromeButton {
        let button = ChromeButton(title, icon: .chevronRight, style: .plain)
        button.textFont = DesignTokens.Text.small.nsFont
        button.textColor = Theme.Color.textMuted
        button.hoverTextColor = Theme.Color.textBody
        button.leadingPadding = 0
        button.iconSize = InboxMetrics.detailsChevron
        button.iconTitleGap = DesignTokens.Space.s4
        button.setAccessibilityExpanded(false)
        return button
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
    /// Code in a line of text: mono at the size of `small`, in `text-primary`.
    static var codeFont: NSFont {
        DesignTokens.Text.monoSmall.nsFont.withSize(DesignTokens.Text.small.nsFont.pointSize)
    }

    /// Returns `runs` in `font` and `color`: bold stands out in `text-primary`, code in ``codeFont``.
    static func attributed(
        _ runs: [MarkdownInlineRun],
        font: NSFont,
        color: RGBA = Theme.Color.textBody
    ) -> NSAttributedString {
        let fonts = NSFontManager.shared
        let out = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color.nsColor,
            ]
            if run.isCode {
                attributes[.font] = codeFont
                attributes[.foregroundColor] = Theme.Color.textPrimary.nsColor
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
