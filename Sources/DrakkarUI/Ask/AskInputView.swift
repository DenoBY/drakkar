import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The bottom of the Ask panel: the live chip of the code selected now, the field for the question, and under it who
/// answers and with which model.
package final class AskInputView: Surface {
    /// ↵ or ⌘↵ in the field: the question typed.
    var onSend: ((String) -> Void)?
    /// Esc in the field.
    var onEscape: (() -> Void)?
    /// The live chip's ×.
    var onDismissCode: (() -> Void)?
    private let chip = AskLiveChip()
    let field = DescriptionField(
        font: DesignTokens.Text.body.nsFont,
        lineHeight: AskMetrics.fieldLine,
        placeholder: AskPanelText.placeholder(hasConversation: false, liveCode: nil),
        textColor: Theme.Color.textPrimary,
        placeholderColor: Theme.Color.textMuted
    )
    let agent = AskInputView.pickButton()
    let model = AskInputView.pickButton()
    private let settledAgent = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top]
        chip.isHidden = true
        chip.onDismiss = { [weak self] in self?.onDismissCode?() }
        field.onEscape = { [weak self] in self?.onEscape?() }
        field.onReturn = { [weak self] in self?.send() }
        field.editor.setAccessibilityLabel("Question")
        agent.accentsAgentMark = true
        [chip, field, agent, settledAgent, model].forEach(addSubview)
        showNobody()
    }

    private static func pickButton() -> ChromeButton {
        let button = ChromeButton(style: .toolbar)
        button.textFont = DesignTokens.Text.small.nsFont
        button.textColor = Theme.Color.textBody
        button.trailingIcon = .chevronDown
        button.leadingPadding = AskMetrics.pickPadding
        button.alignsLeading = true
        return button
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

    /// Shows who answers, to pick while `canChange`; `nil` where there is no other agent to tell it from.
    func show(agent kind: AgentKind?, canChange: Bool) {
        agent.isHidden = kind == nil || !canChange
        settledAgent.isHidden = kind == nil || canChange
        if let kind {
            let toolTip = AskPanelText.agentToolTip(kind)
            agent.title = "\(kind.mark) \(kind.displayName)"
            agent.toolTip = toolTip
            agent.setAccessibilityLabel(toolTip)
            settledAgent.attributedStringValue = Self.settledName(of: kind)
            settledAgent.toolTip = toolTip
        }
        needsLayout = true
    }

    private static func settledName(of kind: AgentKind) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let text = NSMutableAttributedString(attributedString: AgentMark.string(of: kind, font: font))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: Theme.Color.textMuted.nsColor,
        ]
        text.append(NSAttributedString(string: " \(kind.displayName)", attributes: attributes))
        return text
    }

    func show(model shown: AgentModel?) {
        let toolTip = AskPanelText.modelToolTip(shown)
        model.isHidden = false
        model.title = AskPanelText.name(of: shown)
        model.toolTip = toolTip
        model.setAccessibilityLabel(toolTip)
        needsLayout = true
    }

    func showNobody() {
        show(agent: nil, canChange: false)
        model.isHidden = true
    }

    /// The height of the area: the chip's row only while it shows.
    var fittingHeight: CGFloat {
        let padding = AskMetrics.inputPadding
        let chipRow = chip.isHidden ? 0 : AskMetrics.chipHeight + AskMetrics.inputGap
        return padding.top + chipRow + AskMetrics.fieldHeight + AskMetrics.inputGap + AskMetrics.pickHeight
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
        layoutPicks(y: y, right: padding.left + width)
    }

    /// The text of the first pick starts at the field's edge; the model's name gives way when both do not fit.
    private func layoutPicks(y: CGFloat, right: CGFloat) {
        var x = AskMetrics.inputPadding.left - AskMetrics.pickPadding
        if !agent.isHidden {
            agent.frame = NSRect(x: x, y: y, width: agent.intrinsicContentSize.width, height: AskMetrics.pickHeight)
            x = agent.frame.maxX + AskMetrics.pickGap
        }
        if !settledAgent.isHidden {
            let height = settledAgent.intrinsicContentSize.height
            settledAgent.frame = NSRect(
                x: x + AskMetrics.pickPadding - AskMetrics.labelInset,
                y: y + (AskMetrics.pickHeight - height) / 2,
                width: settledAgent.fittingWidth,
                height: height
            )
            x = settledAgent.frame.maxX - AskMetrics.labelInset + AskMetrics.pickPadding + AskMetrics.pickGap
        }
        let modelWidth = min(model.intrinsicContentSize.width, max(0, right - x))
        model.frame = NSRect(x: x, y: y, width: modelWidth, height: AskMetrics.pickHeight)
    }
}
