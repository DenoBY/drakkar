import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the card of a workspace that could not be created, from `Errors.dc.html` (the plain card,
/// and the linked ones of "Errors: связанный воркспейс откачен или разорван, setup пропущен или не сработал").
private enum ErrorCardMetrics {
    /// Left padding and the dot's column, as in a workspace row.
    static let padding: CGFloat = 10
    static let dotGap: CGFloat = 10
    /// Padding `8px 6px 10px 10px`, × 22 points, message box with 6/8 padding.
    static let top: CGFloat = 8
    static let right: CGFloat = 6
    static let bottom: CGFloat = 10
    static let dotTop: CGFloat = 5
    static let close: CGFloat = 22
    static let closeIcon: CGFloat = 12
    static let titleHeight: CGFloat = 18
    static let gap: CGFloat = 8
    static let boxInsetX: CGFloat = 8
    static let boxInsetY: CGFloat = 6
    static let boxRight: CGFloat = 4
    static let buttonHeight: CGFloat = 26
    /// Buttons that do not fit side by side go under each other, as the linked card's do.
    static let buttonGap: CGFloat = 6
    /// Font size of the card's primary button.
    static let buttonFont: Double = 12
}

/// What a button of the error card does.
enum WorkspaceErrorAction {
    /// `Use ws-5`: the same request with the suggested name.
    case useSuggested
    case showFolder
    /// `Try again…`: New workspace opens again with the same fields.
    case tryAgain
    /// `Create in backend only`: the same request without Also in.
    case createHereOnly
    /// `Delete it…`: the Delete dialog of a worktree the rollback could not remove.
    case deleteLeftBehind
    /// × and `Keep it`.
    case dismiss
}

/// The card that replaces a workspace that could not be created.
///
/// A linked workspace that was rolled back names the other project with a `⇄` chip and offers Try
/// again… and Create in <project> only; one whose rollback left a worktree behind has a red border and
/// offers Delete it… and Keep it (`Errors.dc.html`, block 1 of
/// "Errors: связанный воркспейс откачен или разорван, setup пропущен или не сработал").
package final class WorkspaceErrorCard: Surface {
    var onAction: ((WorkspaceErrorAction) -> Void)?
    private let dot = StatusDotView(.error, diameter: Metrics.dotLarge)
    private let title: TextLabel
    private let linkChip: LinkChip?
    private let explanation: TextLabel
    private let message: Surface?
    private let messageLabel: TextLabel?
    private let close = ChromeButton(icon: .close, style: .toolbar)
    private let buttons: [ChromeButton]
    private let actions: [WorkspaceErrorAction]

    /// Creates the card of `error`, made in the project named `projectName`.
    init(_ error: WorkspaceCreationError, projectName: String) {
        let other = error.request.alsoIn.first.map { $0.projectRoot.standardizedFileURL.lastPathComponent }
        let leftBehind = !error.leftBehind.isEmpty
        let listedName = error.request.branchName.map { BranchName.slug(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        title = TextLabel(
            other == nil ? "\(error.name) not created" : listedName ?? error.name,
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textPrimary
        )
        linkChip = other.map { name in
            let chip = LinkChip()
            chip.show(project: name, pressable: false)
            return chip
        }
        explanation = TextLabel(error.explanation, style: DesignTokens.Text.caption, color: Theme.Color.textBody)
            .wraps()
        if let gitMessage = error.gitMessage, !leftBehind {
            let box = Surface(
                background: Theme.Color.surfaceTerminal,
                border: Theme.Color.borderDivider,
                cornerRadius: DesignTokens.Radius.sm
            )
            let label = TextLabel(gitMessage, style: DesignTokens.Text.monoSmall, color: Theme.Color.textTerminal)
                .wraps()
            box.addSubview(label)
            message = box
            messageLabel = label
        } else {
            message = nil
            messageLabel = nil
        }
        let made = Self.buttons(for: error, other: other, projectName: projectName)
        buttons = made.map(\.0)
        actions = made.map(\.1)
        super.init(
            background: Theme.Color.surfaceChrome,
            border: leftBehind ? Theme.Color.statusError : Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        close.iconSize = ErrorCardMetrics.closeIcon
        close.toolTip = "Dismiss"
        close.onPress = { [weak self] in self?.onAction?(.dismiss) }
        [dot, title, explanation, close].forEach(addSubview)
        if let linkChip { addSubview(linkChip) }
        if let message { addSubview(message) }
        for (button, action) in zip(buttons, actions) {
            button.onPress = { [weak self] in self?.onAction?(action) }
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func buttons(
        for error: WorkspaceCreationError,
        other: String?,
        projectName: String
    ) -> [(ChromeButton, WorkspaceErrorAction)] {
        func button(
            _ title: String,
            _ style: ChromeButton.Style,
            _ action: WorkspaceErrorAction,
            hint: String
        ) -> (ChromeButton, WorkspaceErrorAction) {
            let result = ChromeButton(title, style: style)
            result.toolTip = hint
            result.textFont =
                style == .primary
                ? DesignTokens.Text.title.resized(to: ErrorCardMetrics.buttonFont) : DesignTokens.Text.small.nsFont
            return (result, action)
        }
        if !error.leftBehind.isEmpty {
            let shown = error.leftBehind.map(\.lastPathComponent).joined(separator: ", ")
            return [
                button("Delete it…", .secondary, .deleteLeftBehind, hint: "Open Delete for \(shown)"),
                button("Keep it", .plain, .dismiss, hint: "Keep \(shown) as an ordinary workspace"),
            ]
        }
        if let other {
            return [
                button("Try again…", .primary, .tryAgain, hint: "Open New workspace with the same fields"),
                button(
                    "Create in \(projectName) only",
                    .secondary,
                    .createHereOnly,
                    hint: "The same workspace without Also in \(other)"
                ),
            ]
        }
        return [
            button(
                "Use \(error.suggestedName)",
                .primary,
                .useSuggested,
                hint: "Create it as \(error.suggestedName) instead"
            ),
            button("Show folder", .secondary, .showFolder, hint: "Reveal the folder of the workspaces in Finder"),
        ]
    }

    private var textX: CGFloat { ErrorCardMetrics.padding + Metrics.dotLarge + ErrorCardMetrics.dotGap }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - textX - ErrorCardMetrics.right - ErrorCardMetrics.close - ErrorCardMetrics.padding
    }

    private func boxTextWidth(_ width: CGFloat) -> CGFloat {
        width - textX - ErrorCardMetrics.boxRight - ErrorCardMetrics.boxInsetX * 2
    }

    /// The buttons' frames from `top`, wrapped under each other when they do not fit side by side.
    private func buttonFrames(width: CGFloat, top: CGFloat) -> [NSRect] {
        typealias Dims = ErrorCardMetrics
        var x = textX
        var y = top
        return buttons.map { button in
            let buttonWidth = button.intrinsicContentSize.width
            if x > textX, x + buttonWidth > width - Dims.padding {
                x = textX
                y += Dims.buttonHeight + Dims.buttonGap
            }
            defer { x += buttonWidth + DesignTokens.Space.s6 }
            return NSRect(x: x, y: y, width: buttonWidth, height: Dims.buttonHeight)
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = ErrorCardMetrics
        var height = Dims.top + Dims.titleHeight + explanation.fittingHeight(width: textWidth(width)) + Dims.gap
        if let messageLabel {
            height += messageLabel.fittingHeight(width: boxTextWidth(width)) + Dims.boxInsetY * 2 + Dims.gap
        }
        let buttonsBottom = buttonFrames(width: width, top: height).last?.maxY ?? height
        return buttonsBottom + Dims.bottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = ErrorCardMetrics
        let width = bounds.width
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(x: Dims.padding, y: Dims.top + Dims.dotTop, width: dotSize, height: dotSize)
        close.frame = NSRect(x: width - Dims.right - Dims.close, y: Dims.top, width: Dims.close, height: Dims.close)
        let textWidth = textWidth(width)
        var titleWidth = textWidth
        if let linkChip {
            typealias Chip = LinkChipMetrics
            let chipWidth = linkChip.fittingWidth
            titleWidth = min(title.fittingWidth, max(0, textWidth - Chip.nameGap - chipWidth))
            linkChip.frame = NSRect(
                x: textX + titleWidth + Chip.nameGap,
                y: Dims.top + (Dims.titleHeight - Chip.height) / 2,
                width: min(chipWidth, max(0, textWidth - titleWidth - Chip.nameGap)),
                height: Chip.height
            )
        }
        title.frame = NSRect(x: textX, y: Dims.top, width: titleWidth, height: Dims.titleHeight)
        let explanationHeight = explanation.fittingHeight(width: textWidth)
        let explanationTop = Dims.top + Dims.titleHeight
        explanation.frame = NSRect(x: textX, y: explanationTop, width: textWidth, height: explanationHeight)
        var y = explanationTop + explanationHeight + Dims.gap
        if let message, let messageLabel {
            let innerWidth = boxTextWidth(width)
            let labelHeight = messageLabel.fittingHeight(width: innerWidth)
            message.frame = NSRect(
                x: textX,
                y: y,
                width: width - textX - Dims.boxInsetX,
                height: labelHeight + Dims.boxInsetY * 2
            )
            messageLabel.frame = NSRect(x: Dims.boxInsetX, y: Dims.boxInsetY, width: innerWidth, height: labelHeight)
            y += labelHeight + Dims.boxInsetY * 2 + Dims.gap
        }
        for (button, frame) in zip(buttons, buttonFrames(width: width, top: y)) {
            button.frame = frame
        }
    }
}
