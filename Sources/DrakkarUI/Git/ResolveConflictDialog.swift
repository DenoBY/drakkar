import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of Resolve conflict and of the question a choice asks: the window 480 wide, the question 460; the
/// path in the title mono 12; a side's head 30 tall, its value 12.5 with mono 11.5, `padding: 11px 12px`, at
/// least 40 tall; the question's files mono 12 on 20-point lines.
private enum ResolveConflictMetrics {
    static let width = Scale.length(480)
    static let questionWidth = Scale.length(460)
    static let pathFont = DesignTokens.Text.small.size
    static let linkArrow: CGFloat = 10
    static let sideHead: CGFloat = DesignTokens.Size.s30
    static let valueMono = DesignTokens.Text.monoHint.size
    static let valueInsets = Scale.size(width: 12, height: 11)
    static let valueMinHeight: CGFloat = DesignTokens.Size.s40
    static let fileFont = DesignTokens.Text.small.size
    static let fileLine: CGFloat = DesignTokens.Size.s20
}

/// Resolve conflict: what each side of a conflict no edit of a file resolves did to it, and the choices
/// that resolve it, over the Commit window as Merge… is.
@MainActor
enum ResolveConflictDialog {
    /// Shows the window over `window`; it closes itself before `onChoose` runs, after the question of a
    /// choice that loses work.
    ///
    /// - Parameters:
    ///   - pick: The conflict and the stop it was read at.
    ///   - window: The window to show it over.
    ///   - onChoose: Runs with the choice the user made and confirmed.
    static func show(_ pick: ConflictPick, in window: NSWindow, onChoose: @escaping (ConflictChoice) -> Void) {
        let lead = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        lead.attributedStringValue = text(
            OperationText.conflictLead(pick.details, of: pick.operation),
            font: DesignTokens.Text.body.nsFont,
            mono: Typography.monoRow,
            lineHeight: DesignTokens.Text.body.lineHeight
        )
        let body = StackBody([
            .init(view: lead, gapBefore: 0),
            .init(view: ConflictSidesView(pick), gapBefore: DesignTokens.Space.s12),
        ])
        let cancel = ChromeButton("Cancel", style: .plain)
        let choices = pick.choices.map { choice in
            (choice, ChromeButton(OperationText.choiceTitle(choice, names: pick.names), style: .secondary))
        }
        let dialog = DialogView(
            title: "Resolve conflict",
            accessory: accessory(pick),
            width: ResolveConflictMetrics.width,
            body: body,
            hint: [.cancel],
            buttons: [cancel] + choices.map(\.1)
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        cancel.onPress = close
        dialog.onCancel = close
        for (choice, button) in choices {
            button.onPress = { [weak dialog] in
                let go = {
                    dialog?.close()
                    onChoose(choice)
                }
                guard let question = pick.question(choosing: choice), let window = dialog?.window else { return go() }
                ConflictChoiceQuestion.ask(question, in: window, onConfirm: go)
            }
        }
        dialog.show(in: window)
    }

    /// The file after the title: its icon, `daemon/` muted and `helper.py` bright, and a link's arrow.
    private static func accessory(_ pick: ConflictPick) -> NSView {
        let path = pick.path
        let icon: FileIconContent =
            switch pick.details.kind {
            case .submodule: .folder
            default: FileIconContent(fileName: (path as NSString).lastPathComponent)
            }
        let folder = (path as NSString).deletingLastPathComponent
        let font = DesignTokens.Text.code.resized(to: ResolveConflictMetrics.pathFont)
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(folder.isEmpty ? "" : folder + "/", font, Theme.Color.textMuted)
        )
        text.append(GitFormat.text((path as NSString).lastPathComponent, font, Theme.Color.textPrimary))
        let label = TextLabel("", font: font, color: Theme.Color.textPrimary)
        label.attributedStringValue = text
        var parts: [(NSView, CGFloat)] = [(FileIconView(icon), 0), (label, DesignTokens.Space.s6)]
        if pick.details.kind == .link {
            parts.append((IconView(.symlink, size: ResolveConflictMetrics.linkArrow), DesignTokens.Space.s4))
        }
        return InlineRow(parts)
    }

    /// Sets `parts` in one string: words in `font`, names in `mono`, hashes muted, counts green and red.
    static func text(_ parts: [OperationText.Part], font: NSFont, mono: NSFont, lineHeight: CGFloat)
        -> NSAttributedString
    {
        let text = NSMutableAttributedString()
        for part in parts {
            switch part {
            case .words(let words): text.append(GitFormat.text(words, font, Theme.Color.textBody))
            case .name(let name): text.append(GitFormat.text(name, mono, Theme.Color.textBody))
            case .hash(let hash): text.append(GitFormat.text(hash, mono, Theme.Color.textMuted))
            case .counts(let added, let removed):
                text.append(GitFormat.counts(additions: added, deletions: removed, font: mono))
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }
}

/// The question a choice asks before it removes work no side keeps: what is lost, Cancel back to Resolve
/// conflict and the red button that goes ahead.
@MainActor
enum ConflictChoiceQuestion {
    /// Shows `question` over `window`; `onConfirm` runs once the user confirms, after it closed.
    static func ask(_ question: ConflictQuestion, in window: NSWindow, onConfirm: @escaping () -> Void) {
        var items: [StackBody.Item] = [
            .init(
                view: TextLabel(question.lead, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps(),
                gapBefore: 0
            )
        ]
        let font = DesignTokens.Text.code.resized(to: ResolveConflictMetrics.fileFont)
        for (index, file) in question.files.enumerated() {
            items.append(
                .init(
                    view: TextLabel(file, font: font, color: Theme.Color.textBody),
                    gapBefore: index == 0 ? DesignTokens.Space.s8 : 0,
                    height: ResolveConflictMetrics.fileLine
                )
            )
        }
        if let more = question.more {
            items.append(
                .init(
                    view: TextLabel(more, style: DesignTokens.Text.small, color: Theme.Color.textMuted),
                    gapBefore: 0,
                    height: ResolveConflictMetrics.fileLine
                )
            )
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let confirm = FilledButton(question.button, fill: Theme.Color.statusError)
        let dialog = DialogView(
            title: question.title,
            width: ResolveConflictMetrics.questionWidth,
            body: StackBody(items),
            hint: [.cancel],
            buttons: [cancel, confirm]
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        cancel.onPress = close
        dialog.onCancel = close
        confirm.onPress = { [weak dialog] in
            dialog?.close()
            onConfirm()
        }
        dialog.show(in: window)
    }
}

/// The two sides side by side, as the column heads of Merge…: the branch and its role over what it holds.
private final class ConflictSidesView: Surface, DialogBody {
    private let columns: [SideColumn]
    private let divider = Surface(background: Theme.Color.borderDivider)

    init(_ pick: ConflictPick) {
        let kind = pick.details.kind
        columns = [
            SideColumn(pick.left, content: OperationText.sideContent(pick.details.branch, in: kind)),
            SideColumn(pick.right, content: OperationText.sideContent(pick.details.incoming, in: kind)),
        ]
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        columns.forEach(addSubview)
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat { ((width - 1) / 2).rounded(.down) }

    func height(forWidth width: CGFloat) -> CGFloat {
        let column = columnWidth(width)
        return ResolveConflictMetrics.sideHead + (columns.map { $0.valueHeight(forWidth: column) }.max() ?? 0)
    }

    override func layout() {
        super.layout()
        let width = columnWidth(bounds.width)
        columns[0].frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        divider.frame = NSRect(x: width, y: 0, width: 1, height: bounds.height)
        columns[1].frame = NSRect(x: width + 1, y: 0, width: bounds.width - width - 1, height: bounds.height)
    }
}

/// One side: `⑂ main current` on the sidebar surface, then what it holds.
private final class SideColumn: FlippedView {
    private let head = Surface(background: Theme.Color.surfaceSidebar)
    private let icon = IconView(.branch, size: GitMetrics.titleIcon, color: Theme.Color.statusRemote)
    private let name: TextLabel
    private let role: TextLabel
    private let value = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()

    init(_ side: OperationText.MergeSide, content: [OperationText.Part]) {
        name = TextLabel(side.name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        role = TextLabel(side.role, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        value.attributedStringValue = ResolveConflictDialog.text(
            content,
            font: Typography.row,
            mono: DesignTokens.Text.code.resized(to: ResolveConflictMetrics.valueMono),
            lineHeight: DesignTokens.Text.small.lineHeight
        )
        head.dividers = [.bottom]
        [icon, name, role].forEach(head.addSubview)
        addSubview(head)
        addSubview(value)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The height of what the side holds at `width`.
    func valueHeight(forWidth width: CGFloat) -> CGFloat {
        let insets = ResolveConflictMetrics.valueInsets
        let text = value.fittingHeight(width: max(0, width - insets.width * 2))
        return max(ResolveConflictMetrics.valueMinHeight, text + insets.height * 2)
    }

    override func layout() {
        super.layout()
        let height = ResolveConflictMetrics.sideHead
        let gap = DesignTokens.Space.s8
        head.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        var x = DesignTokens.Space.s12
        head.place(icon, x: x, height: height - 1)
        x += GitMetrics.titleIcon + gap
        let end = bounds.width - DesignTokens.Space.s12
        for label in [name, role] {
            let width = min(label.fittingWidth, max(0, end - x))
            head.place(label, x: x, height: height - 1, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        let insets = ResolveConflictMetrics.valueInsets
        let width = max(0, bounds.width - insets.width * 2)
        value.frame = NSRect(
            x: insets.width,
            y: height + insets.height,
            width: width,
            height: value.fittingHeight(width: width)
        )
    }
}
