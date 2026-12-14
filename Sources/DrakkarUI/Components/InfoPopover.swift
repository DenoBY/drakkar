import AppKit
import DrakkarCore

/// A few paragraphs of help under an ⓘ, its text to select and copy.
///
/// Shown for the pointer (``InfoPopoverTrigger``) it lets clicks around it through and leaves the keyboard where it
/// is; kept, it is shown as a menu is: a click outside it closes it. Esc closes it either way. Each paragraph is small
/// `text-muted`; a name in backticks in it, such as `` `$PORT` ``, shows in mono `text-body`.
package final class InfoPopover: Surface, OverlayMenu {
    private let width: CGFloat
    private let paragraphs: [SelectableText]
    private weak var host: OverlayHost?
    private var onClose: (() -> Void)?
    /// Closes it on Esc while it is over every other layer, whatever has the keyboard.
    private var escapeMonitor: Any?
    /// Hears the pointer come onto it (true) and leave it (false).
    package var onHover: ((Bool) -> Void)?
    /// Runs on a press in it, such as to select its text.
    package var onPress: (() -> Void)?
    /// True while it outlasts the pointer: a click outside it closes it.
    package private(set) var isKept = false

    /// Creates the help; show it with ``show(in:under:inside:kept:onClose:)``.
    ///
    /// - Parameters:
    ///   - title: What VoiceOver reads it as, the ⓘ's name.
    ///   - paragraphs: The paragraphs top to bottom, names in backticks.
    ///   - width: Its width; the height follows the text.
    package init(title: String, paragraphs: [String], width: CGFloat) {
        self.width = width
        self.paragraphs = paragraphs.map { text in
            let label = SelectableText(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textMuted)
            label.show(Self.attributed(text))
            return label
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        for label in self.paragraphs {
            label.onEscape = { [weak self] in self?.close() }
            label.onFocus = { [weak self] in self?.onPress?() }
            addSubview(label)
        }
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    /// The paragraphs as shown, names without their backticks.
    package var texts: [String] { paragraphs.map(\.string) }

    /// The paragraphs' views, top to bottom.
    var paragraphViews: [SelectableText] { paragraphs }

    /// `text` in small `text-muted`, each name in backticks in mono `text-body`.
    static func attributed(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, part) in text.split(separator: "`", omittingEmptySubsequences: false).enumerated() {
            let isName = index % 2 == 1
            result.append(
                NSAttributedString(
                    string: String(part),
                    attributes: [
                        .font: isName ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont,
                        .foregroundColor: (isName ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
                    ]
                )
            )
        }
        return result
    }

    /// Shows the help under `anchor`, its left edge a little left of it, kept inside `bounds` and the window.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The ⓘ, in window coordinates.
    ///   - bounds: What it stays inside, such as the card of the ⓘ, in window coordinates; `nil` for the window.
    ///   - kept: Shown as a menu, with the keyboard; without it, clicks around it go through and the keyboard stays.
    ///   - onClose: Runs when it closes.
    package func show(
        in window: NSWindow,
        under anchor: NSRect,
        inside bounds: NSRect? = nil,
        kept: Bool = true,
        onClose: (() -> Void)? = nil
    ) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus(keepingPanels: true)
        self.host = host
        self.onClose = onClose
        isKept = kept
        let textWidth = width - InfoPopoverMetrics.insets.width * 2
        var y = InfoPopoverMetrics.insets.height
        for (index, label) in paragraphs.enumerated() {
            if index > 0 { y += DesignTokens.Space.s6 }
            let height = label.height(forWidth: textWidth)
            label.frame = NSRect(x: InfoPopoverMetrics.insets.width, y: y, width: textWidth, height: height)
            y += height
        }
        let height = y + InfoPopoverMetrics.insets.height
        let rect = host.convert(anchor, from: nil)
        let margin = DesignTokens.Space.s8
        let room = bounds.map { host.convert($0, from: nil).intersection(host.bounds) } ?? host.bounds
        let x = max(room.minX + margin, min(rect.minX - margin, room.maxX - width - margin))
        var top = rect.maxY + InfoPopoverMetrics.anchorGap
        if top + height > host.bounds.height - margin {
            top = max(margin, rect.minY - InfoPopoverMetrics.anchorGap - height)
        }
        frame = NSRect(x: x, y: top, width: width, height: height)
        host.present(
            self,
            scrim: false,
            dismissOnOutsideClick: { [weak self] in self?.close() },
            focus: kept ? self : nil,
            catchesClicks: kept
        )
        watchEscape()
    }

    /// Keeps it shown after the pointer leaves: a click outside it now closes it.
    package func keep() {
        guard let host, !isKept else { return }
        isKept = true
        host.catchClicks(outside: self) { [weak self] in self?.close() }
    }

    package func close() {
        guard let host else { return }
        self.host = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        host.dismiss(self)
        let onClose = onClose
        self.onClose = nil
        onClose?()
    }

    /// Closes it on Esc in its window while it is the topmost layer: Esc must not reach the sheet under it.
    private func watchEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == InfoPopoverMetrics.escape, let host, event.window === host.window,
                host.topmost === self
            else { return event }
            close()
            return nil
        }
    }

    override package var isFlipped: Bool { true }

    override package var acceptsFirstResponder: Bool { true }

    override package func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override package func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }

    // The arrow over its padding, not the cursor of what lies under it.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    // Esc does not become `cancelOperation` in an app that is not active.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == InfoPopoverMetrics.escape { close() } else { super.keyDown(with: event) }
    }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// Sizes and times of ``InfoPopover``: `padding: 10px 12px`, paragraphs 6 apart, 4 under its ⓘ as a menu under its
/// control.
enum InfoPopoverMetrics {
    /// Horizontal inset as `width`, vertical as `height`.
    static let insets = NSSize(width: DesignTokens.Space.s12, height: DesignTokens.Space.s10)
    static let anchorGap: CGFloat = DesignTokens.Space.s4
    static let escape: UInt16 = 53
    /// How long the pointer rests on the ⓘ before its help opens.
    static let openDelay = Duration.milliseconds(300)
    /// How long the pointer may be off both the ⓘ and its help before it closes: enough to cross the gap between them.
    static let closeDelay = Duration.milliseconds(200)
}
