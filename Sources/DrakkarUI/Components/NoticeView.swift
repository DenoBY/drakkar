import AppKit
import DrakkarCore

/// Sizes of the notice, from the "Initialized git" notice of `NoGit.dc.html`
/// (`padding: 10px 8px 10px 14px`, dot 8, × 22).
private enum NoticeMetrics {
    static let oneLineHeight: CGFloat = 42
    static let twoLineHeight: CGFloat = 64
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
    static let secondLineHeight: CGFloat = 18
    /// Room kept for the action link after the detail.
    static let actionRoom: CGFloat = 80
    static let fadeDuration: TimeInterval = 0.4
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

    /// Creates a notice.
    ///
    /// - Parameters:
    ///   - dot: Colour of the dot before the title.
    ///   - title: First line.
    ///   - detail: Second line in muted text.
    ///   - actionTitle: A link after the detail, such as `Commit…`.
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
        self.detail = detail.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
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
        bottomInset: CGFloat = Metrics.statusBarHeight + DesignTokens.Space.s16,
        width: CGFloat = Metrics.noticeWidth,
        lifetime: Duration = Metrics.noticeLifetime
    ) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        let height = detail == nil && action == nil ? NoticeMetrics.oneLineHeight : NoticeMetrics.twoLineHeight
        frame = NSRect(
            x: host.bounds.width - width - DesignTokens.Space.s16,
            y: host.bounds.height - bottomInset - height,
            width: width,
            height: height
        )
        autoresizingMask = [.minXMargin, .minYMargin]
        host.presentNotice(self)
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    /// Removes the notice now.
    package func close() {
        fadeTask?.cancel()
        host?.dismiss(self)
        host = nil
    }

    private func fadeOut() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NoticeMetrics.fadeDuration
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in self?.close() }
        }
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
        var x = left + Dims.textX
        if let detail {
            let width = min(detail.fittingWidth, bounds.width - x - Dims.actionRoom)
            place(detail, x: x, top: Dims.secondLineTop, height: Dims.secondLineHeight, width: width)
            x += width + DesignTokens.Space.s12
        }
        if let action {
            action.frame = NSRect(
                x: x,
                y: Dims.secondLineTop,
                width: action.intrinsicContentSize.width,
                height: Dims.secondLineHeight
            )
        }
    }
}
