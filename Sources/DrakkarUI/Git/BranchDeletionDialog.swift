import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the question before deleting branches.
private enum BranchDeletionMetrics {
    static let width = Scale.length(480)
    /// The branches' names: mono 12, as the copies' names of Clean up.
    static let listFont = Scale.font(12)
    /// `gap: 2px` between the lines of a group.
    static let lineGap = Scale.length(2)
}

/// What the question before deleting branches says: `Delete 6 branches?`, what Undo brings back, the
/// branches by group and the button that deletes.
struct BranchDeletionQuestion: Equatable {
    /// A branch of a group: its name, then a muted word such as `2 commits` or `current branch`.
    struct Line: Equatable {
        var name: String
        var word: String?
    }

    /// `2 not merged — commits on no other branch` over its branches.
    struct Group: Equatable {
        var header: String
        var lines: [Line]
    }

    var title: String
    var intro: String
    /// Empty for a single branch, which the title names.
    var groups: [Group]
    /// `Delete anyway` while local work may be lost, else `Delete`.
    var confirm: String

    /// Words the question for `plan`.
    ///
    /// - Parameters:
    ///   - plan: The branches picked, with at least one unmerged local or remote branch.
    ///   - lost: Commits no remaining branch holds, by unmerged local branch; a branch git could not count
    ///     for is missing and shows no count.
    init(plan: BranchDeletionPlan, lost: [BranchKey: Int]) {
        let remote = Self.remoteName(of: plan.remote)
        let single = plan.count == 1 && plan.kept.isEmpty ? plan.going.first : nil
        title = "Delete \(single.map { Self.name(of: $0.key, $0.ref) } ?? Self.branches(plan.count))?"
        confirm = plan.unmerged.isEmpty ? "Delete" : "Delete anyway"
        if let single {
            intro = Self.intro(of: single, lost: lost[single.key])
            groups = []
            return
        }
        let locals = plan.merged.count + plan.unmerged.count
        intro =
            switch (locals > 0, plan.remote.isEmpty) {
            case (true, false):
                "Undo brings back the local branches for 2 minutes. The ones on \(remote) are deleted for everyone "
                    + "and do not come back."
            case (false, false): "They are deleted on \(remote) for everyone. There is no Undo."
            default: "Undo brings them back for 2 minutes."
            }
        let head = plan.head ?? "HEAD"
        groups = [
            Group(
                header: "\(plan.unmerged.count) not merged — commits on no other branch",
                lines: plan.unmerged.map { item in
                    Line(
                        name: Self.name(of: item.key, item.ref),
                        word: lost[item.key].map { GitText.count($0, "commit") }
                    )
                }
            ),
            Group(
                header: "\(plan.remote.count) on \(remote) — deleted on the server",
                lines: plan.remote.map { Line(name: Self.name(of: $0.key, $0.ref)) }
            ),
            Group(
                header: "\(plan.merged.count) merged into \(head)",
                lines: plan.merged.map { item in
                    var word: String?
                    if case .intoUpstream(let upstream) = item.merge, !upstream.isEmpty { word = "into \(upstream)" }
                    return Line(name: Self.name(of: item.key, item.ref), word: word)
                }
            ),
            Group(
                header: "\(plan.kept.count) kept",
                lines: plan.kept.map { Line(name: Self.name(of: $0.key, $0.ref), word: $0.reason.text) }
            ),
        ]
        .filter { !$0.lines.isEmpty }
    }

    /// The intro of the question about one branch, which its title names.
    private static func intro(of item: BranchDeletionPlan.Item, lost: Int?) -> String {
        if let remote = item.remote {
            return "It is deleted on \(remote.remote) for everyone (git push \(remote.remote) --delete "
                + "\(remote.branch)). There is no Undo."
        }
        guard let lost else { return "Undo brings it back for 2 minutes." }
        let verb = lost == 1 ? "is" : "are"
        return
            "It has \(GitText.count(lost, "commit")) that \(verb) on no other branch. Undo brings it back for 2 minutes."
    }

    /// `1 branch`, `6 branches`.
    static func branches(_ count: Int) -> String {
        count == 1 ? "1 branch" : "\(count) branches"
    }

    /// The branch's name, led by its project's in a folder of several: `api · feature/x`.
    static func name(of key: BranchKey, _ ref: BranchRef) -> String {
        key.project.map { "\($0) · \(ref.name)" } ?? ref.name
    }

    /// The remote the remote branches are on, such as `origin`; `remotes` when they are on several.
    static func remoteName(of items: [BranchDeletionPlan.Item]) -> String {
        let names = Set(items.compactMap(\.remote?.remote))
        return names.count == 1 ? names.first ?? "remotes" : "remotes"
    }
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

    /// The group's header, muted, over a line per branch: its name in mono, then its word muted.
    private static func text(of group: BranchDeletionQuestion.Group) -> NSAttributedString {
        let sans = DesignTokens.Text.small.nsFont
        let mono = DesignTokens.Text.code.resized(to: BranchDeletionMetrics.listFont)
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = BranchDeletionMetrics.lineGap
        let text = NSMutableAttributedString()
        func append(_ string: String, _ font: NSFont, _ color: RGBA) {
            text.append(
                NSAttributedString(
                    string: string,
                    attributes: [.font: font, .foregroundColor: color.nsColor, .paragraphStyle: paragraph]
                )
            )
        }
        append(group.header, sans, Theme.Color.textMuted)
        for line in group.lines {
            append("\n" + line.name, mono, Theme.Color.textBody)
            if let word = line.word { append("  " + word, sans, Theme.Color.textMuted) }
        }
        return text
    }
}
