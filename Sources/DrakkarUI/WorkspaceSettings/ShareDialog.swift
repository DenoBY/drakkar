import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the question of Share with all machines: 440 wide, a choice 28 tall with its 14-point ring.
private enum ShareMetrics {
    static let width = Scale.length(440)
    static let choiceHeight = Scale.length(28)
    static let ring: CGFloat = 14
    static let ringDot: CGFloat = 6
}

/// The question of Share with all machines of a line whose versions differ on the machines: `docs/ differs on This Mac
/// and HardBox`, a choice per machine that has it with when it changed, and Share, grey until one is picked.
///
/// Share keeps the version picked on every machine and puts the others in the Trash, which brings them back: ↵.
@MainActor
enum ShareDialog {
    /// - Parameters:
    ///   - question: The line and its versions.
    ///   - answer: Told the version picked on Share; `nil` on Cancel and Esc.
    /// - Returns: The dialog, to show over the card.
    static func make(_ question: ShareQuestion, answer: @escaping (ShareVersion?) -> Void) -> DialogView {
        let count = question.versions.count
        let text = TextLabel(
            WorkspaceSettingsForm.shareQuestionText(machines: count),
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        ).wraps()
        let choices = question.versions.map(ShareChoiceRow.init(version:))
        let list = ShareChoiceList(choices)
        let note = TextLabel(
            WorkspaceSettingsForm.shareQuestionNote(machines: count),
            style: DesignTokens.Text.body,
            color: Theme.Color.textMuted
        ).wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let share = ChromeButton("Share", style: .primary)
        share.isEnabled = false
        let dialog = DialogView(
            title: WorkspaceSettingsForm.shareQuestionTitle(
                question.row.title,
                machines: question.versions.map(\.name)
            ),
            width: ShareMetrics.width,
            body: TextDialogBody([text, list, note], spacing: DesignTokens.Space.s8),
            hint: [.confirm("share"), .cancel],
            buttons: [cancel, share]
        )
        var picked: ShareVersion?
        for choice in choices {
            choice.onClick = {
                picked = choice.version
                for other in choices { other.isOn = other === choice }
                share.isEnabled = true
            }
        }
        let confirm = {
            guard let picked else { return }
            answer(picked)
        }
        cancel.onPress = { answer(nil) }
        share.onPress = confirm
        dialog.onCancel = { answer(nil) }
        dialog.onDefault = confirm
        return dialog
    }
}

/// The choices of the question, one under another.
private final class ShareChoiceList: FlippedView {
    private let choices: [ShareChoiceRow]

    init(_ choices: [ShareChoiceRow]) {
        self.choices = choices
        super.init(frame: .zero)
        choices.forEach(addSubview)
        setAccessibilityRole(.radioGroup)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: ShareMetrics.choiceHeight * CGFloat(choices.count))
    }

    override func layout() {
        super.layout()
        for (index, choice) in choices.enumerated() {
            choice.frame = NSRect(
                x: 0,
                y: ShareMetrics.choiceHeight * CGFloat(index),
                width: bounds.width,
                height: ShareMetrics.choiceHeight
            )
        }
    }
}

/// A choice: `◉ This Mac's — changed today 14:20`.
private final class ShareChoiceRow: ClickableSurface {
    let version: ShareVersion
    private let ring = RadioRing(dot: ShareMetrics.ringDot)
    private let label: TextLabel

    var isOn = false {
        didSet {
            ring.isOn = isOn
            label.color = isOn ? Theme.Color.textPrimary : Theme.Color.textBody
            setAccessibilityValue(isOn)
        }
    }

    init(version: ShareVersion) {
        self.version = version
        label = TextLabel(
            WorkspaceSettingsForm.shareChoice(version),
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        super.init(border: nil, cornerRadius: DesignTokens.Radius.sm)
        [ring, label].forEach(addSubview)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(label.stringValue)
        setAccessibilityValue(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let ringY = ((bounds.height - ShareMetrics.ring) / 2).rounded()
        ring.frame = NSRect(x: 0, y: ringY, width: ShareMetrics.ring, height: ShareMetrics.ring)
        let x = ShareMetrics.ring + DesignTokens.Space.s10
        place(label, x: x, top: 0, height: bounds.height, width: bounds.width - x)
    }
}
