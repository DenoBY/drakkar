import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The label of the notes in the footer: `● 4 notes in 2 files · 2 on changed lines · 1 draft`.
enum ReviewNotesLabel {
    /// Returns the label of `notes` and the count of drafts, or the hint to write one without notes.
    static func text(notes: [LineNote], drafts: Int) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let label = RichText().add("● ", font, Theme.Color.accent)
        guard !notes.isEmpty else {
            return label.add(
                "No notes yet · click a line number or press ↵" + draftCount(drafts),
                font,
                Theme.Color.textBody
            )
            .value
        }
        let files = Set(notes.map(\.note.path)).count
        label.add(
            plural(notes.count, "note", "notes") + " in " + plural(files, "file", "files"),
            font,
            Theme.Color.textBody
        )
        // Seen before Send: these go out with the code they were written on.
        let changed = notes.count(where: \.isOutdated)
        if changed > 0 {
            label.add(" · " + plural(changed, "on changed line"), font, Theme.Color.textMuted)
        }
        return label.add(draftCount(drafts), font, Theme.Color.textBody).value
    }

    /// ` · 2 drafts`, empty without drafts: drafts are not sent, their count reminds of them before Send.
    private static func draftCount(_ drafts: Int) -> String {
        drafts > 0 ? " · " + plural(drafts, "draft", "drafts") : ""
    }
}
