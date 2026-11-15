import AppKit
import DrakkarCore
import DrakkarState

/// The question of Send to, Replace N files on <machine>: the files that differ there, in mono, and how many new
/// ones go along.
///
/// Replace writes over them, which no Undo takes back: ⌘↵, not ↵.
enum SendDialog {
    /// Files the list names at most; the rest are counted under it.
    static let listedFiles = 10

    static func make(_ request: FileSendRequest, answer: @escaping (Bool) -> Void) -> DialogView {
        let body = DesignTokens.Text.body.nsFont
        let mono = Typography.monoRow
        let words = FileSendWords.lead(request)
        let leadText = NSMutableAttributedString(
            attributedString: GitFormat.text(words.before, body, Theme.Color.textMuted)
        )
        leadText.append(GitFormat.text(words.path, mono, Theme.Color.textBody))
        leadText.append(GitFormat.text(words.after, body, Theme.Color.textMuted))
        let lead = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps()
        lead.attributedStringValue = leadText
        let replaced = request.plan.replaced.map { request.item.shown($0.file.path) }
        var lines = replaced.prefix(listedFiles).joined(separator: "\n")
        if replaced.count > listedFiles { lines += "\n…and \(replaced.count - listedFiles) more" }
        let list = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        list.attributedStringValue = GitFormat.text(lines, mono, Theme.Color.textBody)
        var parts: [NSView] = [lead, list]
        let rest = FileSendWords.rest(request)
        if !rest.isEmpty {
            parts.append(TextLabel(rest, style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps())
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let replace = ChromeButton("Replace", style: .destructive)
        let dialog = DialogView(
            title: FileSendWords.question(request),
            width: FilesMetrics.sendDialogWidth,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s8),
            hint: [.confirm("replace"), .cancel],
            buttons: [cancel, replace]
        )
        dialog.requiresCommandForDefault = true
        cancel.onPress = { answer(false) }
        replace.onPress = { answer(true) }
        dialog.onCancel = { answer(false) }
        dialog.onDefault = { answer(true) }
        return dialog
    }
}
