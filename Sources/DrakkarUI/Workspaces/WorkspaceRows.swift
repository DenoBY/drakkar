import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the sidebar rows, from the YOUR BRANCH and WORKSPACES rows of `Main.dc.html` and the
/// error card of `Errors.dc.html`.
private enum RowMetrics {
    /// Left padding of a row and the dot's column (`grid-template-columns: 10px …; padding-left: 10px`).
    static let padding: CGFloat = 10
    /// Gap between the dot column and the text.
    static let dotGap: CGFloat = 10
    /// The `+a −d` chip.
    static let chipHeight: CGFloat = 24
    static let noteHeight: CGFloat = 16
    /// Tab rows under YOUR BRANCH: indent and glyph column.
    static let tabIndent: CGFloat = 30
    static let glyphWidth: CGFloat = 14
    /// The rename row: padding `6px 10px 8px`, the field pulled left onto the text column.
    static let renameTop: CGFloat = 6
    static let renameBottom: CGFloat = 8
    static let renameDotTop: CGFloat = 8
    static let renameFieldPull: CGFloat = 7
    /// The error card: padding `8px 6px 10px 10px`, × 22 points, message box with 6/8 padding.
    static let cardTop: CGFloat = 8
    static let cardRight: CGFloat = 6
    static let cardBottom: CGFloat = 10
    static let cardDotTop: CGFloat = 5
    static let cardClose: CGFloat = 22
    static let cardCloseIcon: CGFloat = 12
    static let cardTitleHeight: CGFloat = 18
    static let cardGap: CGFloat = 8
    static let cardBoxInsetX: CGFloat = 8
    static let cardBoxInsetY: CGFloat = 6
    static let cardBoxRight: CGFloat = 4
    static let cardButtonHeight: CGFloat = 26
    /// Font size of the card's primary button.
    static let cardButtonFont: Double = 12
}

/// What a workspace row shows.
struct WorkspaceRowContent: Equatable {
    var name: String
    var note: String
    var status: DotStyle
    var noteColor: RGBA
    var isCurrent: Bool
    /// `nil` hides the `+a −d` chip.
    var diff: (additions: Int, deletions: Int)?
    var hint: String?
    /// Colour of the ring of an idle dot: red for a workspace whose folder is gone.
    var ringColor = Theme.Color.statusIdle
    /// A lock after the name: git keeps a lock on the worktree.
    var isLocked = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint && lhs.ringColor == rhs.ringColor
            && lhs.isLocked == rhs.isLocked
    }
}

/// A row of YOUR BRANCH or WORKSPACES: dot, name, note, `+a −d` chip; the menu opens on right-click.
package final class WorkspaceRowView: Surface {
    var onOpen: (() -> Void)?
    var onReview: (() -> Void)?
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chip = DiffStatChip()
    private let lock = IconView(.lock, size: WorktreeRowMetrics.lockSize)
    private var content: WorkspaceRowContent?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        chip.onPress = { [weak self] in self?.onReview?() }
        lock.isHidden = true
        [dot, name, note, chip, lock].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: WorkspaceRowContent) {
        guard content != self.content else { return }
        self.content = content
        dot.style = content.status
        dot.ringColor = content.ringColor
        lock.isHidden = !content.isLocked
        name.stringValue = content.name
        name.color = content.isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody
        note.stringValue = content.note
        note.color = content.noteColor
        background = content.isCurrent ? Theme.Color.surfaceSelected : nil
        chip.isHidden = content.diff == nil
        if let diff = content.diff {
            chip.show(additions: diff.additions, deletions: diff.deletions, muted: content.isCurrent)
        }
        toolTip = content.hint
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let height = bounds.height
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(x: Dims.padding, y: (height - dotSize) / 2, width: dotSize, height: dotSize)
        var right = bounds.width - DesignTokens.Space.s8
        if !chip.isHidden {
            let width = chip.fittingSize.width
            chip.frame = NSRect(
                x: right - width,
                y: (height - Dims.chipHeight) / 2,
                width: width,
                height: Dims.chipHeight
            )
            right -= width + DesignTokens.Space.s6
        }
        let textX = Dims.padding * 2 + Dims.dotGap
        let textWidth = max(0, right - textX)
        let nameHeight = name.fittingSize.height
        let noteHeight = Dims.noteHeight
        let top = (height - nameHeight - noteHeight) / 2
        var nameWidth = textWidth
        if !lock.isHidden {
            typealias Worktree = WorktreeRowMetrics
            nameWidth = min(name.fittingWidth, max(0, textWidth - Worktree.lockGap - Worktree.lockSize))
            lock.frame = NSRect(
                x: textX + nameWidth + Worktree.lockGap,
                y: top + (nameHeight - Worktree.lockSize) / 2,
                width: Worktree.lockSize,
                height: Worktree.lockSize
            )
        }
        name.frame = NSRect(x: textX, y: top, width: nameWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: noteHeight)
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    override package func mouseDown(with event: NSEvent) {}

    override package func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

/// How much of "N panes" a tab row keeps when the sidebar is narrow.
package enum CountFit: Equatable {
    case full
    case short
    case hidden

    /// "2 panes" while the whole name fits next to it, then "2" while the name keeps at least
    /// `minName` (about three letters), then nothing. `full` and `short` include the gap before them.
    package static func choose(available: CGFloat, name: CGFloat, minName: CGFloat, full: CGFloat, short: CGFloat)
        -> CountFit
    {
        if name + full <= available { return .full }
        if available - short >= min(minName, name) { return .short }
        return .hidden
    }
}

/// A tab row under YOUR BRANCH: `❯ shell  2 panes`, `✻ claude  ● working`.
package final class TabRowView: Surface {
    var onOpen: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.textMuted)
    private let name = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    private let trailing = StatusWordView(diameter: Metrics.dotMedium)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var countText = ""
    private var shortCountText = ""

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        glyph.alignment = .center
        showsPointingHand = true
        [glyph, name, trailing, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(tab: TabModel, title: String, isCurrent: Bool) {
        let agent = tab.primaryKind == .claude
        glyph.stringValue = agent ? "✻" : "❯"
        glyph.color = agent ? Theme.Color.accent : Theme.Color.textMuted
        name.stringValue = title
        background = isCurrent ? Theme.Color.surfaceSelected : nil
        let panes = tab.orderedPanes.count
        countText = panes > 1 ? "\(panes) panes" : ""
        shortCountText = panes > 1 ? "\(panes)" : ""
        if let pane = tab.statusPane {
            trailing.isHidden = false
            let status = pane.displayStatus
            let color =
                status.isFailure ? Theme.Color.textBody : (isCurrent ? Theme.Color.textBody : Theme.Color.textMuted)
            trailing.show(status, word: pane.statusWord, color: color)
        } else {
            trailing.isHidden = true
        }
        toolTip = tab.isOpen ? nil : "No tab open · click to open"
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let height = bounds.height
        place(glyph, x: Dims.tabIndent, height: height, width: Dims.glyphWidth)
        var right = bounds.width - DesignTokens.Space.s10
        if !trailing.isHidden {
            let width = trailing.intrinsicContentSize.width
            trailing.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + DesignTokens.Space.s8
        }
        let nameX = Dims.tabIndent + Dims.glyphWidth + DesignTokens.Space.s8
        count.isHidden = true
        if !countText.isEmpty {
            let gap = DesignTokens.Space.s8
            let probe = TextLabel(String(name.stringValue.prefix(3)), font: Typography.row, color: Theme.Color.textBody)
            count.stringValue = countText
            let full = count.fittingWidth
            count.stringValue = shortCountText
            let short = count.fittingWidth
            let fit = CountFit.choose(
                available: right - nameX,
                name: name.fittingWidth,
                minName: probe.fittingWidth,
                full: full + gap,
                short: short + gap
            )
            if fit != .hidden {
                let width = fit == .full ? full : short
                count.stringValue = fit == .full ? countText : shortCountText
                place(count, x: right - width, height: height, width: width)
                count.isHidden = false
                right -= width + gap
            }
        }
        place(name, x: nameX, height: height, width: max(0, right - nameX))
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    override package func mouseDown(with event: NSEvent) {}
}

/// The row of a workspace whose name is being edited.
package final class WorkspaceRenameRow: Surface {
    let field: InlineRenameField
    private let dot: StatusDotView

    init(name: String, status: DotStyle) {
        field = InlineRenameField(text: name, note: "The tab and the list change; the branch and folder stay.")
        dot = StatusDotView(status, diameter: Metrics.dotLarge)
        super.init(background: Theme.Color.surfaceSelected, cornerRadius: DesignTokens.Radius.sm)
        addSubview(dot)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { RowMetrics.padding * 2 + RowMetrics.dotGap }

    func height(forWidth width: CGFloat) -> CGFloat {
        RowMetrics.renameTop + field.height(forWidth: width - textX - RowMetrics.padding) + RowMetrics.renameBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(x: Dims.padding, y: Dims.renameTop + Dims.renameDotTop, width: dotSize, height: dotSize)
        field.frame = NSRect(
            x: textX - Dims.renameFieldPull,
            y: Dims.renameTop,
            width: bounds.width - textX - Dims.padding + Dims.renameFieldPull,
            height: bounds.height - Dims.renameTop - Dims.renameBottom
        )
    }
}

/// The card that replaces a workspace that could not be created.
package final class WorkspaceErrorCard: Surface {
    var onRetry: (() -> Void)?
    var onShowFolder: (() -> Void)?
    var onDismiss: (() -> Void)?
    private let dot = StatusDotView(.error, diameter: Metrics.dotLarge)
    private let title: TextLabel
    private let explanation: TextLabel
    private let message: Surface?
    private let messageLabel: TextLabel?
    private let close = ChromeButton(icon: .close, style: .toolbar)
    private let retry: ChromeButton
    private let showFolder = ChromeButton("Show folder", style: .secondary)

    init(_ error: WorkspaceCreationError) {
        title = TextLabel(
            "\(error.name) not created",
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textPrimary
        )
        explanation = TextLabel(error.explanation, style: DesignTokens.Text.caption, color: Theme.Color.textBody)
            .wraps()
        if let gitMessage = error.gitMessage {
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
        retry = ChromeButton("Use \(error.suggestedName)", style: .primary)
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        close.iconSize = RowMetrics.cardCloseIcon
        close.toolTip = "Dismiss"
        retry.textFont = DesignTokens.Text.title.resized(to: RowMetrics.cardButtonFont)
        showFolder.textFont = DesignTokens.Text.small.nsFont
        retry.toolTip = "Create it as \(error.suggestedName) instead"
        showFolder.toolTip = "Reveal the folder of the workspaces in Finder"
        close.onPress = { [weak self] in self?.onDismiss?() }
        retry.onPress = { [weak self] in self?.onRetry?() }
        showFolder.onPress = { [weak self] in self?.onShowFolder?() }
        [dot, title, explanation, close, retry, showFolder].forEach(addSubview)
        if let message { addSubview(message) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { RowMetrics.padding + Metrics.dotLarge + RowMetrics.dotGap }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - textX - RowMetrics.cardRight - RowMetrics.cardClose - RowMetrics.padding
    }

    private func boxTextWidth(_ width: CGFloat) -> CGFloat {
        width - textX - RowMetrics.cardBoxRight - RowMetrics.cardBoxInsetX * 2
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = RowMetrics
        var height =
            Dims.cardTop + Dims.cardTitleHeight + explanation.fittingHeight(width: textWidth(width)) + Dims.cardGap
        if let messageLabel {
            height += messageLabel.fittingHeight(width: boxTextWidth(width)) + Dims.cardBoxInsetY * 2 + Dims.cardGap
        }
        return height + Dims.cardButtonHeight + Dims.cardBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let width = bounds.width
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(x: Dims.padding, y: Dims.cardTop + Dims.cardDotTop, width: dotSize, height: dotSize)
        close.frame = NSRect(
            x: width - Dims.cardRight - Dims.cardClose,
            y: Dims.cardTop,
            width: Dims.cardClose,
            height: Dims.cardClose
        )
        let textWidth = textWidth(width)
        title.frame = NSRect(x: textX, y: Dims.cardTop, width: textWidth, height: Dims.cardTitleHeight)
        let explanationHeight = explanation.fittingHeight(width: textWidth)
        let explanationTop = Dims.cardTop + Dims.cardTitleHeight
        explanation.frame = NSRect(x: textX, y: explanationTop, width: textWidth, height: explanationHeight)
        var y = explanationTop + explanationHeight + Dims.cardGap
        if let message, let messageLabel {
            let innerWidth = boxTextWidth(width)
            let labelHeight = messageLabel.fittingHeight(width: innerWidth)
            message.frame = NSRect(
                x: textX,
                y: y,
                width: width - textX - Dims.cardBoxInsetX,
                height: labelHeight + Dims.cardBoxInsetY * 2
            )
            messageLabel.frame = NSRect(
                x: Dims.cardBoxInsetX,
                y: Dims.cardBoxInsetY,
                width: innerWidth,
                height: labelHeight
            )
            y += labelHeight + Dims.cardBoxInsetY * 2 + Dims.cardGap
        }
        let retryWidth = retry.intrinsicContentSize.width
        retry.frame = NSRect(x: textX, y: y, width: retryWidth, height: Dims.cardButtonHeight)
        showFolder.frame = NSRect(
            x: textX + retryWidth + DesignTokens.Space.s6,
            y: y,
            width: showFolder.intrinsicContentSize.width,
            height: Dims.cardButtonHeight
        )
    }
}
