import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the bar and the question of a merge or rebase in progress, from `Commit.dc.html`, block
/// "Merge or rebase in progress": the bar `min-height: 40px; padding: 4px 16px`, its text 12 with the
/// ref in mono 12, buttons 26 tall 10 apart; the question 440 wide, its lines 10 apart.
private enum OperationMetrics {
    static let barHeight: CGFloat = 40
    static let buttonHeight: CGFloat = 26
    static let gap: CGFloat = 10
    static let refFont: Double = 12
    static let questionWidth: CGFloat = 440
    static let questionGap: CGFloat = 10
}

/// The yellow bar of a merge or rebase stopped halfway: what goes on, Abort and Continue.
///
/// The Commit window shows it above its files, the Git log under its header; Continue stays grey while
/// a file still holds conflict markers.
final class OperationBar: Surface {
    /// Height of the bar.
    static let height = OperationMetrics.barHeight

    var onAbort: (() -> Void)?
    var onContinue: (() -> Void)?
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let abort = ChromeButton("Abort merge", style: .outline)
    private let proceed = ChromeButton("Continue", style: .outline)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        abort.onPress = { [weak self] in self?.onAbort?() }
        proceed.onPress = { [weak self] in self?.onContinue?() }
        [message, abort, proceed].forEach(addSubview)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `operation`; `isBusy` greys both buttons while one of them runs.
    func show(_ operation: GitOperation, isBusy: Bool) {
        let parts = OperationText.summary(operation)
        let small = DesignTokens.Text.small.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(parts.lead, small, Theme.Color.textPrimary)
        )
        let mono = DesignTokens.Text.monoSmall.resized(to: OperationMetrics.refFont)
        text.append(GitFormat.text(parts.incoming, mono, Theme.Color.textPrimary))
        text.append(GitFormat.text(parts.tail, small, Theme.Color.textPrimary))
        message.attributedStringValue = text
        message.toolTip = OperationText.sentence(operation)
        setAccessibilityLabel(OperationText.sentence(operation))
        abort.title = OperationText.abortTitle(operation)
        abort.toolTip = OperationText.abortHint(operation)
        abort.isEnabled = !isBusy
        proceed.isEnabled = !isBusy && !operation.hasConflicts
        // Grey as the board draws it: muted text, which the disabled look dims further.
        proceed.textColor = proceed.isEnabled ? Theme.Color.textPrimary : Theme.Color.textMuted
        proceed.toolTip = OperationText.continueHint(operation)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.width - DesignTokens.Space.s16
        for button in [proceed, abort] {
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
        place(message, x: x, height: height, width: max(0, right - x))
    }
}

/// The question Abort asks before a merge or rebase is undone, naming what is lost.
@MainActor
enum OperationAbortQuestion {
    /// Shows the question over `window`; `onAbort` runs when the user confirms.
    ///
    /// - Parameters:
    ///   - operation: The stop to undo.
    ///   - changes: Files changed since the stop beyond its own, which the abort loses too.
    ///   - window: The window to show it over.
    ///   - onAbort: Runs when the user confirms.
    static func ask(_ operation: GitOperation, changes: Int, in window: NSWindow, onAbort: @escaping () -> Void) {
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
            hint: "↵ abort · Esc cancel",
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
