import AppKit
import DrakkarCore

enum ListHeading {
    static let height: CGFloat = DesignTokens.Size.s30
    static let countGap: CGFloat = DesignTokens.Space.s8

    static func draw(_ title: String, count: Int? = nil, x: CGFloat, top: CGFloat) {
        // The letter spacing follows every letter, the last one too, as in CSS.
        let text = NSAttributedString(
            string: title,
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.kern,
            ]
        )
        let size = text.size()
        text.draw(at: NSPoint(x: x, y: top + (height - size.height) / 2))
        guard let count else { return }
        let countText = NSAttributedString(
            string: "\(count)",
            attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        let countX = x + ceil(size.width) + countGap
        countText.draw(at: NSPoint(x: countX, y: top + (height - countText.size().height) / 2))
    }
}

package final class ListHeadingView: FlippedView {
    package let title: String

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func draw(_ dirtyRect: NSRect) {
        ListHeading.draw(title, x: 0, top: 0)
    }
}
