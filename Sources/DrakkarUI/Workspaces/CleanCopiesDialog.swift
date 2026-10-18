import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Clean up's confirmation, from the "убрать чистые копии" block of `Details.dc.html`.
private enum CleanCopiesMetrics {
    static let width: CGFloat = 440
    /// Copies that stay listed by name; more are counted.
    static let listed = 8
    /// The copies' names and counts: mono 12, as the rows of `⑂ N agent worktrees`.
    static let listFont: Double = 12
    /// `gap: 2px` between the lines of the list.
    static let lineGap: CGFloat = 2
}

/// `Delete 28 clean agent worktrees?`: what Clean up removes, the copies with work that stay, Cancel
/// and Delete N.
@MainActor
struct CleanCopiesDialog {
    let dialog: DialogView
    let cancel: ChromeButton
    let confirm: ChromeButton

    /// Builds the dialog for `plan`; the caller wires the buttons and shows it.
    init(plan: CopyCleanupPlan) {
        let count = plan.going.count
        let what = count == 1 ? "1 clean agent worktree" : "\(count) clean agent worktrees"
        let none =
            count == 1
            ? "it has no uncommitted changes, all its commits are"
            : "none has uncommitted changes, all their commits are"
        let goes = count == 1 ? "It goes" : "They go"
        var parts: [NSView] = [
            TextLabel(
                "Nothing is lost: \(none) already in \(plan.parentBranch). \(goes) to the trash, Undo for 2 minutes.",
                style: DesignTokens.Text.body,
                color: Theme.Color.textMuted
            )
            .wraps()
        ]
        if !plan.staying.isEmpty {
            let list = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
            list.attributedStringValue = Self.stayingList(plan.staying)
            parts.append(list)
        }
        cancel = ChromeButton("Cancel", style: .plain)
        confirm = ChromeButton("Delete \(count)", style: .destructive)
        confirm.toolTip = "Moves them to the trash; their branches go with -d once Undo is over"
        dialog = DialogView(
            title: "Delete \(what)?",
            width: CleanCopiesMetrics.width,
            body: TextDialogBody(parts),
            hint: "↵ delete · Esc cancel",
            buttons: [cancel, confirm]
        )
    }

    /// `2 WITH WORK STAY` over a line per copy: its name, then `+4 −2`, `3 files`, `1 commit`, `in use` or
    /// `locked by claude (pid 412)`.
    private static func stayingList(_ staying: [StayingCopy]) -> NSAttributedString {
        let sans = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.code.resized(to: CleanCopiesMetrics.listFont)
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = CleanCopiesMetrics.lineGap
        let text = NSMutableAttributedString()
        func append(_ string: String, _ font: NSFont, _ color: RGBA) {
            text.append(
                NSAttributedString(
                    string: string,
                    attributes: [.font: font, .foregroundColor: color.nsColor, .paragraphStyle: paragraph]
                )
            )
        }
        append("\(staying.count) WITH WORK STAY", sans, Theme.Color.textMuted)
        for copy in staying.prefix(CleanCopiesMetrics.listed) {
            append("\n" + copy.name, mono, Theme.Color.textBody)
            for (word, color) in counts(of: copy.reason) {
                append(" " + word, mono, color)
            }
        }
        if staying.count > CleanCopiesMetrics.listed {
            append("\nand \(staying.count - CleanCopiesMetrics.listed) more", sans, Theme.Color.textMuted)
        }
        return text
    }

    /// The words after a staying copy's name: lines green and red, else what else it holds, muted; then
    /// `· 2 agent files` for agent-file edits not carried, or `2 agent files` when they are all it holds
    /// (`agent files could not be read` when they were not read).
    static func counts(of reason: StayingCopy.Reason) -> [(String, RGBA)] {
        switch reason {
        case .inUse:
            return [("in use", Theme.Color.textMuted)]
        case .locked(let note):
            return [(note, Theme.Color.textMuted)]
        case .work(let additions, let deletions, let uncommitted, let commits, let agentFiles):
            let code = codeCounts(
                additions: additions,
                deletions: deletions,
                uncommitted: uncommitted,
                commits: commits
            )
            guard agentFiles.keepsCopy else { return code }
            let files =
                switch agentFiles.count {
                case nil: "agent files could not be read"
                case 1?: "1 agent file"
                case let count?: "\(count) agent files"
                }
            return code + [(code.isEmpty ? files : "· " + files, Theme.Color.textMuted)]
        }
    }

    private static func codeCounts(additions: Int, deletions: Int, uncommitted: Int, commits: Int) -> [(String, RGBA)] {
        var words: [(String, RGBA)] = []
        if additions > 0 { words.append(("+\(additions)", Theme.Color.statusDone)) }
        if deletions > 0 { words.append(("−\(deletions)", Theme.Color.statusError)) }
        guard words.isEmpty else { return words }
        if uncommitted > 0 {
            return [(uncommitted == 1 ? "1 file" : "\(uncommitted) files", Theme.Color.textMuted)]
        }
        if commits > 0 { return [(commits == 1 ? "1 commit" : "\(commits) commits", Theme.Color.textMuted)] }
        return []
    }
}
