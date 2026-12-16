import AppKit
import DrakkarCore

/// Sizes of the offline strip: `min-height: 30px`, `padding: 5px 12px`, `gap: 8px`, a 7-point dot.
private enum OfflineStripMetrics {
    static let minimumHeight: CGFloat = DesignTokens.Size.s30
    static let vertical = Scale.length(5)
    static let horizontal: CGFloat = DesignTokens.Space.s12
    static let gap: CGFloat = DesignTokens.Space.s8
}

/// The strip over the work of a place whose server does not answer: a grey dot, what the screen shows meanwhile and
/// Reconnect.
package final class OfflineStrip: Surface {
    var onReconnect: (() -> Void)?
    private let dot = StatusDotView(.quiet, diameter: Metrics.dotMedium)
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private let reconnect = ChromeButton("Reconnect", style: .link)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        reconnect.onPress = { [weak self] in self?.onReconnect?() }
        [dot, text, reconnect].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `lead`, as the strong first sentence, and `rest` after it.
    func show(lead: String, rest: String) {
        let small = DesignTokens.Text.small
        let strong = TextStyle(
            family: small.family,
            size: small.size,
            lineHeight: small.lineHeight,
            weight: DesignTokens.Text.bodyStrong.weight,
            tracking: small.tracking
        )
        let words = RichText().add(lead, strong.nsFont, Theme.Color.textPrimary)
        if !rest.isEmpty { words.add(" " + rest, small.nsFont, Theme.Color.textBody) }
        text.attributedStringValue = words.value
        needsLayout = true
    }

    /// The sentence the strip shows, for a tooltip or a check.
    package var sentence: String { text.stringValue }

    private var textX: CGFloat { OfflineStripMetrics.horizontal + Metrics.dotMedium + OfflineStripMetrics.gap }

    /// The sentence's room in a strip `width` wide: between the dot and Reconnect.
    private func textWidth(in width: CGFloat) -> CGFloat {
        let link = reconnect.intrinsicContentSize.width
        return max(0, width - textX - OfflineStripMetrics.gap - link - OfflineStripMetrics.horizontal)
    }

    /// Its height at `width`: the sentence wrapped, at least one line's strip.
    func height(forWidth width: CGFloat) -> CGFloat {
        let height = text.fittingHeight(width: textWidth(in: width)) + OfflineStripMetrics.vertical * 2
        return max(OfflineStripMetrics.minimumHeight, ceil(height))
    }

    override package func layout() {
        super.layout()
        let line = DesignTokens.Text.small.lineHeight
        let width = textWidth(in: bounds.width)
        let textHeight = text.fittingHeight(width: width)
        let top = (bounds.height - textHeight) / 2
        dot.frame = NSRect(
            x: OfflineStripMetrics.horizontal,
            y: top + (line - Metrics.dotMedium) / 2,
            width: Metrics.dotMedium,
            height: Metrics.dotMedium
        )
        text.frame = NSRect(x: textX, y: top, width: width, height: textHeight)
        let linkWidth = reconnect.intrinsicContentSize.width
        reconnect.frame = NSRect(
            x: bounds.width - OfflineStripMetrics.horizontal - linkWidth,
            y: (bounds.height - line) / 2,
            width: linkWidth,
            height: line
        )
    }
}
