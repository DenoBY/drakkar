import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the question before deleting branches.
private enum BranchDeletionMetrics {
    static let width = Scale.length(480)
    /// `gap: 2px` between the lines of a group.
    static let lineGap: CGFloat = DesignTokens.Space.s2
}

/// `Delete 6 branches?`: what Delete takes when local work or a remote branch goes, with Cancel and
/// `Delete anyway`; ⌘Return deletes, Return alone does not.
@MainActor
struct BranchDeletionDialog {
    let dialog: DialogView
    let cancel: ChromeButton
    let confirm: ChromeButton

    /// Builds the dialog for `question`; the caller wires the buttons and shows it.
    init(question: BranchDeletionQuestion) {
        var parts: [NSView] = [
            TextLabel(question.intro, style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
        ]
        for group in question.groups {
            let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
            label.attributedStringValue = Self.text(of: group)
            parts.append(label)
        }
        cancel = ChromeButton("Cancel", style: .plain)
        confirm = ChromeButton(question.confirm, style: .destructive)
        dialog = DialogView(
            title: question.title,
            width: BranchDeletionMetrics.width,
            body: TextDialogBody(parts),
            hint: [.confirm("delete"), .cancel],
            buttons: [cancel, confirm]
        )
        dialog.requiresCommandForDefault = true
    }

    static func make(
        question: BranchDeletionQuestion,
        onDelete: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> DialogView {
        let parts = BranchDeletionDialog(question: question)
        parts.cancel.onPress = onCancel
        parts.dialog.onCancel = onCancel
        parts.confirm.onPress = onDelete
        parts.dialog.onDefault = onDelete
        return parts.dialog
    }

    /// The group's header, muted, over a line per branch: its name in mono, then its word muted.
    private static func text(of group: BranchDeletionQuestion.Group) -> NSAttributedString {
        let sans = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.monoLabel.nsFont
        let text = RichText(lineGap: BranchDeletionMetrics.lineGap)
        text.add(group.header, sans, Theme.Color.textMuted)
        for line in group.lines {
            text.add("\n" + line.name, mono, Theme.Color.textBody)
            if let word = line.word { text.add("  " + word, sans, Theme.Color.textMuted) }
        }
        return text.value
    }
}
