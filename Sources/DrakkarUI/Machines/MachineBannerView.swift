import AppKit
import DrakkarCore

/// A machine's problem once above the list of its things: a grey dot for an offline machine, a red one for an
/// expired sign-in, the sentence and the link under it.
final class MachineBannerView: Surface {
    var onAction: (() -> Void)?
    private let dot = StatusDotView(.quiet, diameter: Metrics.dotLarge)
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private let link = ChromeButton("", style: .link)
    private(set) var banner: MachineProblem?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.sm
        )
        link.onPress = { [weak self] in self?.onAction?() }
        [dot, text, link].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ banner: MachineProblem, text words: String? = nil) {
        self.banner = banner
        dot.style = banner.kind == .offline ? .quiet : .error
        text.stringValue = words ?? banner.text
        link.title = banner.action
        needsLayout = true
    }

    private var textX: CGFloat { MachineMetrics.bannerPadding.width + Metrics.dotLarge + DesignTokens.Space.s8 }

    /// Its height at `width`: the sentence wrapped, the link's line under it.
    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(0, width - textX - MachineMetrics.bannerPadding.width)
        return MachineMetrics.bannerPadding.height * 2 + text.fittingHeight(width: textWidth)
            + DesignTokens.Text.small.lineHeight
    }

    override func layout() {
        super.layout()
        typealias Dims = MachineMetrics
        let padding = Dims.bannerPadding
        let line = DesignTokens.Text.small.lineHeight
        dot.frame = NSRect(
            x: padding.width,
            y: padding.height + (line - Metrics.dotLarge) / 2,
            width: Metrics.dotLarge,
            height: Metrics.dotLarge
        )
        let width = max(0, bounds.width - textX - padding.width)
        let textHeight = text.fittingHeight(width: width)
        text.frame = NSRect(x: textX, y: padding.height, width: width, height: textHeight)
        let linkWidth = link.intrinsicContentSize.width
        link.frame = NSRect(x: textX, y: padding.height + textHeight, width: min(linkWidth, width), height: line)
    }
}
