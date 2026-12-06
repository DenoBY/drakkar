import AppKit
import DrakkarCore

/// Send of Review's footer: the primary button, and, while several agents can take the notes, a `⌄` beside it that
/// lists them, the footer showing between the two.
package final class SendNotesButton: FlippedView {
    /// Sends the notes to the agent its title names.
    package let main = ChromeButton("", style: .primary)
    /// Opens the menu of the agents the notes can go to.
    package let more = ChromeButton(icon: .chevronDown, style: .primary)

    /// Shows the `⌄`.
    package var isSplit = false {
        didSet {
            more.isHidden = !isSplit
            main.joinedSide = isSplit ? .trailing : nil
            needsLayout = true
        }
    }

    var isEnabled: Bool {
        get { main.isEnabled }
        set {
            main.isEnabled = newValue
            more.isEnabled = newValue
        }
    }

    override package init(frame: NSRect) {
        super.init(frame: frame)
        more.joinedSide = .leading
        more.iconSize = ReviewMetrics.splitChevronIcon
        more.toolTip = "Send to another agent"
        more.setAccessibilityLabel("Send to another agent")
        more.isHidden = true
        addSubview(main)
        addSubview(more)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Its width with the main part `main` wide.
    func width(main: CGFloat) -> CGFloat {
        isSplit ? main + ReviewMetrics.sendSplitGap + ReviewMetrics.splitChevronWidth : main
    }

    override package func layout() {
        super.layout()
        let chevron = isSplit ? ReviewMetrics.splitChevronWidth : 0
        let gap = isSplit ? ReviewMetrics.sendSplitGap : 0
        main.frame = NSRect(x: 0, y: 0, width: bounds.width - chevron - gap, height: bounds.height)
        more.frame = NSRect(x: bounds.width - chevron, y: 0, width: chevron, height: bounds.height)
    }
}
