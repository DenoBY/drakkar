import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the card of a workspace that could not be created.
private enum ErrorCardMetrics {
    /// Left padding and the dot's column, as in a workspace row.
    static let padding: CGFloat = DesignTokens.Space.s10
    static let dotGap: CGFloat = DesignTokens.Space.s10
    /// Padding `8px 6px 10px 10px`, × 22 points, message box with 6/8 padding.
    static let top: CGFloat = DesignTokens.Space.s8
    static let right: CGFloat = DesignTokens.Space.s6
    static let bottom: CGFloat = DesignTokens.Space.s10
    static let dotTop = Scale.length(5)
    static let close: CGFloat = 22
    static let closeIcon: CGFloat = 12
    static let titleHeight: CGFloat = DesignTokens.Size.s18
    static let gap: CGFloat = DesignTokens.Space.s8
    static let boxInsetX: CGFloat = DesignTokens.Space.s8
    static let boxInsetY: CGFloat = DesignTokens.Space.s6
    static let boxRight: CGFloat = DesignTokens.Space.s4
    static let buttonHeight: CGFloat = DesignTokens.Size.s26
    /// Buttons that do not fit side by side go under each other.
    static let buttonGap: CGFloat = DesignTokens.Space.s6
    /// Font size of the card's primary button.
    static let buttonFont = DesignTokens.Text.small.size
}

/// What a button of the error card does.
enum WorkspaceErrorAction {
    /// `Use ws-5`: the same request with the suggested name.
    case useSuggested
    /// `Try again`: the same request with the same name, for a refusal the name did not cause.
    case tryAgain
    case showFolder
    /// `Delete it…`: the Delete dialog of a worktree the rollback could not remove.
    case deleteLeftBehind
    /// × and `Keep it`.
    case dismiss
}

/// The card that replaces a workspace that could not be created.
///
/// One whose rollback left a worktree behind has a red border and offers Delete it… and Keep it.
package final class WorkspaceErrorCard: Surface {
    var onAction: ((WorkspaceErrorAction) -> Void)?
    private let dot = StatusDotView(.error, diameter: Metrics.dotLarge)
    private let title: TextLabel
    private let explanation: TextLabel
    private let message: Surface?
    private let messageLabel: TextLabel?
    private let close = ChromeButton(icon: .close, style: .toolbar)
    private let buttons: [ChromeButton]
    private let actions: [WorkspaceErrorAction]

    /// Creates the card of `error`.
    init(_ error: WorkspaceCreationError) {
        let leftBehind = !error.leftBehind.isEmpty
        title = TextLabel(
            "\(error.shownName) not created",
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textPrimary
        )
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
        let made = Self.buttons(for: error)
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

    private static func buttons(for error: WorkspaceCreationError) -> [(ChromeButton, WorkspaceErrorAction)] {
        func button(
            _ title: String,
            _ style: ChromeButton.Style,
            _ action: WorkspaceErrorAction
        ) -> (ChromeButton, WorkspaceErrorAction) {
            let result = ChromeButton(title, style: style)
            result.textFont =
                style == .primary
                ? DesignTokens.Text.title.resized(to: ErrorCardMetrics.buttonFont) : DesignTokens.Text.small.nsFont
            return (result, action)
        }
        if !error.leftBehind.isEmpty {
            return [
                button("Delete it…", .secondary, .deleteLeftBehind),
                button("Keep it", .plain, .dismiss),
            ]
        }
        let again =
            error.cause == .name
            ? button("Use \(error.suggestedName)", .primary, .useSuggested) : button("Try again", .primary, .tryAgain)
        return [again, button("Show folder", .secondary, .showFolder)]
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
        title.frame = NSRect(x: textX, y: Dims.top, width: textWidth, height: Dims.titleHeight)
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
