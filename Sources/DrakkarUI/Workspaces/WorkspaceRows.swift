import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the sidebar rows, from the YOUR BRANCH and WORKSPACES rows of `Main.dc.html`.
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
    /// The `⇄ frontend` chip after the name: the other project of a linked workspace.
    var link: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint && lhs.ringColor == rhs.ringColor
            && lhs.isLocked == rhs.isLocked && lhs.link == rhs.link
    }
}

/// A row of YOUR BRANCH or WORKSPACES: dot, name, note, `+a −d` chip; the menu opens on right-click.
package final class WorkspaceRowView: Surface {
    var onOpen: (() -> Void)?
    var onReview: (() -> Void)?
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    /// Opens the other project of a linked workspace, from the `⇄` chip.
    var onLink: (() -> Void)? {
        didSet { linkChip.onPress = onLink }
    }
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chip = DiffStatChip()
    private let lock = IconView(.lock, size: WorktreeRowMetrics.lockSize)
    private let linkChip = LinkChip()
    private var content: WorkspaceRowContent?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        chip.onPress = { [weak self] in self?.onReview?() }
        lock.isHidden = true
        linkChip.isHidden = true
        [dot, name, note, chip, lock, linkChip].forEach(addSubview)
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
        linkChip.isHidden = content.link == nil
        if let link = content.link { linkChip.show(project: link) }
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
        if !linkChip.isHidden {
            typealias Chip = LinkChipMetrics
            let chipWidth = linkChip.fittingWidth
            nameWidth = min(name.fittingWidth, max(0, textWidth - Chip.nameGap - chipWidth))
            linkChip.frame = NSRect(
                x: textX + nameWidth + Chip.nameGap,
                y: top + (nameHeight - Chip.height) / 2,
                width: min(chipWidth, max(0, textWidth - nameWidth - Chip.nameGap)),
                height: Chip.height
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
