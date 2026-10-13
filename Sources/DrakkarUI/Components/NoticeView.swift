import AppKit
import DrakkarCore

/// Sizes of the notice, from the "Initialized git" notice of `NoGit.dc.html`
/// (`padding: 10px 8px 10px 14px`, dot 8, × 22) and the wrapping second line of `AppDialogs.dc.html`
/// (`flex-wrap: wrap; gap: 0 12px`, 18-point lines).
private enum NoticeMetrics {
    static let oneLineHeight: CGFloat = 42
    static let paddingTop: CGFloat = 10
    static let paddingLeft: CGFloat = 14
    static let paddingRight: CGFloat = 8
    static let close: CGFloat = 22
    static let closeIcon: CGFloat = 12
    /// The dot sits on the first line's centre.
    static let firstLineCentre: CGFloat = 21
    /// Text starts after the dot: `padding-left: 16px` on the second line.
    static let textX: CGFloat = 16
    static let titleHeight: CGFloat = 22
    static let titleRight: CGFloat = 20
    static let secondLineTop: CGFloat = 32
    static let lineHeight: CGFloat = 18
    /// Below the last line: a two-line notice is 64 tall.
    static let paddingBottom: CGFloat = 14
    /// A longer detail is cut on its third line.
    static let maxDetailLines = 3
    /// A text field draws its text this far in, so a link on its own line starts here to line up.
    static let labelInset: CGFloat = 2
    static let fadeDuration: TimeInterval = 0.4
    static let moveDuration: TimeInterval = 0.2
}

/// A notice at the bottom right of the window that fades by itself: `● Initialized git in notes`.
package final class NoticeView: Surface {
    private let dot: StatusDotView
    private let title: TextLabel
    private let detail: TextLabel?
    private let action: ChromeButton?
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

    /// Creates a notice.
    ///
    /// - Parameters:
    ///   - dot: Colour of the dot before the title.
    ///   - title: First line.
    ///   - detail: Muted text under the title; wraps onto up to three lines.
    ///   - actionTitle: A link after the detail, such as `Commit…`; on a line of its own when the
    ///     detail leaves no room for it.
    ///   - onAction: Runs when the link is clicked; the notice closes.
    package init(
        dot: DotStyle,
        title: String,
        detail: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.dot = StatusDotView(dot, diameter: Metrics.dotLarge)
        self.title = TextLabel(title, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        self.detail = detail.map(Self.detailLabel)
        if let actionTitle {
            let button = ChromeButton(actionTitle, style: .link)
            button.textFont = DesignTokens.Text.small.nsFont
            action = button
        } else {
            action = nil
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        closeButton.iconSize = NoticeMetrics.closeIcon
        closeButton.toolTip = "Dismiss"
        closeButton.onPress = { [weak self] in self?.close() }
        action?.onPress = { [weak self] in
            self?.close()
            onAction?()
        }
        [self.dot, self.title, self.detail, action, closeButton].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the notice in `window`, above the status bar, and fades it after a while.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - bottomInset: Distance from the window's bottom edge.
    ///   - width: Width of the notice; Review's push and pull request notices are wider.
    ///   - lifetime: How long it stays before it fades; a copy confirmation goes sooner.
    package func show(
        in window: NSWindow,
        bottomInset: CGFloat = Metrics.statusBarHeight + Metrics.noticeInset,
        width: CGFloat = Metrics.noticeWidth,
        lifetime: Duration = Metrics.noticeLifetime
    ) {
        guard let host = OverlayHost.of(window) else { return }
        let height = fittingHeight(width: width)
        present(in: host, top: host.bounds.height - bottomInset - height, width: width, lifetime: lifetime)
        autoresizingMask = [.minXMargin, .minYMargin]
    }

    /// Shows the notice in the top right of `window`, `top` points from its top edge, and fades it
    /// after a while.
    package func show(
        in window: NSWindow,
        top: CGFloat,
        width: CGFloat = Metrics.noticeWidth,
        lifetime: Duration = Metrics.noticeLifetime
    ) {
        guard let host = OverlayHost.of(window) else { return }
        present(in: host, top: top, width: width, lifetime: lifetime)
        autoresizingMask = [.minXMargin, .maxYMargin]
    }

    private func present(in host: OverlayHost, top: CGFloat, width: CGFloat, lifetime: Duration) {
        self.host = host
        frame = NSRect(
            x: host.bounds.width - width - Metrics.noticeInset,
            y: top,
            width: width,
            height: fittingHeight(width: width)
        )
        host.presentNotice(self)
        remaining = lifetime
        startCountdown()
    }

    /// Moves a notice shown with ``show(in:top:width:lifetime:)``, as the stack above it changes.
    package func move(top: CGFloat) {
        guard frame.minY != top else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NoticeMetrics.moveDuration
            animator().setFrameOrigin(NSPoint(x: frame.minX, y: top))
        }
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

    override package func mouseEntered(with event: NSEvent) {
        guard pausesOnHover, let task = fadeTask, host != nil else { return }
        task.cancel()
        fadeTask = nil
        remaining = max(.zero, remaining - (ContinuousClock.now - countdownStart))
        alphaValue = 1
    }

    override package func mouseExited(with event: NSEvent) {
        guard pausesOnHover, fadeTask == nil, host != nil else { return }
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
        dot.frame = NSRect(x: left, y: Dims.firstLineCentre - dotSize / 2, width: dotSize, height: dotSize)
        let titleWidth = closeButton.frame.minX - left - Dims.titleRight
        place(title, x: left + Dims.textX, top: Dims.paddingTop, height: Dims.titleHeight, width: titleWidth)
        let arranged = arrangement(width: bounds.width)
        if let detail, let frame = arranged.detail { detail.frame = frame }
        if let action, let frame = arranged.action { action.frame = frame }
    }

    /// Frames under the title and the height they make.
    private struct Arrangement {
        var detail: NSRect?
        var action: NSRect?
        var height: CGFloat
    }

    /// The board's `flex-wrap` row: the link follows the detail when both fit on one line; otherwise
    /// the detail wraps across the whole width and the link starts the next line, inside the card.
    private func arrangement(width: CGFloat) -> Arrangement {
        typealias Dims = NoticeMetrics
        var result = Arrangement(height: Dims.oneLineHeight)
        guard detail != nil || action != nil else { return result }
        let x = Dims.paddingLeft + Dims.textX
        let room = max(0, width - x - Dims.paddingRight)
        let actionWidth = action.map { min($0.intrinsicContentSize.width, max(0, room - Dims.labelInset)) } ?? 0
        var actionX = x
        var actionTop = Dims.secondLineTop
        var bottom = Dims.secondLineTop + Dims.lineHeight
        if let detail {
            let oneLine = detail.fittingHeight(width: .greatestFiniteMagnitude)
            let slack = (Dims.lineHeight - oneLine) / 2
            let detailWidth = detail.fittingWidth
            let gap = DesignTokens.Space.s12
            if detailWidth + (action == nil ? 0 : gap + actionWidth) <= room {
                result.detail = NSRect(x: x, y: Dims.secondLineTop + slack, width: detailWidth, height: oneLine)
                actionX = x + detailWidth + gap
            } else {
                let height = detail.fittingHeight(width: room)
                result.detail = NSRect(x: x, y: Dims.secondLineTop + slack, width: room, height: height)
                bottom = Dims.secondLineTop + height + slack * 2
                actionTop = bottom
                actionX = x + Dims.labelInset
                if action != nil { bottom += Dims.lineHeight }
            }
        }
        if action != nil {
            result.action = NSRect(x: actionX, y: actionTop, width: actionWidth, height: Dims.lineHeight)
        }
        result.height = bottom + Dims.paddingBottom
        return result
    }

    /// Muted text that wraps with the board's 18-point lines.
    private static func detailLabel(_ text: String) -> TextLabel {
        let style = DesignTokens.Text.small
        let label = TextLabel("", style: style, color: Theme.Color.textMuted).wraps(lines: NoticeMetrics.maxDetailLines)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = max(
            0,
            NoticeMetrics.lineHeight - NSLayoutManager().defaultLineHeight(for: style.nsFont)
        )
        label.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: style.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor, .paragraphStyle: paragraph,
            ]
        )
        return label
    }
}
