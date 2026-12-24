import AppKit
import DrakkarCore
import DrakkarState

/// `● fix-reattach ▾`: the copy the Changes panel shows, an agent's copy with its fork in place of the dot; a click
/// opens the list of targets.
package final class ReviewTargetChip: Surface {
    package var onPress: (() -> Void)?
    /// Highlighted while its menu is open.
    var isOn = false {
        didSet { background = isOn ? Theme.Color.surfaceSelected : nil }
    }
    private let dot = StatusDotView(diameter: ReviewMetrics.targetDot)
    private let fork = IconView(.worktree, size: ReviewMetrics.forkIcon, color: Theme.Color.textMuted)
    private let label = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    /// The server of a copy there, after its name.
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
    private let chevron = IconView(.chevronDown, size: ReviewMetrics.targetChevron, color: Theme.Color.textMuted)

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        setAccessibilityRole(.popUpButton)
        machineLabel.isHidden = true
        fork.isHidden = true
        [dot, fork, label, machineLabel, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// What the chip shows of the copy; the dot's word and the copy it was made from are in the tooltips.
    struct Look: Equatable {
        var name: String
        var dot: DotStyle
        /// The agent's status in a word: `working`.
        var word: String
        /// `in fix-reattach`: the copy an agent's copy or a child workspace was made from.
        var madeFrom: String?
        var isAgentCopy = false
        var fullName: String?
    }

    func show(_ look: Look, machine: MachineSummary? = nil) {
        machineLabel.isHidden = machine == nil
        if let machine {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
        }
        label.stringValue = look.name
        let namesDifferAtTheEnd = look.isAgentCopy
        label.lineBreakMode = namesDifferAtTheEnd ? .byTruncatingMiddle : .byTruncatingTail
        dot.style = look.dot
        dot.toolTip = look.word
        dot.isHidden = look.isAgentCopy
        fork.isHidden = !look.isAgentCopy
        let fullName = look.fullName ?? look.name
        toolTip = [fullName, look.madeFrom].compactMap(\.self).joined(separator: " ")
        setAccessibilityLabel("Review target: \(fullName), \(look.word)")
        needsLayout = true
    }

    /// Its width with the whole name.
    var fittingWidth: CGFloat {
        chrome + label.fittingWidth
    }

    private var chrome: CGFloat {
        typealias Dims = ReviewMetrics
        let machine = machineLabel.isHidden ? 0 : machineLabel.fittingWidth + DesignTokens.Space.s6
        return Dims.targetChipPadding * 2 + Dims.targetDot + Dims.targetChipGap * 2 + Dims.targetChevron + machine
    }

    override package func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let height = bounds.height
        var x = Dims.targetChipPadding
        dot.frame = NSRect(x: x, y: (height - Dims.targetDot) / 2, width: Dims.targetDot, height: Dims.targetDot)
        // The fork is wider than the dot: both stand in the middle of the same place.
        fork.frame = NSRect(
            x: x + (Dims.targetDot - Dims.forkIcon) / 2,
            y: (height - Dims.forkIcon) / 2,
            width: Dims.forkIcon,
            height: Dims.forkIcon
        )
        x += Dims.targetDot + Dims.targetChipGap
        let machineWidth = machineLabel.isHidden ? 0 : machineLabel.fittingWidth + DesignTokens.Space.s6
        let width = min(label.fittingWidth, max(0, bounds.width - chrome))
        place(label, x: x, height: height, width: width)
        x += width
        if !machineLabel.isHidden {
            let side = MachineLabelView.height
            x += DesignTokens.Space.s6
            let labelWidth = machineWidth - DesignTokens.Space.s6
            machineLabel.frame = NSRect(x: x, y: (height - side) / 2, width: labelWidth, height: side)
            x += labelWidth
        }
        x += Dims.targetChipGap
        chevron.frame = NSRect(
            x: x,
            y: (height - Dims.targetChevron) / 2,
            width: Dims.targetChevron,
            height: Dims.targetChevron
        )
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override package func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}
