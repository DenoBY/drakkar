import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the question of which version stays: 440 wide, a choice 28 tall with its 14-point ring.
private enum ShareMetrics {
    static let width = Scale.length(440)
    static let choiceHeight: CGFloat = DesignTokens.Space.s28
    static let ring: CGFloat = 14
    static let ringDot: CGFloat = 6
    /// The settings folder after the title of Share parts of `.claude/`: mono a point under the title's size.
    static var folderFont: NSFont { DesignTokens.Text.code.resized(to: DesignTokens.Text.heading.size) }
}

/// The question of which version of a line every machine keeps, a choice per machine with when it changed, and the
/// button that keeps the one picked, grey until one is: ↵.
///
/// Share with all machines of a line whose versions differ asks `docs/ differs on This Mac and HardBox`, Share moving
/// the line; Choose of a shared line changed on several machines asks `docs/ changed on this Mac and HardBox`, Keep
/// sending the version picked to the others at once. The others go to the Trash, which brings them back.
@MainActor
enum ShareDialog {
    /// - Parameters:
    ///   - question: The line and its versions.
    ///   - answer: Told the version picked on Share or Keep; `nil` on Cancel and Esc.
    /// - Returns: The dialog, to show over the card.
    static func make(_ question: ShareQuestion, answer: @escaping (ShareVersion?) -> Void) -> DialogView {
        let count = question.versions.count
        let words = ShareWords(question)
        let text = TextLabel(words.text, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        let choices = question.versions.map(ShareChoiceRow.init(version:))
        let list = ShareChoiceList(choices)
        let note = TextLabel(
            WorkspaceSettingsForm.shareQuestionNote(machines: count),
            style: DesignTokens.Text.body,
            color: Theme.Color.textMuted
        ).wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let confirmButton = ChromeButton(words.button, style: .primary)
        confirmButton.isEnabled = false
        let dialog = DialogView(
            title: words.title,
            width: ShareMetrics.width,
            body: TextDialogBody([text, list, note], spacing: DesignTokens.Space.s8),
            hint: [.confirm(words.button.lowercased()), .cancel],
            buttons: [cancel, confirmButton]
        )
        var picked: ShareVersion?
        for choice in choices {
            choice.onClick = { [weak choice, weak list, weak confirmButton] in
                guard let choice, let list else { return }
                picked = choice.version
                for other in list.choices { other.isOn = other === choice }
                confirmButton?.isEnabled = true
            }
        }
        let confirm = {
            guard let picked else { return }
            answer(picked)
        }
        cancel.onPress = { answer(nil) }
        confirmButton.onPress = confirm
        dialog.onCancel = { answer(nil) }
        dialog.onDefault = confirm
        return dialog
    }
}

/// What the question says: its title, its first line and its button.
@MainActor
private struct ShareWords {
    let title: String
    let text: String
    let button: String

    init(_ question: ShareQuestion) {
        let names = question.versions.map(\.name)
        switch question.kind {
        case .share:
            title = WorkspaceSettingsForm.shareQuestionTitle(question.row.title, machines: names)
            text = WorkspaceSettingsForm.shareQuestionText(machines: names.count)
            button = WorkspaceSettingsForm.shareButtonTitle
        case .choose:
            title = WorkspaceSettingsForm.chooseQuestionTitle(question.row.title, machines: names)
            text = WorkspaceSettingsForm.chooseQuestionText
            button = WorkspaceSettingsForm.keepButtonTitle
        }
    }
}

/// The choices of the question, one under another.
private final class ShareChoiceList: FlippedView {
    let choices: [ShareChoiceRow]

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

/// Share parts of `.claude/`: a checkbox for each folder and file directly in an agent's settings folder.
///
/// Each one any machine has shows with where it is at its right; Share stays grey until something no machine shares
/// yet is ticked: ↵. What is shared already is ticked and grey, `shared`, and cannot be unticked here: Keep on this machine only of its
/// line takes it back.
@MainActor
enum SharePartsDialog {
    /// - Parameters:
    ///   - question: The settings folder and its folders.
    ///   - answer: Told the folders ticked that no machine shares yet, by path, on Share; `nil` on Cancel and Esc.
    /// - Returns: The dialog, to show over the card.
    static func make(_ question: SharePartsQuestion, answer: @escaping ([String]?) -> Void) -> DialogView {
        let text = TextLabel(
            WorkspaceSettingsForm.sharePartsText,
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        .wraps()
        let rows = question.parts.map { SharePartRow($0, isTicked: question.ticked.contains($0.path)) }
        let list = SharePartList(rows)
        let note = TextLabel(
            WorkspaceSettingsForm.sharePartsNote(question.folder.shownPath),
            style: DesignTokens.Text.body,
            color: Theme.Color.textMuted
        )
        .wraps()
        let folder = TextLabel(question.folder.shownPath, font: ShareMetrics.folderFont, color: Theme.Color.textPrimary)
        let cancel = ChromeButton("Cancel", style: .plain)
        let share = ChromeButton(WorkspaceSettingsForm.shareButtonTitle, style: .primary)
        let dialog = DialogView(
            title: WorkspaceSettingsForm.sharePartsTitle,
            accessory: folder,
            width: ShareMetrics.width,
            body: TextDialogBody([text, list, note], spacing: DesignTokens.Space.s8),
            hint: [.confirm(WorkspaceSettingsForm.shareButtonTitle.lowercased()), .cancel],
            buttons: [cancel, share]
        )
        let picked = { [weak list] in list?.rows.filter(\.isNew).map(\.part.path) ?? [] }
        share.isEnabled = !picked().isEmpty
        for row in rows {
            row.onChange = { [weak share] in share?.isEnabled = !picked().isEmpty }
        }
        let confirm = {
            let paths = picked()
            guard !paths.isEmpty else { return }
            answer(paths)
        }
        cancel.onPress = { answer(nil) }
        share.onPress = confirm
        dialog.onCancel = { answer(nil) }
        dialog.onDefault = confirm
        return dialog
    }
}

/// The choices of Share parts of `.claude/`, one under another.
private final class SharePartList: FlippedView {
    let rows: [SharePartRow]

    init(_ rows: [SharePartRow]) {
        self.rows = rows
        super.init(frame: .zero)
        rows.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: ShareMetrics.choiceHeight * CGFloat(rows.count))
    }

    override func layout() {
        super.layout()
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(
                x: 0,
                y: ShareMetrics.choiceHeight * CGFloat(index),
                width: bounds.width,
                height: ShareMetrics.choiceHeight
            )
        }
    }
}

/// A folder or file to share: `☑ skills/` with `on HardBox` at its right; one shared already ticked and grey,
/// `shared`.
private final class SharePartRow: FlippedView {
    let part: SharePart
    /// Told when a click ticks or unticks it.
    var onChange: (() -> Void)?
    private let box: Checkbox
    private let whereLabel: TextLabel

    init(_ part: SharePart, isTicked: Bool) {
        self.part = part
        box = Checkbox(part.shownName, isOn: part.isShared || isTicked, font: Typography.monoRow)
        box.isEnabled = !part.isShared
        whereLabel = TextLabel(
            WorkspaceSettingsForm.sharePartWhere(part),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        super.init(frame: .zero)
        if part.isShared { toolTip = WorkspaceSettingsForm.sharedPartHint }
        [box, whereLabel].forEach(addSubview)
        box.onChange = { [weak self] _ in self?.onChange?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True when it is ticked and no machine shares it yet: Share takes it.
    var isNew: Bool { box.isOn && !part.isShared }

    override func layout() {
        super.layout()
        let width = ceil(whereLabel.fittingSize.width)
        place(whereLabel, x: bounds.width - width, height: bounds.height, width: width)
        place(box, x: 0, height: bounds.height, width: max(0, bounds.width - width - DesignTokens.Space.s10))
    }
}
