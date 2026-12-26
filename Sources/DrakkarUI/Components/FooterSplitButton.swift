import AppKit
import DrakkarCore

private enum SplitMetrics {
    /// The `⌄` part.
    static let chevronWidth: CGFloat = DesignTokens.Size.s28
    /// Between a filled button and its `⌄`.
    static let primaryGap: CGFloat = 1
    static let chevronIcon: CGFloat = 10
}

/// `Merge into develop… | ⌄`, `New Claude tab | ⌄`: one control, the main action on the left, its menu on
/// the right; the `⌄` stays lit while the menu is open, so the menu shows where it came from.
package final class FooterSplitButton: Surface {
    package let main = ChromeButton("", style: .plain)
    package let more = ChromeButton(icon: .chevronDown, style: .toolbar)
    private let divider = Surface(background: Theme.Color.borderControl)

    /// Filled with the accent: the action the line waits for.
    package var isPrimary = false {
        didSet { if isPrimary != oldValue { restyle() } }
    }
    package var hasMenu = true {
        didSet { if hasMenu != oldValue { restyle() } }
    }

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        more.iconSize = SplitMetrics.chevronIcon
        more.joinedSide = .leading
        restyle()
        [main, more, divider].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func restyle() {
        border = isPrimary ? nil : Theme.Color.borderControl
        main.style = isPrimary ? .primary : .plain
        main.textColor = isPrimary ? nil : Theme.Color.textPrimary
        main.joinedSide = hasMenu ? .trailing : nil
        more.style = isPrimary ? .primary : .toolbar
        more.isHidden = !hasMenu
        divider.isHidden = isPrimary || !hasMenu
        needsLayout = true
    }

    /// Its width with the main action whole.
    func width(hasMenu: Bool) -> CGFloat {
        main.intrinsicContentSize.width + (hasMenu ? SplitMetrics.chevronWidth + seam : 0)
    }

    override package var fittingSize: NSSize {
        NSSize(width: width(hasMenu: hasMenu), height: Metrics.dialogButtonHeight)
    }

    /// Two filled halves stand a point apart; two outlined ones have a line between them.
    private var seam: CGFloat { isPrimary ? SplitMetrics.primaryGap : 0 }

    override package func layout() {
        super.layout()
        let chevron = hasMenu ? SplitMetrics.chevronWidth : 0
        main.frame = NSRect(
            x: 0,
            y: 0,
            width: bounds.width - chevron - (hasMenu ? seam : 0),
            height: bounds.height
        )
        divider.frame = NSRect(x: bounds.width - chevron, y: 0, width: Metrics.borderWidth, height: bounds.height)
        let part = NSRect(x: bounds.width - chevron, y: 0, width: chevron, height: bounds.height)
        // Inside the border, so the lit fill keeps the control's outline.
        more.frame = isPrimary ? part : part.insetBy(dx: Metrics.borderWidth, dy: Metrics.borderWidth)
    }
}
