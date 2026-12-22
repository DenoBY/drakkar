import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The branch widget: `⎇ main ↑2 ▾`; `⎇ main · merging ▾` while a merge or rebase waits.
///
/// A name too long for ``TitleBarMetrics/branchMaxWidth`` is cut in the middle and heads the tooltip whole.
package final class BranchButton: ChromeButton {
    private let branchIcon = IconView(.branch, size: TitleBarMetrics.branchIcon, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textBody)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// `· dev-1` after the branch and its counts: the machine of the copy shown, its state only in its colour.
    private let machine = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: TitleBarMetrics.chevron, color: Theme.Color.textMuted)

    init() {
        super.init(style: .secondary)
        setAccessibilityIdentifier(TitleBarView.branchIdentifier)
        name.lineBreakMode = .byTruncatingMiddle
        [branchIcon, name, counts, machine, chevron].forEach(addSubview)
    }

    /// Shows the server of the copy after the branch, nothing for this Mac.
    func showMachine(_ summary: MachineSummary?) {
        machine.stringValue = summary.map { "· \($0.name)" } ?? ""
        machine.color =
            switch summary?.health.tone {
            case .offline: Theme.Color.textFaint
            case .attention: Theme.Color.statusWaiting
            case .error: Theme.Color.statusError
            case .normal, nil: Theme.Color.textMuted
            }
        machine.toolTip = summary.map { "\($0.name) · \($0.health.word)" }
        needsLayout = true
    }

    /// Shows the branch and its counts, or in their place what stopped halfway on it.
    ///
    /// `hint` is the tooltip: what stopped and where it is finished, naming the project of a folder of
    /// several it waits in; otherwise the counts in words, or why there are none.
    func show(branch: String, ahead: Int, behind: Int, hint: String?, stop: MainStop?) {
        name.stringValue = branch
        if let stop {
            counts.stringValue = OperationText.branchState(stop.operation)
            counts.color = Theme.Color.statusWaiting
        } else {
            counts.attributedStringValue = Self.counts(ahead: ahead, behind: behind)
        }
        let isCut = otherWidth + name.fittingWidth > TitleBarMetrics.branchMaxWidth
        let lines = [isCut ? branch : nil, hint].compactMap(\.self)
        toolTip = lines.isEmpty ? nil : lines.joined(separator: "\n")
        needsLayout = true
        needsDisplay = true
    }

    /// `↑2 ↓3`, only the counts above zero: commits to push in the added-lines green, commits to pull
    /// in the remote purple, so the two read apart at a glance.
    private static func counts(ahead: Int, behind: Int) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        var parts: [NSAttributedString] = []
        if ahead > 0 { parts.append(GitFormat.text("↑\(ahead)", font, Theme.Color.statusDone)) }
        if behind > 0 { parts.append(GitFormat.text("↓\(behind)", font, Theme.Color.statusRemote)) }
        let text = NSMutableAttributedString()
        for part in parts {
            if text.length > 0 { text.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            text.append(part)
        }
        return text
    }

    var fittingWidth: CGFloat {
        ceil(min(otherWidth + name.fittingWidth, TitleBarMetrics.branchMaxWidth))
    }

    /// The width of all but the name: paddings, icon, counts and chevron.
    private var otherWidth: CGFloat {
        typealias Dims = TitleBarMetrics
        var width =
            DesignTokens.Space.s10 * 2 + Dims.branchIcon + DesignTokens.Space.s8 + DesignTokens.Space.s8 + Dims.chevron
        if !counts.stringValue.isEmpty { width += DesignTokens.Space.s8 + counts.fittingWidth }
        if !machine.stringValue.isEmpty { width += DesignTokens.Space.s6 + machine.fittingWidth }
        return width
    }

    override package func draw(_ dirtyRect: NSRect) {
        // Bare on the title bar; filled only while its menu is open.
        guard isOn else { return }
        let radius = DesignTokens.Radius.sm
        Theme.Color.surfaceSelected.nsColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s10
        let iconSize = TitleBarMetrics.branchIcon
        branchIcon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        x += iconSize + DesignTokens.Space.s8
        let nameWidth = max(0, min(name.fittingWidth, bounds.width - otherWidth))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8
        if !counts.stringValue.isEmpty {
            let width = counts.fittingWidth
            place(counts, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s8
        }
        if !machine.stringValue.isEmpty {
            let width = machine.fittingWidth
            place(machine, x: x - DesignTokens.Space.s2, height: height, width: width)
            x += width + DesignTokens.Space.s6
        }
        let chevronSize = TitleBarMetrics.chevron
        chevron.frame = NSRect(x: x, y: (height - chevronSize) / 2, width: chevronSize, height: chevronSize)
    }
}
