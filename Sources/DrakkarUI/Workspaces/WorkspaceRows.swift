import AppKit
import DrakkarCore
import DrakkarState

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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint
    }
}

/// A row of YOUR BRANCH or WORKSPACES: dot, name, note, `+a −d` chip, `…` on hover.
package final class WorkspaceRowView: Surface {
    var onOpen: (() -> Void)?
    var onReview: (() -> Void)?
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    /// Keeps `…` visible while the row's menu is open.
    var isMenuOpen = false {
        didSet { updateMore() }
    }
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chip = DiffStatChip()
    private let more = ChromeButton(icon: .more, style: .toolbar)
    private var hovering = false
    private var content: WorkspaceRowContent?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        more.iconSize = 14
        more.toolTip = "Actions · or right-click the row"
        more.textColor = Theme.Color.textBody
        more.onPress = { [weak self] in
            guard let self else { return }
            let frame = self.more.convert(self.more.bounds, to: nil)
            self.onMenu?(NSPoint(x: frame.minX - 200, y: frame.minY - 2))
        }
        chip.onPress = { [weak self] in self?.onReview?() }
        [dot, name, note, chip, more].forEach(addSubview)
        updateMore()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: WorkspaceRowContent) {
        guard content != self.content else { return }
        self.content = content
        dot.style = content.status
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

    private func updateMore() {
        more.isHidden = !(hovering || isMenuOpen)
        more.isOn = isMenuOpen
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        dot.frame = NSRect(x: 10, y: (height - 8) / 2, width: 8, height: 8)
        var right = bounds.width - DesignTokens.Space.s8
        if !more.isHidden {
            more.frame = NSRect(x: right - 24, y: (height - 24) / 2, width: 24, height: 24)
            right -= 24 + DesignTokens.Space.s2
        }
        if !chip.isHidden {
            let width = chip.fittingSize.width
            chip.frame = NSRect(x: right - width, y: (height - 24) / 2, width: width, height: 24)
            right -= width + DesignTokens.Space.s6
        }
        let textX: CGFloat = 10 + 10 + 10
        let textWidth = max(0, right - textX)
        let nameHeight = name.fittingSize.height
        let noteHeight: CGFloat = 16
        let top = (height - nameHeight - noteHeight) / 2
        name.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: noteHeight)
    }

    override package func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    override package func mouseEntered(with event: NSEvent) {
        hovering = true
        updateMore()
    }

    override package func mouseExited(with event: NSEvent) {
        hovering = false
        updateMore()
    }

    override package func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    override package func mouseDown(with event: NSEvent) {}

    override package func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

/// A tab row under YOUR BRANCH: `❯ shell  2 panes`, `✻ claude  ● working`.
package final class TabRowView: Surface {
    var onOpen: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.textMuted)
    private let name = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    private let trailing = StatusWordView(diameter: Metrics.dotMedium)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        glyph.alignment = .center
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
        if let pane = tab.agentPane {
            trailing.isHidden = false
            count.isHidden = true
            let status = pane.displayStatus
            let color =
                status.isFailure ? Theme.Color.textBody : (isCurrent ? Theme.Color.textBody : Theme.Color.textMuted)
            trailing.show(status, word: pane.statusWord, color: color)
        } else {
            trailing.isHidden = true
            let panes = tab.orderedPanes.count
            count.stringValue = panes > 1 ? "\(panes) panes" : ""
            count.isHidden = false
        }
        toolTip = tab.isOpen ? nil : "No tab open · click to open"
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        place(glyph, x: 30, height: height, width: 14)
        var right = bounds.width - DesignTokens.Space.s10
        if !trailing.isHidden {
            let width = trailing.intrinsicContentSize.width
            trailing.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + DesignTokens.Space.s8
        } else if !count.stringValue.isEmpty {
            let width = count.fittingWidth
            place(count, x: right - width, height: height, width: width)
            right -= width + DesignTokens.Space.s8
        }
        place(name, x: 30 + 14 + DesignTokens.Space.s8, height: height, width: max(0, right - 52))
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

    func height(forWidth width: CGFloat) -> CGFloat {
        6 + field.height(forWidth: width - 30 - 10) + 8
    }

    override package func layout() {
        super.layout()
        dot.frame = NSRect(x: 10, y: 6 + 8, width: 8, height: 8)
        field.frame = NSRect(x: 30 - 7, y: 6, width: bounds.width - 30 - 10 + 7, height: bounds.height - 14)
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
        close.iconSize = 12
        close.toolTip = "Dismiss"
        retry.textFont = DesignTokens.Text.title.resized(to: 12)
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

    private var textX: CGFloat { 10 + 8 + 10 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = width - textX - 6 - 22 - 10
        var height = 8 + 18 + explanation.fittingHeight(width: textWidth) + 8
        if let messageLabel {
            height += messageLabel.fittingHeight(width: width - textX - 4 - 16) + 12 + 8
        }
        return height + 26 + 10
    }

    override package func layout() {
        super.layout()
        let width = bounds.width
        dot.frame = NSRect(x: 10, y: 8 + 5, width: 8, height: 8)
        close.frame = NSRect(x: width - 6 - 22, y: 8, width: 22, height: 22)
        let textWidth = width - textX - 6 - 22 - 10
        title.frame = NSRect(x: textX, y: 8, width: textWidth, height: 18)
        let explanationHeight = explanation.fittingHeight(width: textWidth)
        explanation.frame = NSRect(x: textX, y: 26, width: textWidth, height: explanationHeight)
        var y = 26 + explanationHeight + 8
        if let message, let messageLabel {
            let innerWidth = width - textX - 4 - 16
            let labelHeight = messageLabel.fittingHeight(width: innerWidth)
            message.frame = NSRect(x: textX, y: y, width: width - textX - 8, height: labelHeight + 12)
            messageLabel.frame = NSRect(x: 8, y: 6, width: innerWidth, height: labelHeight)
            y += labelHeight + 12 + 8
        }
        let retryWidth = retry.intrinsicContentSize.width
        retry.frame = NSRect(x: textX, y: y, width: retryWidth, height: 26)
        showFolder.frame = NSRect(
            x: textX + retryWidth + DesignTokens.Space.s6,
            y: y,
            width: showFolder.intrinsicContentSize.width,
            height: 26
        )
    }
}
