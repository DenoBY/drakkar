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
    /// A child workspace sits one step in: `padding-left: 30px` against 10
    /// (`Main.dc.html`, "Агенты создают воркспейсы").
    static let childIndent: CGFloat = 20
    /// "by claude" sits 6 after the name or its chip (`gap: 6px`).
    static let byAgentGap: CGFloat = 6
    /// A child that lives only in another project is dimmed (`opacity: .55`).
    static let elsewhereOpacity: CGFloat = 0.55
    /// Its project tag in place of the counts: `height: 20px; padding: 0 6px`.
    static let tagHeight: CGFloat = 20
    static let tagPadding: CGFloat = 6
    /// A row with links on a third line (a missing workspace): `padding: 4px 0`, the name on an 18-point
    /// line, 2 between the note and the links.
    static let blockPadding: CGFloat = 4
    static let nameLine: CGFloat = 18
    static let linksGap: CGFloat = 2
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
    /// The `⇄ frontend +48 −6` chip after the name: the other half of a linked workspace.
    var link: LinkChipContent?
    /// How many steps the row sits in: 1 for a child workspace, 2 for its child.
    var depth = 0
    /// "by claude" after the name: an agent asked for the workspace.
    var byAgent = false
    /// The project a child lives in when it is only there: dimmed, a tag in place of the counts.
    var elsewhere: String?
    /// `▬ 81%` on a line under the note: a claude of the row has half its context window or more in use.
    var context: ContextMeter?

    /// How far in the rows under a workspace at `depth` sit: as far as its own dot.
    static func indent(ofDepth depth: Int) -> CGFloat {
        CGFloat(depth) * RowMetrics.childIndent
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint && lhs.ringColor == rhs.ringColor
            && lhs.isLocked == rhs.isLocked && lhs.link == rhs.link && lhs.depth == rhs.depth
            && lhs.byAgent == rhs.byAgent && lhs.elsewhere == rhs.elsewhere && lhs.context == rhs.context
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
    /// The press began on this row as a single click; see `mouseDown(with:)`.
    private var isPressed = false
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chip = DiffStatChip()
    private let lock = IconView(.lock, size: WorktreeRowMetrics.lockSize)
    private let linkChip = LinkChip()
    private let byAgent = TextLabel("by claude", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let projectTag = ProjectTag()
    private let contextMeter = ContextMeterView()
    /// Links on a line of their own under the note, in the name's column.
    private let links = RowActionsView(indent: WorktreeRowMetrics.workspaceActionIndent)
    private var content: WorkspaceRowContent?
    /// The row's menu is open under it (a click on a row without tabs): the row looks selected.
    var isMenuOpen = false {
        didSet { if isMenuOpen != oldValue { applySelection() } }
    }

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        chip.onPress = { [weak self] in self?.onReview?() }
        lock.isHidden = true
        linkChip.isHidden = true
        byAgent.isHidden = true
        projectTag.isHidden = true
        contextMeter.isHidden = true
        links.isHidden = true
        [dot, name, note, chip, lock, linkChip, byAgent, projectTag, contextMeter, links].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The row's height: one line taller while it shows the context meter.
    var height: CGFloat {
        Metrics.workspaceRowHeight + (content?.context == nil ? 0 : RowMetrics.noteHeight)
    }

    /// The row's height at `width`: with links, the name, the note and the links wrapped at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard !links.isHidden else { return height }
        typealias Dims = RowMetrics
        return Dims.blockPadding + Dims.nameLine + Dims.noteHeight + Dims.linksGap + links.height(forWidth: width)
    }

    /// Shows links on a third line under the note, as Forget · Show where it was of a missing
    /// workspace; none hides the line.
    func showLinks(_ actions: [RowAction]) {
        let isHidden = actions.isEmpty
        if links.isHidden != isHidden { needsLayout = true }
        links.isHidden = isHidden
        links.show(actions)
    }

    /// Cuts a long note in the middle instead of at its end.
    func truncatesNoteInMiddle() {
        note.lineBreakMode = .byTruncatingMiddle
    }

    func show(_ content: WorkspaceRowContent) {
        guard content != self.content else { return }
        self.content = content
        dot.style = content.status
        dot.ringColor = content.ringColor
        lock.isHidden = !content.isLocked
        linkChip.isHidden = content.link == nil
        if let link = content.link { linkChip.show(link) }
        byAgent.isHidden = !content.byAgent
        name.stringValue = content.name
        note.stringValue = content.note
        note.color = content.noteColor
        contextMeter.isHidden = content.context == nil
        if let context = content.context { contextMeter.show(context) }
        applySelection()
        projectTag.isHidden = content.elsewhere == nil
        projectTag.text = content.elsewhere ?? ""
        alphaValue = content.elsewhere == nil ? 1 : RowMetrics.elsewhereOpacity
        chip.isHidden = content.diff == nil || content.elsewhere != nil
        if let diff = content.diff {
            chip.show(additions: diff.additions, deletions: diff.deletions, muted: content.isCurrent)
        }
        toolTip = content.hint
        needsLayout = true
    }

    /// Shows `event`, one the user has not seen, on the dot after ``show(_:)``: its colour over the
    /// rolled-up status, in a ring; `nil` shows the content's dot.
    func showUnseen(_ event: AgentStatus?) {
        dot.style = event?.dotStyle ?? content?.status ?? .hidden
        dot.showsUnseenRing = event != nil
    }

    private func applySelection() {
        let isSelected = content?.isCurrent == true || isMenuOpen
        name.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        background = isSelected ? Theme.Color.surfaceSelected : nil
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let height = bounds.height
        let dotSize = Metrics.dotLarge
        let indent = CGFloat(content?.depth ?? 0) * Dims.childIndent
        let hasLinks = !links.isHidden
        // With links the dot stays on the name's line, not in the middle of the block.
        let dotY = hasLinks ? Dims.blockPadding + (Dims.nameLine - dotSize) / 2 : (height - dotSize) / 2
        dot.frame = NSRect(x: indent + Dims.padding, y: dotY, width: dotSize, height: dotSize)
        var right = bounds.width - DesignTokens.Space.s8
        for view in [chip, projectTag] as [NSView] where !view.isHidden {
            let isTag = view === projectTag
            let width = isTag ? projectTag.fittingWidth : chip.fittingSize.width
            let viewHeight = isTag ? Dims.tagHeight : Dims.chipHeight
            view.frame = NSRect(x: right - width, y: (height - viewHeight) / 2, width: width, height: viewHeight)
            right -= width + DesignTokens.Space.s6
        }
        let textX = indent + Dims.padding * 2 + Dims.dotGap
        let textWidth = max(0, right - textX)
        let nameHeight = name.fittingSize.height
        let noteHeight = Dims.noteHeight
        let meterHeight = contextMeter.isHidden ? 0 : noteHeight
        let top =
            hasLinks
            ? Dims.blockPadding + (Dims.nameLine - nameHeight) / 2
            : (height - nameHeight - noteHeight - meterHeight) / 2
        // What follows the name on its line, each with the gap before it.
        typealias Worktree = WorktreeRowMetrics
        typealias Chip = LinkChipMetrics
        var after: [AfterName] = []
        if !lock.isHidden {
            let size = NSSize(width: Worktree.lockSize, height: Worktree.lockSize)
            after.append(AfterName(lock, gap: Worktree.lockGap, size: size))
        }
        if !linkChip.isHidden {
            let size = NSSize(width: linkChip.fittingWidth, height: Chip.height)
            after.append(AfterName(linkChip, gap: Chip.nameGap, size: size))
        }
        if !byAgent.isHidden {
            let others = after.reduce(0) { $0 + $1.gap + $1.size.width }
            let width = byAgent.fittingWidth
            if ByAgentFit.keeps(
                name: name.fittingWidth,
                others: others,
                byAgent: Dims.byAgentGap + width,
                available: textWidth
            ) {
                after.append(AfterName(byAgent, gap: Dims.byAgentGap, size: NSSize(width: width, height: nameHeight)))
            } else {
                byAgent.frame = .zero
            }
        }
        let trailing = after.reduce(0) { $0 + $1.gap + $1.size.width }
        let nameWidth = after.isEmpty ? textWidth : min(name.fittingWidth, max(0, textWidth - trailing))
        var x = textX + nameWidth
        for item in after {
            x += item.gap
            let width = min(item.size.width, max(0, textX + textWidth - x))
            let itemHeight = item.size.height
            item.view.frame = NSRect(x: x, y: top + (nameHeight - itemHeight) / 2, width: width, height: itemHeight)
            x += width
        }
        name.frame = NSRect(x: textX, y: top, width: nameWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: noteHeight)
        if hasLinks {
            links.depthIndent = indent
            let linksY = Dims.blockPadding + Dims.nameLine + noteHeight + Dims.linksGap
            links.frame = NSRect(x: 0, y: linksY, width: bounds.width, height: links.height(forWidth: bounds.width))
        }
        if !contextMeter.isHidden {
            // Its own line under the note, the bar lined up with the note's text; no wider than it
            // reads, so its tooltip shows on the meter only.
            let inset = ContextMeterMetrics.labelInset
            contextMeter.frame = NSRect(
                x: textX + inset,
                y: top + nameHeight + noteHeight,
                width: min(contextMeter.fittingWidth, max(0, textWidth - inset)),
                height: meterHeight
            )
        }
    }

    override package func mouseUp(with event: NSEvent) {
        let isClick = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if isClick { onOpen?() }
    }

    override package func isAccessibilityElement() -> Bool { true }

    override package func accessibilityRole() -> NSAccessibility.Role? { .button }

    /// The row's name, as it reads.
    override package func accessibilityLabel() -> String? { name.stringValue }

    /// True for the lit row: its tab is the one in front.
    override package func isAccessibilitySelected() -> Bool { content?.isCurrent == true }

    /// Opens the row, as a click does.
    override package func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    // Only a press that starts here as a single click opens the row. A double-click on a picker
    // row or Welcome's Open opens the project on its first click; the second one lands on this
    // project's rows, drawn under the pointer meanwhile, and opened a tab nobody asked for.
    // ⌃-click is a right click on the Mac: it opens the menu instead.
    override package func mouseDown(with event: NSEvent) {
        let isMenuClick = event.modifierFlags.contains(.control)
        isPressed = event.clickCount == 1 && !isMenuClick
        if isMenuClick { rightMouseDown(with: event) }
    }

    override package func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

/// Whether "by claude" keeps its place after a workspace's name; `28 clean ·` before Clean up follows
/// the same rule.
package enum ByAgentFit {
    /// True while the whole name fits with everything after it; a narrow sidebar drops "by claude"
    /// before the name is cut, as the row's tooltip says who created it.
    ///
    /// - Parameters:
    ///   - name: Width of the whole name.
    ///   - others: The lock and the `⇄` chip, with their gaps.
    ///   - byAgent: "by claude" with its gap.
    ///   - available: Width of the name's line.
    /// - Returns: False when "by claude" has to go for the name to show whole.
    package static func keeps(name: CGFloat, others: CGFloat, byAgent: CGFloat, available: CGFloat) -> Bool {
        name + others + byAgent <= available
    }
}

/// Something on the name's line after it: the lock, the `⇄` chip, "by claude".
private struct AfterName {
    let view: NSView
    /// The space before it.
    let gap: CGFloat
    let size: NSSize

    init(_ view: NSView, gap: CGFloat, size: NSSize) {
        self.view = view
        self.gap = gap
        self.size = size
    }
}

/// The project a child workspace lives in, in place of its counts: `frontend`.
private final class ProjectTag: Surface {
    private let label = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    var text = "" {
        didSet {
            label.stringValue = text
            needsLayout = true
        }
    }

    init() {
        super.init(background: Theme.Color.surfacePressed, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        label.fittingWidth + RowMetrics.tagPadding * 2
    }

    override func layout() {
        super.layout()
        place(label, x: RowMetrics.tagPadding, height: bounds.height, width: bounds.width - RowMetrics.tagPadding * 2)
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

/// A row that stands under a workspace and moves in with it when that workspace is a child.
@MainActor
protocol DepthIndented: AnyObject {
    /// The indent of the workspace above, ``WorkspaceRowContent/indent(ofDepth:)``.
    var depthIndent: CGFloat { get set }
}

/// A tab row under YOUR BRANCH: `❯ shell  2 panes`, `✻ claude  ▬ 53%  ● working`.
package final class TabRowView: Surface, DepthIndented {
    var onOpen: (() -> Void)?
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.textMuted)
    private let name = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    private let trailing = StatusWordView(diameter: Metrics.dotMedium)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// The tab's context meter, before the status word.
    private let contextMeter = ContextMeterView()
    private var countText = ""
    private var shortCountText = ""

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        glyph.alignment = .center
        showsPointingHand = true
        contextMeter.isHidden = true
        [glyph, name, trailing, count, contextMeter].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `tab` named `title`; `context` is its meter, `nil` under 50%; `unseen`, an event of its
    /// agent the user has not seen, rings the dot in its colour.
    func show(tab: TabModel, title: String, isCurrent: Bool, context: ContextMeter?, unseen: AgentStatus? = nil) {
        contextMeter.isHidden = context == nil
        if let context { contextMeter.show(context) }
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
            trailing.show(status, word: pane.statusWord, color: color, unseen: unseen)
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
        let tabIndent = depthIndent + Dims.tabIndent
        place(glyph, x: tabIndent, height: height, width: Dims.glyphWidth)
        var right = bounds.width - DesignTokens.Space.s10
        if !trailing.isHidden {
            let width = trailing.intrinsicContentSize.width
            trailing.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + DesignTokens.Space.s8
        }
        // The meter and the status keep their place in a narrow sidebar: the count and the name give way.
        if !contextMeter.isHidden {
            let width = contextMeter.fittingWidth
            let meterHeight = ContextMeterMetrics.height
            contextMeter.frame = NSRect(
                x: right - width,
                y: (height - meterHeight) / 2,
                width: width,
                height: meterHeight
            )
            right -= width + DesignTokens.Space.s8
        }
        let nameX = tabIndent + Dims.glyphWidth + DesignTokens.Space.s8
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
package final class WorkspaceRenameRow: Surface, DepthIndented {
    let field: InlineRenameField
    private let dot: StatusDotView
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }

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

    private var textX: CGFloat { depthIndent + RowMetrics.padding * 2 + RowMetrics.dotGap }

    func height(forWidth width: CGFloat) -> CGFloat {
        RowMetrics.renameTop + field.height(forWidth: width - textX - RowMetrics.padding) + RowMetrics.renameBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        let dotSize = Metrics.dotLarge
        dot.frame = NSRect(
            x: depthIndent + Dims.padding,
            y: Dims.renameTop + Dims.renameDotTop,
            width: dotSize,
            height: dotSize
        )
        field.frame = NSRect(
            x: textX - Dims.renameFieldPull,
            y: Dims.renameTop,
            width: bounds.width - textX - Dims.padding + Dims.renameFieldPull,
            height: bounds.height - Dims.renameTop - Dims.renameBottom
        )
    }
}
