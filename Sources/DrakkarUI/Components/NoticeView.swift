import AppKit
import DrakkarCore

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
        closeButton.iconSize = 12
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
    package func show(in window: NSWindow, bottomInset: CGFloat = Metrics.statusBarHeight + DesignTokens.Space.s16) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        let height: CGFloat = detail == nil && action == nil ? 42 : 64
        frame = NSRect(
            x: host.bounds.width - Metrics.noticeWidth - DesignTokens.Space.s16,
            y: host.bounds.height - bottomInset - height,
            width: Metrics.noticeWidth,
            height: height
        )
        autoresizingMask = [.minXMargin, .minYMargin]
        host.presentNotice(self)
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: Metrics.noticeLifetime)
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
            context.duration = 0.4
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in self?.close() }
        }
    }

    override package func layout() {
        super.layout()
        let left = DesignTokens.Space.s12 + 2
        closeButton.frame = NSRect(x: bounds.width - 8 - 22, y: 10, width: 22, height: 22)
        dot.frame = NSRect(x: left, y: 21 - 4, width: 8, height: 8)
        place(title, x: left + 16, top: 10, height: 22, width: closeButton.frame.minX - left - 20)
        var x = left + 16
        if let detail {
            let width = min(detail.fittingWidth, bounds.width - x - 80)
            place(detail, x: x, top: 32, height: 18, width: width)
            x += width + DesignTokens.Space.s12
        }
        if let action {
            action.frame = NSRect(x: x, y: 32, width: action.intrinsicContentSize.width, height: 18)
        }
    }
}
