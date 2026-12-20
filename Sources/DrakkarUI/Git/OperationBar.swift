import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the bar and the question of a merge or rebase in progress: the bar
/// `min-height: 40px; padding: 4px 16px`, its text 12 with the ref in mono 12, buttons 26 tall
/// 10 apart; the question 440 wide, its lines 10 apart.
///
/// A long text wraps and the bar grows; Skip's question is 460 wide.
private enum OperationMetrics {
    static let barHeight: CGFloat = DesignTokens.Size.s40
    static let barPadding: CGFloat = DesignTokens.Space.s4
    static let buttonHeight: CGFloat = DesignTokens.Size.s26
    static let gap: CGFloat = DesignTokens.Space.s10
    static let questionWidth = Scale.length(440)
    static let skipQuestionWidth = Scale.length(460)
    static let questionGap: CGFloat = DesignTokens.Space.s10
}

/// The yellow bar of a merge or rebase stopped halfway: what goes on, Abort, Skip (a rebase only) and
/// Continue; over Review, Abort and Resolve… alone.
///
/// The Commit window shows it above its files, the Git log under its header; Continue stays grey while
/// a file still holds conflict markers, Skip while there is no commit to leave out. Review shows it over a
/// workspace's files while a merge or rebase of its target waits there, Resolve… opening Conflicts.
final class OperationBar: Surface {
    /// What the bar's last button does.
    enum Finish {
        /// Continue: the stop is finished here.
        case proceed
        /// Resolve…: the files are resolved elsewhere, and Skip is theirs too.
        case resolve
    }

    var onAbort: (() -> Void)?
    var onSkip: (() -> Void)?
    /// Continue, or Resolve… of a bar that resolves.
    var onContinue: (() -> Void)?
    private let finish: Finish
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary).wraps()
    private let abort = ChromeButton("Abort merge", style: .outline)
    private let skip = ChromeButton("Skip", style: .outline)
    private let proceed: ChromeButton

    init(_ finish: Finish = .proceed) {
        self.finish = finish
        proceed = ChromeButton(finish == .resolve ? "Resolve…" : "Continue", style: .outline)
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        abort.onPress = { [weak self] in self?.onAbort?() }
        skip.onPress = { [weak self] in self?.onSkip?() }
        proceed.onPress = { [weak self] in self?.onContinue?() }
        [message, abort, skip, proceed].forEach(addSubview)
        setAccessibilityRole(.group)
    }

    /// The height of the bar at `width`: 40, more once its text wraps.
    func height(forWidth width: CGFloat) -> CGFloat {
        let text = message.fittingHeight(width: max(0, buttonsLeft(width: width) - DesignTokens.Space.s16))
        return max(OperationMetrics.barHeight, text + OperationMetrics.barPadding * 2)
    }

    /// The buttons shown, right to left.
    private var buttons: [ChromeButton] {
        [proceed, skip, abort].filter { !$0.isHidden }
    }

    /// Where the buttons start at `width`, the text's right edge plus the gap.
    private func buttonsLeft(width: CGFloat) -> CGFloat {
        buttons.reduce(width - DesignTokens.Space.s16) { right, button in
            right - button.intrinsicContentSize.width - OperationMetrics.gap
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `operation`; `isBusy` greys the buttons while one of them runs. `project` names the project of
    /// a folder of several repositories it stopped in: `web · `.
    func show(_ operation: GitOperation, isBusy: Bool, project: String? = nil) {
        let parts = OperationText.summary(operation)
        let small = DesignTokens.Text.small.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(
                (project.map { "\($0) · " } ?? "") + parts.lead,
                small,
                Theme.Color.textPrimary
            )
        )
        let mono = DesignTokens.Text.monoLabel.nsFont
        text.append(GitFormat.text(parts.incoming, mono, Theme.Color.textPrimary))
        text.append(GitFormat.text(parts.tail, small, Theme.Color.textPrimary))
        message.attributedStringValue = text
        message.toolTip = OperationText.sentence(operation)
        setAccessibilityLabel(OperationText.sentence(operation))
        abort.title = OperationText.abortTitle(operation)
        abort.toolTip = OperationText.abortHint(operation)
        abort.isEnabled = !isBusy
        // Skip needs no resolved conflict: the commit it leaves out takes its conflicts with it.
        skip.isHidden = !operation.isRebase || finish == .resolve
        skip.isEnabled = !isBusy && operation.canSkip
        skip.toolTip = OperationText.skipHint(operation)
        switch finish {
        case .proceed:
            proceed.isEnabled = !isBusy && !operation.hasConflicts
            proceed.toolTip = OperationText.continueHint(operation)
        case .resolve:
            proceed.isEnabled = !isBusy
            proceed.toolTip = OperationText.resolveBarHint(operation)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.width - DesignTokens.Space.s16
        for button in buttons {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(
                x: right - width,
                y: (height - OperationMetrics.buttonHeight) / 2,
                width: width,
                height: OperationMetrics.buttonHeight
            )
            right -= width + OperationMetrics.gap
        }
        let x = DesignTokens.Space.s16
        let width = max(0, right - x)
        let textHeight = min(height, message.fittingHeight(width: width))
        message.frame = NSRect(x: x, y: (height - textHeight) / 2, width: width, height: textHeight)
    }
}

/// The question Skip asks before the commit a rebase stopped on is left out, naming it and what is lost.
@MainActor
enum OperationSkipQuestion {
    /// Shows the question over `window`; `onSkip` runs when the user confirms.
    ///
    /// - Parameters:
    ///   - operation: The rebase stopped on the commit to leave out.
    ///   - changes: Files changed since the stop beyond its own, counted as for Abort; `nil` when not counted.
    ///   - window: The window to show it over.
    ///   - onSkip: Runs when the user confirms.
    static func ask(_ operation: GitOperation, changes: Int?, in window: NSWindow, onSkip: @escaping () -> Void) {
        let effect = OperationText.skipEffect(operation)
        let sentence = NSMutableAttributedString(
            attributedString: GitFormat.text(effect.hash, Typography.monoRow, Theme.Color.textPrimary)
        )
        sentence.append(GitFormat.text(effect.sentence, DesignTokens.Text.body.nsFont, Theme.Color.textBody))
        let commit = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        commit.attributedStringValue = sentence
        let lost = TextLabel(
            OperationText.skipLoss(operation, changes: changes),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        .wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let skip = FilledButton("Skip commit", fill: Theme.Color.statusError)
        let dialog = DialogView(
            title: OperationText.skipTitle(operation),
            width: OperationMetrics.skipQuestionWidth,
            body: TextDialogBody([commit, lost], spacing: OperationMetrics.questionGap),
            hint: [.confirm("skip"), .cancel],
            buttons: [cancel, skip]
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak dialog] in
            dialog?.close()
            onSkip()
        }
        cancel.onPress = close
        dialog.onCancel = close
        skip.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }
}

/// The question Abort asks before a merge or rebase is undone, naming what is lost.
@MainActor
enum OperationAbortQuestion {
    /// Shows the question over `window`; `onAbort` runs when the user confirms.
    ///
    /// - Parameters:
    ///   - operation: The stop to undo.
    ///   - changes: Files changed since the stop beyond its own, which the abort loses too; `nil` when not counted.
    ///   - window: The window to show it over.
    ///   - onAbort: Runs when the user confirms.
    static func ask(_ operation: GitOperation, changes: Int?, in window: NSWindow, onAbort: @escaping () -> Void) {
        var parts: [NSView] = [
            TextLabel(
                OperationText.confirmEffect(operation),
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            .wraps()
        ]
        let lost = [OperationText.confirmLoss(operation), OperationText.confirmChanged(changes)].compactMap(\.self)
        if !lost.isEmpty {
            parts.append(
                TextLabel(lost.joined(separator: " "), style: DesignTokens.Text.small, color: Theme.Color.textMuted)
                    .wraps()
            )
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let abort = FilledButton(OperationText.abortTitle(operation), fill: Theme.Color.statusError)
        let dialog = DialogView(
            title: OperationText.confirmTitle(operation),
            width: OperationMetrics.questionWidth,
            body: TextDialogBody(parts, spacing: OperationMetrics.questionGap),
            hint: [.confirm("abort"), .cancel],
            buttons: [cancel, abort]
        )
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak dialog] in
            dialog?.close()
            onAbort()
        }
        cancel.onPress = close
        dialog.onCancel = close
        abort.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }
}

extension StopQuestion {
    /// Shows the question over `window`; `onConfirm` runs when the user confirms it.
    func ask(in window: NSWindow, onConfirm: @escaping () -> Void) {
        switch self {
        case .abort(let operation, let changes):
            OperationAbortQuestion.ask(operation, changes: changes, in: window, onAbort: onConfirm)
        case .skip(let operation, let changes):
            OperationSkipQuestion.ask(operation, changes: changes, in: window, onSkip: onConfirm)
        case .choice(let question):
            ConflictChoiceQuestion.ask(question, in: window, onConfirm: onConfirm)
        }
    }
}

/// Shows the questions of an ``AskFirst`` over its own window; none while it has no window.
protocol WindowAskFirstDelegate: AskFirstDelegate {
    var window: NSWindow? { get }
}

extension WindowAskFirstDelegate {
    func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void) {
        guard let window else { return }
        question.ask(in: window, onConfirm: confirm)
    }
}
