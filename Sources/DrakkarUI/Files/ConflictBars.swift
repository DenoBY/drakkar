import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The yellow bar over a file that still holds conflict markers while a merge or rebase is stopped:
/// what stopped, the conflicts left in this file and Merge…, which resolves it beside both versions.
final class ConflictFileBar: Surface {
    var onMerge: (() -> Void)?
    private let icon = IconView(.branch, size: FilesMetrics.conflictBarIcon, color: Theme.Color.statusRemote)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let merge = ChromeButton("Merge…", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        merge.textFont = DesignTokens.Text.small.nsFont
        merge.textColor = Theme.Color.textPrimary
        merge.onPress = { [weak self] in self?.onMerge?() }
        [icon, message, merge].forEach(addSubview)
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
        let width = merge.intrinsicContentSize.width
        let right = bounds.width - Dims.barPadding - width
        merge.frame = NSRect(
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
