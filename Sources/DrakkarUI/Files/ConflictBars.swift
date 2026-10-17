import AppKit
import DrakkarCore
import DrakkarState

/// The yellow bar over a file that still holds conflict markers while a merge or rebase is stopped
/// (`Commit.dc.html`, block "Compare HEAD and incoming", variant B): what stopped, the conflicts left in
/// this file and one button that opens the comparison.
final class ConflictFileBar: Surface {
    var onCompare: (() -> Void)?
    private let icon = IconView(.branch, size: FilesMetrics.conflictBarIcon, color: Theme.Color.statusRemote)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let compare = ChromeButton("Compare HEAD | incoming", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        compare.textFont = DesignTokens.Text.small.nsFont
        compare.textColor = Theme.Color.textPrimary
        compare.toolTip = "Show HEAD's and the incoming version side by side; resolve in the file"
        compare.onPress = { [weak self] in self?.onCompare?() }
        [icon, message, compare].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ operation: GitOperation, conflicts: Int) {
        message.stringValue = OperationText.fileBar(operation, conflicts: conflicts)
        message.toolTip = message.stringValue
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        let width = compare.intrinsicContentSize.width
        let right = bounds.width - Dims.barPadding - width
        compare.frame = NSRect(
            x: right,
            y: (height - Dims.bannerButtonHeight) / 2,
            width: width,
            height: Dims.bannerButtonHeight
        )
        let size = Dims.conflictBarIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - size) / 2, width: size, height: size)
        let x = icon.frame.maxX + Dims.barGap
        place(message, x: x, height: height, width: max(0, right - Dims.barGap - x))
    }
}

/// The same bar while the comparison is open: what stopped and the conflicts of this file, `Comparing HEAD
/// and incoming`, ↑ ↓ between the conflicts and Close (Esc) back to the file.
final class ConflictCompareBar: Surface {
    var onMove: ((Int) -> Void)?
    var onClose: (() -> Void)?
    private let icon = IconView(.branch, size: FilesMetrics.conflictBarIcon, color: Theme.Color.statusRemote)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let state = TextLabel(
        "Comparing HEAD and incoming",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private let up = PathButton(path: FilesIcon.arrowUp, iconSize: FilesMetrics.treeIcon)
    private let down = PathButton(path: FilesIcon.arrowDown, iconSize: FilesMetrics.treeIcon)
    private let separator = Surface(background: Theme.Color.borderControl)
    private let close = ChromeButton("Close", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        up.toolTip = "Previous conflict (⇧F7)"
        down.toolTip = "Next conflict (F7)"
        up.onPress = { [weak self] in self?.onMove?(-1) }
        down.onPress = { [weak self] in self?.onMove?(1) }
        close.keyHint = "Esc"
        close.textFont = DesignTokens.Text.small.nsFont
        close.textColor = Theme.Color.textPrimary
        close.toolTip = "Back to the file with its conflict markers"
        close.onPress = { [weak self] in self?.onClose?() }
        [icon, message, state, up, down, separator, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `comparison`, counting its conflicts as its strips number them.
    func show(_ comparison: ConflictComparison) {
        let parts = OperationText.compareBar(comparison.operation, conflicts: comparison.conflicts.count)
        let small = DesignTokens.Text.small.nsFont
        // The ref in mono at the sentence's size, as the bar of the Commit window sets it.
        let mono = DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(parts.lead, small, Theme.Color.textPrimary)
        )
        text.append(GitFormat.text(parts.incoming, mono, Theme.Color.textPrimary))
        text.append(GitFormat.text(parts.tail, small, Theme.Color.textPrimary))
        message.attributedStringValue = text
        message.toolTip = parts.lead + parts.incoming + parts.tail
        let canMove = comparison.conflicts.count > 1
        up.isEnabled = canMove
        down.isEnabled = canMove
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        let control = Dims.bannerButtonHeight
        var right = bounds.width - Dims.barPadding
        let closeWidth = close.intrinsicContentSize.width
        close.frame = NSRect(x: right - closeWidth, y: (height - control) / 2, width: closeWidth, height: control)
        right -= closeWidth + Dims.barGap
        separator.frame = NSRect(
            x: right - 1,
            y: (height - Dims.separatorHeight) / 2,
            width: 1,
            height: Dims.separatorHeight
        )
        right -= 1 + Dims.barGap
        for button in [down, up] {
            button.frame = NSRect(x: right - control, y: (height - control) / 2, width: control, height: control)
            right -= control + DesignTokens.Space.s2
        }
        right -= Dims.barGap - DesignTokens.Space.s2
        let stateWidth = state.fittingWidth
        place(state, x: right - stateWidth, height: height, width: stateWidth)
        right -= stateWidth + Dims.barGap
        let size = Dims.conflictBarIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - size) / 2, width: size, height: size)
        let x = icon.frame.maxX + Dims.barGap
        place(message, x: x, height: height, width: max(0, right - x))
    }
}
