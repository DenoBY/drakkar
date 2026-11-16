import AppKit
import DrakkarCore

/// A few paragraphs of help under an ⓘ, shown as a menu is: a click outside it or Esc closes it.
///
/// Each paragraph is small `text-muted`; a name in backticks in it, such as `` `$PORT` ``, shows in mono
/// `text-body`.
package final class InfoPopover: Surface, OverlayMenu {
    private let width: CGFloat
    private let paragraphs: [TextLabel]
    private weak var host: OverlayHost?
    private var onClose: (() -> Void)?

    /// Creates the help; show it with ``show(in:under:inside:onClose:)``.
    ///
    /// - Parameters:
    ///   - title: What VoiceOver reads it as, the ⓘ's name.
    ///   - paragraphs: The paragraphs top to bottom, names in backticks.
    ///   - width: Its width; the height follows the text.
    package init(title: String, paragraphs: [String], width: CGFloat) {
        self.width = width
        self.paragraphs = paragraphs.map { text in
            let label = TextLabel(style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
            label.attributedStringValue = Self.attributed(text)
            return label
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        for label in self.paragraphs { addSubview(label) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }

    /// The paragraphs as shown, names without their backticks.
    package var texts: [String] { paragraphs.map(\.stringValue) }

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
    ///   - onClose: Runs when it closes.
    package func show(
        in window: NSWindow,
        under anchor: NSRect,
        inside bounds: NSRect? = nil,
        onClose: (() -> Void)? = nil
    ) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus(keepingPanels: true)
        self.host = host
        self.onClose = onClose
        let textWidth = width - InfoPopoverMetrics.insets.width * 2
        var y = InfoPopoverMetrics.insets.height
        for (index, label) in paragraphs.enumerated() {
            if index > 0 { y += DesignTokens.Space.s6 }
            let height = label.fittingHeight(width: textWidth)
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
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
    }

    package func close() {
        guard let host else { return }
        self.host = nil
        host.dismiss(self)
        let onClose = onClose
        self.onClose = nil
        onClose?()
    }

    override package var isFlipped: Bool { true }

    override package var acceptsFirstResponder: Bool { true }

    // Esc does not become `cancelOperation` in an app that is not active.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == InfoPopoverMetrics.escape { close() } else { super.keyDown(with: event) }
    }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// Sizes of ``InfoPopover``: `padding: 10px 12px`, paragraphs 6 apart, 4 under its ⓘ as a menu under its control.
private enum InfoPopoverMetrics {
    /// Horizontal inset as `width`, vertical as `height`.
    static let insets = NSSize(width: Scale.length(12), height: Scale.length(10))
    static let anchorGap = Scale.length(4)
    static let escape: UInt16 = 53
}
