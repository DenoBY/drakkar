import AppKit
import DrakkarCore

/// Sizes of the notice: `padding: 10px 8px 10px 14px`, dot 8, × 22, and a wrapping second line
/// (`flex-wrap: wrap; gap: 0 12px`, 18-point lines).
private enum NoticeMetrics {
    static let oneLineHeight = Scale.length(42)
    static let paddingTop = Scale.length(10)
    static let paddingLeft = Scale.length(14)
    static let paddingRight = Scale.length(8)
    static let close: CGFloat = 22
    static let closeIcon: CGFloat = 12
    /// The dot sits on the first line's centre.
    static let firstLineCentre = Scale.length(21)
    /// Text starts after the dot: `padding-left: 16px` on the second line.
    static let textX = Scale.length(16)
    static let titleHeight = Scale.length(22)
    static let titleRight = Scale.length(20)
    static let secondLineTop = Scale.length(32)
    static let lineHeight = Scale.length(18)
    /// Below the last line: a two-line notice is 64 tall.
    static let paddingBottom = Scale.length(14)
    /// A longer detail is cut on its third line.
    static let maxDetailLines = 3
    /// A text field draws its text this far in, so a link on its own line starts here to line up.
    static let labelInset: CGFloat = 2
    static let fadeDuration: TimeInterval = 0.4
}

/// A link of a notice: `Install in terminal`, `Copy command`.
package struct NoticeLink {
    package var title: String
    package var toolTip: String?
    /// Closes the notice before the link runs; a link that opens something beside the notice, such as
    /// Show full output, keeps it, with its other links, for when that closes.
    package var closesNotice: Bool
    /// Runs when the link is clicked.
    package var run: () -> Void

    package init(_ title: String, toolTip: String? = nil, closesNotice: Bool = true, run: @escaping () -> Void) {
        self.title = title
        self.toolTip = toolTip
        self.closesNotice = closesNotice
        self.run = run
    }
}

/// A notice at the bottom right of the window that fades by itself: `● Initialized git in notes`.
package final class NoticeView: Surface {
    /// The status dot or the `✻` before the title.
    private let dot: NSView
    private let title: TextLabel
    private let detail: TextLabel?
    /// A red line under the detail, before the links: what went wrong, such as a file not carried.
    private let alert: TextLabel?
    /// A muted line under the links: `Synced files updated: 2` after a merge.
    private let footnote: TextLabel?
    private let links: [ChromeButton]
    private let closeButton = ChromeButton(icon: .close, style: .toolbar)
    private weak var host: OverlayHost?
    private var fadeTask: Task<Void, Never>?
    /// Time left before the notice fades, and when that countdown started.
    private var remaining: Duration = .zero
    private var countdownStart = ContinuousClock.now
    private var hoverArea: NSTrackingArea?
    /// Holds the countdown while the pointer is over the notice, so it can be read and clicked.
    package var pausesOnHover = false
    /// Runs once when the notice goes, whether by ×, its link, or fading.
    package var onClose: (() -> Void)?
    /// Runs on a click on the notice away from its links and ×, such as showing the project it is about;
    /// the notice stays.
    package var onClick: (() -> Void)?

    /// Creates a notice with at most one link.
    ///
    /// - Parameters:
    ///   - dot: Colour of the dot before the title.
    ///   - title: First line.
    ///   - detail: Muted text under the title; wraps onto up to three lines.
    ///   - actionTitle: A link after the detail, such as `Commit…`; on a line of its own when the
    ///     detail leaves no room for it.
    ///   - onAction: Runs when the link is clicked; the notice closes.
    package convenience init(
        dot: DotStyle,
        title: String,
        detail: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        let link = actionTitle.map { NoticeLink($0) { onAction?() } }
        self.init(dot: dot, title: title, detail: detail, links: link.map { [$0] } ?? [])
    }

    /// Creates a notice with links after the detail, wrapped as a `flex-wrap` row.
    ///
    /// - Parameters:
    ///   - dot: Colour of the dot before the title.
    ///   - title: First line.
    ///   - detail: Muted text under the title; wraps onto up to three lines.
    ///   - links: Links after the detail, in order; each closes the notice unless it says otherwise.
    package convenience init(dot: DotStyle, title: String, detail: String?, links: [NoticeLink]) {
        self.init(mark: .dot(dot), title: title, detail: detail, links: links)
    }

    /// What stands before a notice's title.
    package enum Mark {
        /// A status dot.
        case dot(DotStyle)
        /// A status dot that fades out and in: something runs now.
        case pulsingDot(DotStyle)
        /// An agent's mark, such as claude's `✻`, in its colour: a change the agent made, as flow
        /// notices show.
        case agent(AgentKind)
    }

    /// Creates a notice with `mark` before the title and links after the detail.
    ///
    /// - Parameters:
    ///   - mark: The dot or glyph before the title.
    ///   - title: First line.
    ///   - detail: Muted text under the title; wraps onto up to three lines.
    ///   - links: Links after the detail, in order; each closes the notice unless it says otherwise.
    ///   - alert: Red text on lines of its own between the detail and the links.
    ///   - footnote: Muted text on lines of its own under the links.
    ///   - detailStyle: The detail's text style: `monoSmall` for a command.
    ///   - detailLead: Muted words before the detail, such as `Asks to run · `; the detail after them
    ///     is in the body colour.
    ///   - detailLines: Lines the detail wraps onto at most, three when `nil`.
    package init(
        mark: Mark,
        title: String,
        detail: String?,
        links: [NoticeLink],
        alert: String? = nil,
        footnote: String? = nil,
        detailStyle: TextStyle = DesignTokens.Text.small,
        detailLead: String? = nil,
        detailLines: Int? = nil
    ) {
        switch mark {
        case .dot(let style):
            self.dot = StatusDotView(style, diameter: Metrics.dotLarge)
        case .pulsingDot(let style):
            let dot = StatusDotView(style, diameter: Metrics.dotLarge)
            dot.pulses = true
            self.dot = dot
        case .agent(let agent):
            let glyph = TextLabel(agent.mark, style: DesignTokens.Text.small, color: agent.markColor)
            glyph.alignment = .center
            self.dot = glyph
        }
        self.title = TextLabel(title, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        self.detail = detail.map { text in
            let lines = detailLines ?? NoticeMetrics.maxDetailLines
            guard let detailLead else { return Self.detailLabel(text, style: detailStyle, lines: lines) }
            return Self.detailLabel(
                [
                    DetailRun(text: detailLead, style: DesignTokens.Text.small, color: Theme.Color.textMuted),
                    DetailRun(text: text, style: detailStyle, color: Theme.Color.textBody),
                ],
                lines: lines
            )
        }
        self.alert = alert.map { Self.detailLabel($0, color: Theme.Color.statusError) }
        self.footnote = footnote.map { Self.detailLabel($0) }
        self.links = links.map { link in
            let button = ChromeButton(link.title, style: .link)
            button.textFont = DesignTokens.Text.small.nsFont
            button.toolTip = link.toolTip
            return button
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        closeButton.iconSize = NoticeMetrics.closeIcon
        closeButton.toolTip = "Dismiss"
        closeButton.onPress = { [weak self] in self?.close() }
        for (button, link) in zip(self.links, links) {
            button.onPress = { [weak self] in
                if link.closesNotice { self?.close() }
                link.run()
            }
        }
        ([self.dot, self.title, self.detail, self.alert, self.footnote, closeButton].compactMap(\.self) + self.links)
            .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the notice in `window`, in the bottom-right stack above the status bar, and fades it
    /// after a while.
    ///
    /// Every notice is ``Metrics/noticeWidth`` wide, so the stack keeps one edge.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - lifetime: How long it stays before it fades; a copy confirmation goes sooner.
    package func show(in window: NSWindow, lifetime: Duration = Metrics.noticeLifetime) {
        let width = Metrics.noticeWidth
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        frame = NSRect(x: 0, y: 0, width: width, height: fittingHeight(width: width))
        autoresizingMask = [.minXMargin, .minYMargin]
        host.presentNotice(self)
        remaining = lifetime
        startCountdown()
    }

    /// Removes the notice now.
    package func close() {
        fadeTask?.cancel()
        host?.dismiss(self)
        host = nil
        let onClose = onClose
        self.onClose = nil
        onClose?()
    }

    private func startCountdown() {
        countdownStart = .now
        let delay = remaining
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard pausesOnHover else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override package func mouseDown(with event: NSEvent) {
        guard let onClick else { return super.mouseDown(with: event) }
        onClick()
    }

    override package func mouseEntered(with event: NSEvent) {
        guard pausesOnHover else { return }
        pauseCountdown()
    }

    override package func mouseExited(with event: NSEvent) {
        guard pausesOnHover else { return }
        resumeCountdown()
    }

    /// Keeps the notice up, with the time it has left, until ``resumeCountdown()``.
    ///
    /// - Returns: False when it was not counting down: already held, or closed.
    @discardableResult
    package func pauseCountdown() -> Bool {
        guard let task = fadeTask, host != nil else { return false }
        task.cancel()
        fadeTask = nil
        remaining = max(.zero, remaining - (ContinuousClock.now - countdownStart))
        alphaValue = 1
        return true
    }

    /// Counts down again what was left at ``pauseCountdown()``.
    package func resumeCountdown() {
        guard fadeTask == nil, host != nil else { return }
        startCountdown()
    }

    private func fadeOut() {
        let countdown = fadeTask
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NoticeMetrics.fadeDuration
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // A pointer that came over the fading notice keeps it.
            Task { @MainActor in
                guard let self, let countdown, self.fadeTask == countdown else { return }
                self.close()
            }
        }
    }

    /// The height the notice needs at `width`, with the detail wrapped and the link placed.
    package func fittingHeight(width: CGFloat) -> CGFloat {
        arrangement(width: width).height
    }

    override package func layout() {
        super.layout()
        typealias Dims = NoticeMetrics
        let left = Dims.paddingLeft
        closeButton.frame = NSRect(
            x: bounds.width - Dims.paddingRight - Dims.close,
            y: Dims.paddingTop,
            width: Dims.close,
            height: Dims.close
        )
        let dotSize = Metrics.dotLarge
        if let glyph = dot as? TextLabel {
            // The glyph is wider than the dot's column; it stays centred on the dot's place.
            let size = glyph.intrinsicContentSize
            glyph.frame = NSRect(
                x: left + dotSize / 2 - size.width / 2,
                y: Dims.firstLineCentre - size.height / 2,
                width: size.width,
                height: size.height
            )
        } else {
            dot.frame = NSRect(x: left, y: Dims.firstLineCentre - dotSize / 2, width: dotSize, height: dotSize)
        }
        let titleWidth = closeButton.frame.minX - left - Dims.titleRight
        place(title, x: left + Dims.textX, top: Dims.paddingTop, height: Dims.titleHeight, width: titleWidth)
        let arranged = arrangement(width: bounds.width)
        if let detail, let frame = arranged.detail { detail.frame = frame }
        if let alert, let frame = arranged.alert { alert.frame = frame }
        if let footnote, let frame = arranged.footnote { footnote.frame = frame }
        for (link, frame) in zip(links, arranged.links) { link.frame = frame }
    }

    /// Frames under the title and the height they make.
    private struct Arrangement {
        var detail: NSRect?
        var alert: NSRect?
        var footnote: NSRect?
        var links: [NSRect] = []
        var height: CGFloat
    }

    /// Lays out the `flex-wrap` row of detail and links under the title.
    ///
    /// Each link follows on the line while it fits, else starts the next one. A detail longer than
    /// a line wraps across the whole width and the links start under it, inside the card.
    private func arrangement(width: CGFloat) -> Arrangement {
        typealias Dims = NoticeMetrics
        var result = Arrangement(height: Dims.oneLineHeight)
        guard detail != nil || alert != nil || footnote != nil || !links.isEmpty else { return result }
        let x = Dims.paddingLeft + Dims.textX
        let room = max(0, width - x - Dims.paddingRight)
        let gap = DesignTokens.Space.s12
        // A link that starts a line under the detail lines up with the detail's inset text.
        let lineStart = detail == nil ? x : x + Dims.labelInset
        var lineTop = Dims.secondLineTop
        // Where the current line's last item ends; `nil` while the line is empty.
        var lineEnd: CGFloat?
        if let detail {
            // A detail of several lines, such as a line per project, is as tall as its lines, 18 points apart.
            let breaks = detail.stringValue.count { $0 == "\n" }
            let oneLine = detail.fittingHeight(width: .greatestFiniteMagnitude) - CGFloat(breaks) * Dims.lineHeight
            let slack = (Dims.lineHeight - oneLine) / 2
            let detailWidth = detail.fittingWidth
            if breaks == 0, detailWidth <= room {
                result.detail = NSRect(x: x, y: lineTop + slack, width: detailWidth, height: oneLine)
                lineEnd = x + detailWidth
            } else {
                let height = detail.fittingHeight(width: room)
                result.detail = NSRect(x: x, y: lineTop + slack, width: room, height: height)
                lineTop += height + slack * 2
            }
        }
        if let alert {
            // Its own lines: the next starts under it.
            if lineEnd != nil { lineTop += Dims.lineHeight }
            let height = alert.fittingHeight(width: room)
            let slack = (Dims.lineHeight - alert.fittingHeight(width: .greatestFiniteMagnitude)) / 2
            result.alert = NSRect(x: x, y: lineTop + slack, width: room, height: height)
            lineTop += height + slack * 2
            lineEnd = nil
        }
        for link in links {
            let linkWidth = min(link.intrinsicContentSize.width, max(0, room - Dims.labelInset))
            if let end = lineEnd, end + gap + linkWidth > x + room {
                lineTop += Dims.lineHeight
                lineEnd = nil
            }
            let linkX = lineEnd.map { $0 + gap } ?? lineStart
            result.links.append(NSRect(x: linkX, y: lineTop, width: linkWidth, height: Dims.lineHeight))
            lineEnd = linkX + linkWidth
        }
        var bottom = lineEnd == nil ? lineTop : lineTop + Dims.lineHeight
        if let footnote {
            let height = footnote.fittingHeight(width: room)
            let slack = (Dims.lineHeight - footnote.fittingHeight(width: .greatestFiniteMagnitude)) / 2
            result.footnote = NSRect(x: x, y: bottom + slack, width: room, height: height)
            bottom += height + slack * 2
        }
        result.height = bottom + Dims.paddingBottom
        return result
    }

    /// Whether `title` fits on the title line of a notice `width` wide without being cut.
    package static func titleFits(_ title: String, width: CGFloat = Metrics.noticeWidth) -> Bool {
        let room =
            width - NoticeMetrics.paddingRight - NoticeMetrics.close - NoticeMetrics.paddingLeft
            - NoticeMetrics.titleRight
        let used = (title as NSString).size(withAttributes: [.font: DesignTokens.Text.bodyStrong.nsFont]).width
        // A label's cell draws its text 2 pt in from each side.
        return ceil(used) + 2 * NoticeMetrics.labelInset <= room
    }

    /// Width of one line of the detail in a notice `width` wide.
    package static func detailRoom(width: CGFloat) -> CGFloat {
        max(0, width - NoticeMetrics.paddingLeft - NoticeMetrics.textX - NoticeMetrics.paddingRight - 1)
    }

    /// Width `text` takes on one line of the detail.
    package static func detailTextWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: DesignTokens.Text.small.nsFont]).width)
    }

    /// Muted text, or text in `color`, that wraps with 18-point lines.
    private static func detailLabel(
        _ text: String,
        color: RGBA = Theme.Color.textMuted,
        style: TextStyle = DesignTokens.Text.small,
        lines: Int = NoticeMetrics.maxDetailLines
    ) -> TextLabel {
        detailLabel([DetailRun(text: text, style: style, color: color)], lines: lines)
    }

    /// Text of a detail in its own style and colour.
    private struct DetailRun {
        var text: String
        var style: TextStyle
        var color: RGBA
    }

    /// Runs of text, each in its own style and colour, that wrap with 18-point lines.
    private static func detailLabel(_ runs: [DetailRun], lines: Int) -> TextLabel {
        let first = runs.first?.style ?? DesignTokens.Text.small
        let label = TextLabel("", style: first, color: runs.first?.color ?? Theme.Color.textMuted).wraps(lines: lines)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = max(
            0,
            NoticeMetrics.lineHeight - NSLayoutManager().defaultLineHeight(for: first.nsFont)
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
