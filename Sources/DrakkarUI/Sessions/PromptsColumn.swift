import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The PROMPTS column of the Session screen: your messages in order, the way to move around.
///
/// A click or ↑ ↓ Home End picks a prompt and scrolls the conversation to it, the list keeping the
/// keyboard; Return does the same and gives the keyboard to the conversation.
final class PromptsColumn: Panel {
    var onPick: ((Int) -> Void)?
    /// Return on a prompt.
    var onOpen: ((Int) -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?

    private let title = TextLabel("PROMPTS", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let previous = SessionButton(
        look: .icon,
        glyph: SessionGlyph.chevronUp,
        glyphSize: SessionScreenMetrics.arrowIcon
    )
    private let next = SessionButton(
        look: .icon,
        glyph: SessionGlyph.chevronDown,
        glyphSize: SessionScreenMetrics.arrowIcon
    )
    private let head = Panel(edges: [.bottom])
    private let scroll = ChromeScrollView()
    private let rows = PromptRows()
    private var current: Int?
    /// Set when the current prompt changed; the next layout scrolls its row into view.
    private var revealsCurrent = false

    init() {
        super.init(fill: Theme.Color.surfaceSidebar, edges: [.left])
        previous.toolTip = "Previous prompt"
        next.toolTip = "Next prompt"
        previous.onPress = { [weak self] in self?.onPrevious?() }
        next.onPress = { [weak self] in self?.onNext?() }
        [title, count, previous, next].forEach(head.addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = rows
        rows.onPick = { [weak self] index in self?.onPick?(index) }
        rows.onOpen = { [weak self] index in self?.onOpen?(index) }
        [head, scroll].forEach(addSubview)
    }

    /// Shows the prompts; `matches` are the search hits per prompt, empty while find is closed.
    func show(_ outline: [PromptOutline], current: Int?, matches: [Int]) {
        if count.stringValue != "\(outline.count)" { count.stringValue = "\(outline.count)" }
        if rows.show(outline, current: current, matches: matches) { needsLayout = true }
        if current != self.current {
            self.current = current
            revealsCurrent = true
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = SessionScreenMetrics
        head.frame = NSRect(
            x: SessionLine.width,
            y: 0,
            width: bounds.width - SessionLine.width,
            height: Dims.promptsHead
        )
        let headBounds = head.bounds
        var x = Dims.promptsHeadLeft
        let titleWidth = title.fittingWidth
        head.place(title, x: x, height: headBounds.height - SessionLine.width, width: titleWidth)
        x += titleWidth + Dims.promptsCountGap - SessionStatusMetrics.labelSlack
        head.place(count, x: x, height: headBounds.height - SessionLine.width, width: count.fittingWidth)
        let side = Dims.iconButton
        let top = (headBounds.height - SessionLine.width - side) / 2
        next.frame = NSRect(x: headBounds.width - Dims.promptsHeadRight - side, y: top, width: side, height: side)
        previous.frame = NSRect(x: next.frame.minX - Dims.promptsHeadGap - side, y: top, width: side, height: side)

        scroll.frame = NSRect(
            x: SessionLine.width,
            y: head.frame.maxY,
            width: bounds.width - SessionLine.width,
            height: max(0, bounds.height - head.frame.maxY)
        )
        rows.frame = NSRect(
            x: 0,
            y: 0,
            width: scroll.contentSize.width,
            height: max(rows.contentHeight(width: scroll.contentSize.width), scroll.contentSize.height)
        )
        if revealsCurrent, let rect = rows.rect(of: current) {
            revealsCurrent = false
            rows.scrollToVisible(rect)
        }
    }
}

/// The prompt rows, drawn: number, two lines of text, time and result, match badge.
private final class PromptRows: FlippedView {
    var onPick: ((Int) -> Void)?
    var onOpen: ((Int) -> Void)?
    private var outline: [PromptOutline] = []
    private var current: Int?
    private var matches: [Int] = []
    /// Row frames for ``framesWidth``; measured again only when the prompts or the width change.
    private var frames: [NSRect] = []
    private var framesWidth: CGFloat?
    /// Text heights by prompt for ``textHeightsWidth``: a live session changes only its last
    /// prompts, so the others are not measured again.
    private var textHeights: [String: CGFloat] = [:]
    private var textHeightsWidth: CGFloat?

    /// Takes new content; returns true when the rows must be measured again.
    func show(_ outline: [PromptOutline], current: Int?, matches: [Int]) -> Bool {
        guard outline != self.outline || current != self.current || matches != self.matches else { return false }
        let remeasure = outline != self.outline
        self.outline = outline
        self.current = current
        self.matches = matches
        if remeasure { framesWidth = nil }
        needsDisplay = true
        return remeasure
    }

    private var textAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = SessionScreenMetrics.promptLine
        style.maximumLineHeight = SessionScreenMetrics.promptLine
        style.lineBreakMode = .byWordWrapping
        return [.font: Typography.row, .paragraphStyle: style]
    }

    /// Text of a prompt on at most two lines.
    private func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        let bounds = (oneParagraph(text) as NSString).boundingRect(
            with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: textAttributes
        )
        let lines = min(
            CGFloat(SessionScreenMetrics.promptLines),
            max(1, (bounds.height / SessionScreenMetrics.promptLine).rounded())
        )
        return lines * SessionScreenMetrics.promptLine
    }

    private func oneParagraph(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Measures the rows for `width` if needed and returns their total height; called from layout.
    func contentHeight(width: CGFloat) -> CGFloat {
        if framesWidth != width {
            layoutFrames(width: width)
            framesWidth = width
        }
        return (frames.last?.maxY ?? 0) + SessionScreenMetrics.promptsListPadding
    }

    /// The frame of row `index` as last measured.
    func rect(of index: Int?) -> NSRect? {
        guard let index, frames.indices.contains(index) else { return nil }
        return frames[index]
    }

    /// The number column: 16 points, wider once numbers reach three digits.
    private var numberWidth: CGFloat {
        let widest = ("\(outline.count)" as NSString).size(withAttributes: [.font: DesignTokens.Text.monoSmall.nsFont])
        return max(SessionScreenMetrics.promptNumber, ceil(widest.width))
    }

    private func layoutFrames(width: CGFloat) {
        typealias Dims = SessionScreenMetrics
        var y = Dims.promptsListPadding
        let textWidth =
            width - Dims.promptsListPadding * 2 - Dims.promptPaddingH * 2 - numberWidth - Dims.promptColumnGap
        let known = textHeightsWidth == textWidth ? textHeights : [:]
        var measured: [String: CGFloat] = [:]
        frames = outline.map { prompt in
            let lines = known[prompt.text] ?? measured[prompt.text] ?? textHeight(prompt.text, width: textWidth)
            measured[prompt.text] = lines
            let height = Dims.promptPaddingV * 2 + lines + Dims.promptMetaGap + Dims.promptMeta
            let frame = NSRect(
                x: Dims.promptsListPadding,
                y: y,
                width: width - Dims.promptsListPadding * 2,
                height: height
            )
            y += height + Dims.promptGap
            return frame
        }
        textHeights = measured
        textHeightsWidth = textWidth
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        typealias Dims = SessionScreenMetrics
        // Rows are measured in layout; until then there is nothing to draw.
        guard frames.count == outline.count else { return }
        let calendar = Calendar.current
        for (index, prompt) in outline.enumerated() where frames[index].intersects(dirtyRect) {
            let frame = frames[index]
            let isCurrent = index == current
            if isCurrent {
                Theme.Color.surfaceSelected.nsColor.setFill()
                NSBezierPath(roundedRect: frame, xRadius: DesignTokens.Radius.sm, yRadius: DesignTokens.Radius.sm)
                    .fill()
            }
            let soft = isCurrent ? Theme.Color.textBody : Theme.Color.textMuted
            let mono = DesignTokens.Text.monoSmall.nsFont
            let number = NSAttributedString(
                string: "\(index + 1)",
                attributes: [.font: mono, .foregroundColor: soft.nsColor]
            )
            let numberHeight = number.size().height
            number.draw(
                at: NSPoint(
                    x: frame.minX + Dims.promptPaddingH,
                    y: frame.minY + Dims.promptPaddingV + (Dims.promptLine - numberHeight) / 2
                )
            )
            let textX = frame.minX + Dims.promptPaddingH + numberWidth + Dims.promptColumnGap
            let width = frame.maxX - Dims.promptPaddingH - textX
            let height = textHeight(prompt.text, width: width)
            var attributes = textAttributes
            attributes[.foregroundColor] = (isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor
            (oneParagraph(prompt.text) as NSString).draw(
                with: NSRect(x: textX, y: frame.minY + Dims.promptPaddingV, width: width, height: height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes
            )
            let metaY = frame.minY + Dims.promptPaddingV + height + Dims.promptMetaGap
            let meta = metaText(prompt, color: soft, calendar: calendar)
            let hits = matches.indices.contains(index) ? matches[index] : 0
            let metaHeight = meta.size().height
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            meta.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: meta.length))
            var metaWidth = width
            if hits > 0 {
                let badge = NSAttributedString(
                    string: "\(hits)",
                    attributes: [.font: mono, .foregroundColor: Theme.Color.textPrimary.nsColor]
                )
                let size = badge.size()
                let rect = NSRect(
                    x: frame.maxX - Dims.promptPaddingH - size.width - Dims.badgePadding * 2,
                    y: metaY,
                    width: size.width + Dims.badgePadding * 2,
                    height: Dims.promptMeta
                )
                Theme.Color.searchMatch.nsColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: DesignTokens.Radius.xs, yRadius: DesignTokens.Radius.xs).fill()
                badge.draw(at: NSPoint(x: rect.minX + Dims.badgePadding, y: rect.midY - size.height / 2))
                metaWidth = rect.minX - Dims.promptColumnGap - textX
            }
            meta.draw(
                with: NSRect(
                    x: textX,
                    y: metaY + (Dims.promptMeta - metaHeight) / 2,
                    width: max(0, metaWidth),
                    height: metaHeight
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    /// `14:02 · 1 file · interrupted`, the problem in red.
    private func metaText(_ prompt: PromptOutline, color: RGBA, calendar: Calendar) -> NSMutableAttributedString {
        let mono = DesignTokens.Text.monoSmall.nsFont
        var parts: [(String, RGBA)] = []
        if let date = prompt.date { parts.append((SessionDates.time(date, calendar: calendar), color)) }
        if !prompt.result.isEmpty { parts.append((prompt.result, color)) }
        if let problem = prompt.problem { parts.append((problem, Theme.Color.statusError)) }
        let text = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 {
                text.append(
                    NSAttributedString(string: " · ", attributes: [.font: mono, .foregroundColor: color.nsColor])
                )
            }
            text.append(
                NSAttributedString(string: part.0, attributes: [.font: mono, .foregroundColor: part.1.nsColor])
            )
        }
        return text
    }

    override func resetCursorRects() {
        for frame in frames { addPointingHand(over: frame) }
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let index = frames.firstIndex(where: { $0.contains(point) }) { onPick?(index) }
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .list }

    override func accessibilityLabel() -> String? { "Prompts" }

    /// A ``DrawnRowElement`` a prompt, named by its text on one line; a press picks it as a click does.
    override func accessibilityChildren() -> [Any]? {
        guard frames.count == outline.count else { return [] }
        return outline.indices.map { index in
            DrawnRowElement(
                label: oneParagraph(outline[index].text),
                frame: frames[index],
                parent: self,
                isSelected: index == current
            ) { [weak self] in
                guard let self, outline.indices.contains(index) else { return false }
                window?.makeFirstResponder(self)
                onPick?(index)
                return true
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        if plain, event.specialKey == .carriageReturn || event.specialKey == .enter {
            if let current { onOpen?(current) }
            return
        }
        // The prompts are a flat list: only ↑ ↓ Home End move in it.
        guard let key = event.treeKey, key != .left, key != .right else {
            super.keyDown(with: event)
            return
        }
        let nodes = Array(repeating: TreeNode(depth: 0, isFolder: false, isExpanded: false), count: outline.count)
        if case .move(let target) = TreeNavigation.step(key, from: current, in: nodes) {
            onPick?(target)
        }
    }
}
