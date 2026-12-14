import AppKit
import DrakkarCore
import DrakkarState

/// The question before a project closes or the app quits with editor tabs not on disk.
enum UnsavedDialog {
    enum Answer {
        /// Write every tab, also over versions the agent changed.
        case save
        /// Close without writing.
        case discard
        case cancel
    }

    /// Asks about `documents` in `window` and waits for the answer.
    static func ask(about documents: [EditorDocument], in window: NSWindow) async -> Answer {
        await withCheckedContinuation { continuation in
            var answered = false
            // Weak: the dialog holds these closures through its buttons.
            weak var dialog: DialogView?
            let finish: (Answer) -> Void = { answer in
                guard !answered else { return }
                answered = true
                dialog?.close()
                continuation.resume(returning: answer)
            }
            let names = documents.map { document in
                let state: String =
                    switch document.conflict?.kind {
                    case nil: ""
                    case .changed: " · changed on disk"
                    case .deleted: " · gone from disk"
                    // Save leaves it alone; only Keep mine in its tab writes over it.
                    case .unreadable: " · not text on disk now, kept as it is"
                    }
                return "\(document.path)\(state)"
            }
            let intro = TextLabel(
                documents.count == 1
                    ? "This tab has edits that are not on disk."
                    : "These tabs have edits that are not on disk.",
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            ).wraps()
            let list = TextLabel(
                names.joined(separator: "\n"),
                style: DesignTokens.Text.monoSmall,
                color: Theme.Color.textMuted
            )
            .wraps()
            let note = TextLabel(
                "Save writes your version, also over files the agent changed or removed.",
                style: DesignTokens.Text.small,
                color: Theme.Color.textMuted
            ).wraps()
            let discard = ChromeButton("Don't save", style: .destructive)
            let cancel = ChromeButton("Cancel", style: .plain)
            let save = ChromeButton("Save", style: .primary)
            let view = DialogView(
                title: documents.count == 1 ? "Save changes?" : "Save changes in \(documents.count) files?",
                width: FilesMetrics.deleteDialogWidth,
                body: TextDialogBody([intro, list, note], spacing: DesignTokens.Space.s8),
                hint: [.confirm("save"), .cancel],
                buttons: [discard, cancel, save]
            )
            dialog = view
            discard.onPress = { finish(.discard) }
            cancel.onPress = { finish(.cancel) }
            save.onPress = { finish(.save) }
            view.onCancel = { finish(.cancel) }
            view.onDefault = { finish(.save) }
            // The quit or close that asked waits for an answer; a closed window keeps the edits and cancels it.
            view.onWindowClose = { finish(.cancel) }
            view.show(in: window)
        }
    }
}
