import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The bottom of the Ask panel: the live chip of the code selected now, the field for the question and its key
/// hint line, with who answers at its end while that can still be picked.
package final class AskInputView: Surface {
    /// ↵ or ⌘↵ in the field: the question typed.
    var onSend: ((String) -> Void)?
    /// Esc in the field.
    var onEscape: (() -> Void)?
    /// The live chip's ×.
    var onDismissCode: (() -> Void)?
    var onPickAgent: (() -> Void)?
    var isPickingAgent: Bool {
        get { agent.isOn }
        set { agent.isOn = newValue }
    }
    private let chip = AskLiveChip()
    let field = DescriptionField(
        font: DesignTokens.Text.body.nsFont,
        lineHeight: AskMetrics.fieldLine,
        placeholder: AskPanelText.placeholder(hasConversation: false, liveCode: nil),
        textColor: Theme.Color.textPrimary,
        placeholderColor: Theme.Color.textMuted
    )
    private let hint = KeyHintLine([KeyHint("↵", "ask"), KeyHint("⇧↵", "new line"), KeyHint("Esc", "to code")])
    private let agent = ChromeButton(style: .toolbar)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top]
        chip.isHidden = true
        chip.onDismiss = { [weak self] in self?.onDismissCode?() }
        field.onEscape = { [weak self] in self?.onEscape?() }
        field.onReturn = { [weak self] in self?.send() }
        field.editor.setAccessibilityLabel("Question")
        agent.isHidden = true
        agent.textFont = DesignTokens.Text.small.nsFont
        agent.textColor = Theme.Color.textBody
        agent.accentsAgentMark = true
        agent.trailingIcon = .chevronDown
        agent.leadingPadding = AskMetrics.agentPadding
        agent.toolTip = AskPanelText.agentToolTip
        agent.onPress = { [weak self] in self?.onPickAgent?() }
        [chip, field, hint, agent].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the live chip of `code`, none for `nil`, and the placeholder for a follow-up or a first question.
    func show(liveCode code: AskCode?, hasConversation: Bool) {
        if let code { chip.show(code) }
        chip.isHidden = code == nil
        needsLayout = true
        field.placeholder = AskPanelText.placeholder(hasConversation: hasConversation, liveCode: code)
    }

    func show(agent kind: AgentKind?) {
        agent.isHidden = kind == nil
        if let kind {
            agent.title = "\(kind.mark) \(kind.displayName)"
            agent.setAccessibilityLabel("\(AskPanelText.agentToolTip): \(kind.displayName)")
        }
        needsLayout = true
    }

    var agentAnchor: NSRect { agent.convert(agent.bounds, to: nil) }

    private var footHeight: CGFloat { agent.isHidden ? AskMetrics.hintHeight : AskMetrics.agentHeight }

    /// The height of the area: the chip's row only while it shows.
    var fittingHeight: CGFloat {
        let padding = AskMetrics.inputPadding
        let chipRow = chip.isHidden ? 0 : AskMetrics.chipHeight + AskMetrics.inputGap
        return padding.top + chipRow + AskMetrics.fieldHeight + AskMetrics.inputGap + footHeight
            + padding.bottom
    }

    func send() {
        guard !field.editor.hasMarkedText() else { return }
        onSend?(field.text)
    }

    /// Whether the field has the keyboard.
    var hasKeyboard: Bool {
        window?.firstResponder === field.editor
    }

    override package func layout() {
        super.layout()
        let padding = AskMetrics.inputPadding
        let width = max(0, bounds.width - padding.left - padding.right)
        var y = padding.top
        if !chip.isHidden {
            chip.frame = NSRect(
                x: padding.left,
                y: y,
                width: min(chip.fittingWidth, width),
                height: AskMetrics.chipHeight
            )
            y += AskMetrics.chipHeight + AskMetrics.inputGap
        }
        field.frame = NSRect(x: padding.left, y: y, width: width, height: AskMetrics.fieldHeight)
        y += AskMetrics.fieldHeight + AskMetrics.inputGap
        let agentWidth = agent.isHidden ? 0 : agent.intrinsicContentSize.width
        agent.frame = NSRect(x: padding.left + width - agentWidth, y: y, width: agentWidth, height: footHeight)
        hint.frame = NSRect(
            x: padding.left,
            y: y + (footHeight - AskMetrics.hintHeight) / 2,
            width: max(0, width - agentWidth),
            height: AskMetrics.hintHeight
        )
    }
}
