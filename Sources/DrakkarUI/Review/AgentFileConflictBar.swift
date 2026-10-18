import AppKit
import DrakkarCore
import DrakkarState

/// The yellow strip over the diff of an agent file that was not carried (`Git.dc.html`, "Агентские файлы
/// идут с merge", section 2): why, and Update project, which brings the base's lines into the copy with
/// conflict markers.
final class AgentFileConflictBar: Surface {
    var onUpdate: (() -> Void)?
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let update = ChromeButton("Update project", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        update.textFont = DesignTokens.Text.small.nsFont
        update.textColor = Theme.Color.textPrimary
        update.onPress = { [weak self] in self?.onUpdate?() }
        [message, update].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows why `conflict` was not carried; `base` names where it goes, `copy` the workspace.
    func show(_ conflict: AgentFileConflict, base: String, copy: String) {
        let sentence = AgentFileWording.notCarried(conflict, base: base)
        let small = DesignTokens.Text.small.nsFont
        // The file in mono at the sentence's size, as the board sets it.
        let mono = DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(sentence.lead, small, Theme.Color.textPrimary)
        )
        text.append(GitFormat.text(sentence.path, mono, Theme.Color.textPrimary))
        text.append(GitFormat.text(sentence.tail, small, Theme.Color.textPrimary))
        message.attributedStringValue = text
        message.toolTip = sentence.text
        update.isHidden = !AgentFileWording.joinsIntoCopy(conflict)
        update.toolTip = "Brings \(base) into \(copy): \(base)’s lines come into this copy with conflict markers"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let height = bounds.height
        var right = bounds.width - Dims.agentConflictBarPadding
        if !update.isHidden {
            let width = update.intrinsicContentSize.width
            let control = FilesMetrics.bannerButtonHeight
            update.frame = NSRect(x: right - width, y: (height - control) / 2, width: width, height: control)
            right -= width + Dims.agentConflictBarGap
        }
        let x = Dims.agentConflictBarPadding
        place(message, x: x, height: height, width: max(0, right - x))
    }
}
