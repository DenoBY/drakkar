import AppKit
import DrakkarCore

/// Sizes of the notice: `padding: 10px 8px 10px 14px`, an 8-point mark column, × 22, 18-point lines under the
/// title; a history row is `padding: 8px` with no frame, a pinned one `padding: 6px 8px 7px`.
private enum NoticeMetrics {
    static let paddingTop: CGFloat = DesignTokens.Space.s10
    static let paddingLeft: CGFloat = DesignTokens.Space.s14
    static let paddingRight: CGFloat = DesignTokens.Space.s8
    static let paddingBottom: CGFloat = DesignTokens.Space.s10
    static let rowPaddingVertical: CGFloat = DesignTokens.Space.s8
    static let rowPaddingSide: CGFloat = DesignTokens.Space.s8
    static let pinnedPaddingTop: CGFloat = DesignTokens.Space.s6
    static let pinnedPaddingBottom: CGFloat = DesignTokens.Space.s7
    static let close: CGFloat = 22
    static let closeIcon: CGFloat = 12
    /// The title line of a notice in the stack, as tall as ×.
    static let titleHeight: CGFloat = DesignTokens.Size.s22
    /// The title line of a history row.
    static let rowTitleHeight: CGFloat = DesignTokens.Size.s18
    /// Under the title line: 4 in the stack, 2 on a history row.
    static let bodyGap: CGFloat = DesignTokens.Space.s4
    static let rowBodyGap: CGFloat = DesignTokens.Space.s2
    /// Text starts after the mark's column: `padding-left: 16px` under the title.
    static let textX: CGFloat = DesignTokens.Space.s16
    /// Between the title, its ×N and the time of a history row.
    static let titleGap: CGFloat = DesignTokens.Space.s8
    static let lineHeight: CGFloat = DesignTokens.Size.s18
    /// Between the links of a row.
    static let linkGap: CGFloat = DesignTokens.Space.s12
    /// Between Undo and the time it has left.
    static let timeLeftGap: CGFloat = DesignTokens.Space.s4
    /// `>_`, as wide as a dot with its ring.
    static let terminalIcon: CGFloat = 14
    /// A text field draws its text this far in, so a link on its own line starts here to line up.
    static let labelInset: CGFloat = 2
    static let fadeDuration: TimeInterval = 0.4
}

/// A notice: the mark, the title with its ×N, where it comes from and what it tells, red lines, and a row of
/// links.
///
/// In a window's stack it has a frame and × (`Dismiss`); as a row of the history it has no frame, the time
/// on the right, and a ring round its dot while it is missed.
package final class NoticeView: Surface {
    /// Where the notice is drawn.
    package enum Style: Equatable {
        /// In a window's stack at the bottom right.
        case stack
        /// A row of the history: `time` on the right (`now`, `3m`), a ring round its dot while `isMissed`;
        /// a pinned problem has a red fill and no time.
        case historyRow(time: String?, isMissed: Bool, isPinned: Bool)
    }

    /// Where the notice is drawn; a row whose time or ring changes is drawn anew.
    let style: Style
    package private(set) var face: NoticeFace {
        didSet { showsClickable() }
    }
    private var mark: NoticeMarkView
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    /// The server the notice comes from, after the title.
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let time = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let closeButton = ChromeButton(icon: .close, style: .toolbar)
    private var text: TextLabel?
    /// `+1 more` at the right end of the text's first line.
    private var more: TextLabel?
    /// Red lines under the text, before the links: what went wrong, such as a branch git refused.
    private var alert: TextLabel?
    /// The links, each with the time it has left on a history row, and the notes in place of links.
    private var links: [LinkView] = []
    /// Runs when × is clicked.
    package var onClose: (() -> Void)?
    /// Runs after a link ran, such as to close the history after one that leads somewhere.
    package var onAction: ((NoticeAction) -> Void)?

    /// Creates a notice that shows `face`.
    package init(_ face: NoticeFace, style: Style = .stack) {
        self.style = style
        self.face = face
        mark = NoticeMarkView(face.mark, isMissed: false)
        switch style {
        case .stack:
            super.init(
                background: Theme.Color.surfaceChrome,
                border: Theme.Color.borderControl,
                cornerRadius: DesignTokens.Radius.lg
            )
        case .historyRow(_, _, let isPinned):
            super.init(
                background: isPinned ? Theme.Color.statusErrorFill : nil,
                cornerRadius: DesignTokens.Radius.sm
            )
        }
        closeButton.iconSize = NoticeMetrics.closeIcon
        closeButton.toolTip = "Dismiss"
        closeButton.onPress = { [weak self] in self?.onClose?() }
        [title, count, time, closeButton, machineLabel].forEach(addSubview)
        machineLabel.isHidden = true
        build()
        showsClickable()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `face` instead, when it looks different.
    package func update(_ face: NoticeFace) {
        let changed = face.look != self.face.look
        self.face = face
        guard changed else {
            // Same words, fresh closures: the links run what the newest face says.
            rebindLinks()
            return
        }
        build()
        needsLayout = true
    }

    private var isRow: Bool {
        if case .historyRow = style { true } else { false }
    }

    private func build() {
        mark.removeFromSuperview()
        text?.removeFromSuperview()
        more?.removeFromSuperview()
        alert?.removeFromSuperview()
        for link in links {
            link.view.removeFromSuperview()
            link.timeLeft?.removeFromSuperview()
        }
        var isMissed = false
        if case .historyRow(let shownTime, let missed, let isPinned) = style {
            isMissed = missed
            time.stringValue = isPinned ? "" : shownTime ?? ""
        }
        mark = NoticeMarkView(face.mark, isMissed: isMissed)
        addSubview(mark)
        title.stringValue = face.title
        machineLabel.isHidden = face.machine == nil
        if let machine = face.machine {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
        }
        count.stringValue = face.count > 1 ? "×\(face.count)" : ""
        closeButton.isHidden = isRow
        time.isHidden = !isRow
        text = Self.textLabel(of: face)
        more = face.textMore.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        alert = face.alert.map { Self.wrapping([Run($0, color: Theme.Color.statusError)], lines: 0) }
        links = face.links.map { item in
            switch item {
            case .link(let action, let left):
                let button = ChromeButton(action.title, style: .link)
                button.textFont = DesignTokens.Text.small.nsFont
                button.toolTip = action.toolTip
                let timeLeft = left.map {
                    TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
                }
                return LinkView(view: button, timeLeft: timeLeft, needsWholeTitle: action.needsWholeTitle)
            case .note(let words):
                let note = TextLabel(words, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
                return LinkView(view: note, timeLeft: nil, needsWholeTitle: false)
            }
        }
        rebindLinks()
        ([text, more, alert].compactMap(\.self) + links.flatMap { [$0.view, $0.timeLeft].compactMap(\.self) })
            .forEach(addSubview)
        toolTip = face.toolTip
    }

    private func rebindLinks() {
        let buttons = links.compactMap { $0.view as? ChromeButton }
        for (button, action) in zip(buttons, face.actions) {
            button.onPress = { [weak self] in
                if let runOver = action.runOver, let self {
                    runOver(self)
                } else {
                    action.run()
                }
                self?.onAction?(action)
            }
        }
    }

    // MARK: - Click

    /// The pointing hand over the notice while a click on it does something.
    private func showsClickable() {
        let clickable = face.onClick != nil
        if showsPointingHand != clickable { showsPointingHand = clickable }
    }

    override package func mouseDown(with event: NSEvent) {
        guard let onClick = face.onClick else { return super.mouseDown(with: event) }
        onClick()
    }

    // MARK: - Fading

    /// True while the notice fades out of the stack: clicks go through it.
    package var isLeaving = false

    override package func hitTest(_ point: NSPoint) -> NSView? {
        isLeaving ? nil : super.hitTest(point)
    }

    /// Runs once the notice faded out.
    private var faded: (() -> Void)?

    /// Fades the notice out, then runs `done`: it left the stack.
    package func fadeOut(then done: @escaping () -> Void) {
        faded = done
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NoticeMetrics.fadeDuration
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                let done = self?.faded
                self?.faded = nil
                done?()
            }
        }
    }

    // MARK: - Layout

    /// The height the notice needs at `width`, with the text wrapped and the links placed.
    package func fittingHeight(width: CGFloat) -> CGFloat {
        arrangement(width: width).height
    }

    /// The space round the notice's content.
    private struct Padding {
        var top: CGFloat
        var left: CGFloat
        var right: CGFloat
        var bottom: CGFloat
    }

    private var padding: Padding {
        typealias Dims = NoticeMetrics
        if case .historyRow(_, _, let isPinned) = style {
            return Padding(
                top: isPinned ? Dims.pinnedPaddingTop : Dims.rowPaddingVertical,
                left: Dims.rowPaddingSide,
                right: Dims.rowPaddingSide,
                bottom: isPinned ? Dims.pinnedPaddingBottom : Dims.rowPaddingVertical
            )
        }
        return Padding(
            top: Dims.paddingTop,
            left: Dims.paddingLeft,
            right: Dims.paddingRight,
            bottom: Dims.paddingBottom
        )
    }

    private var titleLineHeight: CGFloat {
        isRow ? NoticeMetrics.rowTitleHeight : NoticeMetrics.titleHeight
    }

    override package func layout() {
        super.layout()
        typealias Dims = NoticeMetrics
        let pad = padding
        let lineHeight = titleLineHeight
        let centre = pad.top + lineHeight / 2
        mark.frame = NSRect(
            x: pad.left + Metrics.dotLarge / 2 - NoticeMarkView.side / 2,
            y: centre - NoticeMarkView.side / 2,
            width: NoticeMarkView.side,
            height: NoticeMarkView.side
        )
        if isRow {
            let width = time.stringValue.isEmpty ? 0 : time.fittingWidth
            place(time, x: bounds.width - pad.right - width, top: pad.top, height: lineHeight, width: width)
        } else {
            closeButton.frame = NSRect(
                x: bounds.width - pad.right - Dims.close,
                y: pad.top,
                width: Dims.close,
                height: Dims.close
            )
        }
        let titleX = pad.left + Dims.textX
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        let labelWidth = machineLabel.isHidden ? 0 : machineLabel.fittingWidth
        let labelRoom = labelWidth == 0 ? 0 : labelWidth + DesignTokens.Space.s6
        let titleWidth = min(title.fittingWidth, titleRoom(width: bounds.width))
        place(title, x: titleX, top: pad.top, height: lineHeight, width: titleWidth)
        var countX = titleX + titleWidth + Dims.titleGap
        if labelWidth > 0 {
            let height = MachineLabelView.height
            machineLabel.frame = NSRect(
                x: titleX + titleWidth + DesignTokens.Space.s6,
                y: pad.top + (lineHeight - height) / 2,
                width: labelWidth,
                height: height
            )
            countX += labelRoom
        }
        place(count, x: countX, top: pad.top, height: lineHeight, width: countWidth)
        let arranged = arrangement(width: bounds.width)
        if let text, let frame = arranged.text { text.frame = frame }
        if let more, let frame = arranged.more { more.frame = frame }
        if let alert, let frame = arranged.alert { alert.frame = frame }
        for (link, frames) in zip(links, arranged.links) {
            link.view.isHidden = frames == nil
            link.timeLeft?.isHidden = frames == nil
            guard let frames else { continue }
            link.view.frame = frames.link
            if let timeLeft = link.timeLeft, let frame = frames.timeLeft { timeLeft.frame = frame }
        }
    }

    /// Where the title line ends at `width`: before × in the stack, before the time on a history row.
    private func titleLineEnd(width: CGFloat) -> CGFloat {
        let right = width - padding.right
        guard isRow else { return right - NoticeMetrics.close - NoticeMetrics.titleGap }
        let time = time.stringValue.isEmpty ? 0 : time.fittingWidth
        return time > 0 ? right - time - NoticeMetrics.titleGap : right
    }

    /// The width the title gets at `width`, after its server's label and ×N have theirs.
    private func titleRoom(width: CGFloat) -> CGFloat {
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        let labelWidth = machineLabel.isHidden ? 0 : machineLabel.fittingWidth
        let labelRoom = labelWidth == 0 ? 0 : labelWidth + DesignTokens.Space.s6
        let titleX = padding.left + NoticeMetrics.textX
        let countRoom = countWidth > 0 ? countWidth + NoticeMetrics.titleGap : 0
        return max(0, titleLineEnd(width: width) - titleX - countRoom - labelRoom)
    }

    /// A link or a note under the title, with the time a history row's link has left.
    private struct LinkView {
        let view: NSView
        let timeLeft: TextLabel?
        /// Left out while the title is cut: see `NoticeAction.needsWholeTitle`.
        let needsWholeTitle: Bool
    }

    /// Frames under the title and the height they make.
    private struct Arrangement {
        var text: NSRect?
        var more: NSRect?
        var alert: NSRect?
        /// `nil` for a link left out: one that needs the whole title while the title is cut.
        var links: [(link: NSRect, timeLeft: NSRect?)?] = []
        var height: CGFloat
    }

    /// Lays out the column under the title: the text, the red lines, then the links on a row of their own that
    /// wraps when they do not fit.
    private func arrangement(width: CGFloat) -> Arrangement {
        typealias Dims = NoticeMetrics
        let pad = padding
        var result = Arrangement(height: pad.top + titleLineHeight + pad.bottom)
        guard text != nil || alert != nil || !links.isEmpty else { return result }
        let x = pad.left + Dims.textX
        let room = max(0, width - x - pad.right)
        var lineTop = pad.top + titleLineHeight + (isRow ? Dims.rowBodyGap : Dims.bodyGap)
        for (label, slot) in [(text, \Arrangement.text), (alert, \Arrangement.alert)] {
            guard let label else { continue }
            // Each line is 18 points; the label's own line is centred in it.
            let breaks = label.stringValue.count { $0 == "\n" }
            let oneLine = label.fittingHeight(width: .greatestFiniteMagnitude) - CGFloat(breaks) * Dims.lineHeight
            let slack = (Dims.lineHeight - oneLine) / 2
            var width = room
            if slot == \Arrangement.text, let more {
                let moreWidth = min(more.fittingWidth, room)
                width = max(0, room - moreWidth - Dims.titleGap)
                result.more = NSRect(x: x + room - moreWidth, y: lineTop + slack, width: moreWidth, height: oneLine)
            }
            let height = label.fittingHeight(width: width)
            result[keyPath: slot] = NSRect(x: x, y: lineTop + slack, width: width, height: height)
            lineTop += height + slack * 2
        }
        // A link starts with the text's inset text, not with its frame.
        let lineStart = x + Dims.labelInset
        var lineEnd: CGFloat?
        let titleIsWhole = title.fittingWidth <= titleRoom(width: width)
        for link in links {
            if link.needsWholeTitle, !titleIsWhole {
                result.links.append(nil)
                continue
            }
            let linkWidth = min(Self.width(of: link.view), max(0, room - Dims.labelInset))
            let leftWidth = link.timeLeft.map { $0.fittingWidth + Dims.timeLeftGap } ?? 0
            if let end = lineEnd, end + Dims.linkGap + linkWidth + leftWidth > x + room {
                lineTop += Dims.lineHeight
                lineEnd = nil
            }
            let linkX = lineEnd.map { $0 + Dims.linkGap } ?? lineStart
            var linkFrame = NSRect(x: linkX, y: lineTop, width: linkWidth, height: Dims.lineHeight)
            // A note's text sits on the links' baseline, as the text above sits in its line.
            if let note = link.view as? TextLabel {
                let height = note.fittingSize.height
                linkFrame = NSRect(
                    x: linkX,
                    y: lineTop + (Dims.lineHeight - height) / 2,
                    width: linkWidth,
                    height: height
                )
            }
            var leftFrame: NSRect?
            if let timeLeft = link.timeLeft {
                let size = timeLeft.fittingSize
                leftFrame = NSRect(
                    x: linkFrame.maxX + Dims.timeLeftGap,
                    y: lineTop + (Dims.lineHeight - size.height) / 2,
                    width: timeLeft.fittingWidth,
                    height: size.height
                )
            }
            result.links.append((linkFrame, leftFrame))
            lineEnd = (leftFrame ?? linkFrame).maxX
        }
        let bottom = lineEnd == nil ? lineTop : lineTop + Dims.lineHeight
        result.height = bottom + pad.bottom
        return result
    }

    private static func width(of view: NSView) -> CGFloat {
        if let label = view as? TextLabel { return label.fittingWidth }
        return view.intrinsicContentSize.width
    }

    // MARK: - Measures

    /// Whether `title` fits on the title line of a notice `width` wide without being cut.
    package static func titleFits(_ title: String, width: CGFloat = Metrics.noticeWidth) -> Bool {
        let room =
            width - NoticeMetrics.paddingRight - NoticeMetrics.close - NoticeMetrics.titleGap
            - NoticeMetrics.paddingLeft - NoticeMetrics.textX
        let used = (title as NSString).size(withAttributes: [.font: DesignTokens.Text.bodyStrong.nsFont]).width
        // A label's cell draws its text 2 pt in from each side.
        return ceil(used) + 2 * NoticeMetrics.labelInset <= room
    }

    /// Width of one line of the text in a notice `width` wide.
    package static func detailRoom(width: CGFloat) -> CGFloat {
        max(0, width - NoticeMetrics.paddingLeft - NoticeMetrics.textX - NoticeMetrics.paddingRight - 1)
    }

    /// Width `text` takes on one line of the text.
    package static func detailTextWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: DesignTokens.Text.small.nsFont]).width)
    }

    // MARK: - Text

    /// `project · tab · code text`: the place in the body colour, a command it names in the monospaced font, the
    /// text muted, or a command in the monospaced font.
    private static func textLabel(of face: NoticeFace) -> TextLabel? {
        let place = [face.project, face.tab].compactMap(\.self).filter { !$0.isEmpty }
        let code = face.code.flatMap { $0.isEmpty ? nil : $0 }
        let told = face.text.flatMap { $0.isEmpty ? nil : $0 }
        guard !place.isEmpty || code != nil || told != nil else { return nil }
        var runs: [Run] = []
        if !place.isEmpty {
            runs.append(Run(place.joined(separator: " · "), color: Theme.Color.textBody))
            if code != nil || told != nil { runs.append(Run(" · ")) }
        }
        if let code {
            runs.append(Run(code, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody))
            if told != nil { runs.append(Run(" ")) }
        }
        if let told {
            runs.append(
                face.textIsCode
                    ? Run(told, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody) : Run(told)
            )
        }
        return wrapping(runs, lines: face.textLines)
    }

    /// Text of the body in its own style and colour.
    private struct Run {
        var text: String
        var style: TextStyle
        var color: RGBA

        init(_ text: String, style: TextStyle = DesignTokens.Text.small, color: RGBA = Theme.Color.textMuted) {
            self.text = text
            self.style = style
            self.color = color
        }
    }

    /// Runs of text, each in its own style and colour, that wrap with 18-point lines; `lines` 0 never cuts.
    private static func wrapping(_ runs: [Run], lines: Int) -> TextLabel {
        let first = runs.first?.style ?? DesignTokens.Text.small
        let label = TextLabel("", style: first, color: runs.first?.color ?? Theme.Color.textMuted).wraps(lines: lines)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = max(
            0,
            NoticeMetrics.lineHeight - NSLayoutManager().defaultLineHeight(for: DesignTokens.Text.small.nsFont)
        )
        let text = NSMutableAttributedString()
        for run in runs {
            text.append(
                NSAttributedString(
                    string: run.text,
                    attributes: [
                        .font: run.style.nsFont, .foregroundColor: run.color.nsColor, .paragraphStyle: paragraph,
                    ]
                )
            )
        }
        label.attributedStringValue = text
        return label
    }
}

/// The mark before a notice's title, with the ring of a missed history row in the mark's colour, as on tabs.
private final class NoticeMarkView: NSView {
    /// The view is this wide and tall, so a dot's ring fits inside it.
    static let side: CGFloat = Metrics.dotLarge + 2 * (Metrics.unseenRingGap + Metrics.unseenRingWidth)

    init(_ mark: NoticeMark, isMissed: Bool) {
        let content: NSView
        switch mark {
        case .dot(let style), .pulsingDot(let style):
            let dot = StatusDotView(style, diameter: Metrics.dotLarge)
            if case .pulsingDot = mark { dot.pulses = true }
            if isMissed { dot.unseenRing = style }
            content = dot
        case .agent(let agent):
            let glyph = TextLabel(mark: agent, style: DesignTokens.Text.heading)
            glyph.alignment = .center
            content = glyph
        case .terminal:
            content = IconView(.terminal, size: NoticeMetrics.terminalIcon, color: Theme.Color.textMuted)
        }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        addSubview(content)
        let size = content is TextLabel ? content.fittingSize : content.intrinsicContentSize
        // A dot draws its ring itself, so it gets the whole view; a glyph keeps its own size, centred.
        let centred = NSRect(
            x: (Self.side - size.width) / 2,
            y: (Self.side - size.height) / 2,
            width: size.width,
            height: size.height
        )
        let frame = content is StatusDotView ? bounds : centred
        content.frame = frame.integral
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
