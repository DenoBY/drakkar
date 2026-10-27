import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the sidebar rows under YOUR BRANCH and WORKSPACES.
private enum RowMetrics {
    /// Left padding of a row and the dot's column (`grid-template-columns: 10px …; padding-left: 10px`).
    static let padding = Scale.length(10)
    /// Gap between the dot column and the text.
    static let dotGap = Scale.length(10)
    /// The `+a −d` chip.
    static let chipHeight = Scale.length(24)
    static let noteHeight = Scale.length(16)
    /// The rename row: padding `6px 10px 8px`, the field pulled left onto the text column.
    static let renameTop = Scale.length(6)
    static let renameBottom = Scale.length(8)
    static let renameDotTop = Scale.length(8)
    static let renameFieldPull = Scale.length(7)
    /// A child workspace sits one step in: `padding-left: 30px` against 10.
    static let childIndent = Scale.length(20)
    /// A child that lives only in another project is dimmed (`opacity: .55`).
    static let elsewhereOpacity: CGFloat = 0.55
    /// Its project tag in place of the counts: `height: 20px; padding: 0 6px`.
    static let tagHeight = Scale.length(20)
    static let tagPadding = Scale.length(6)
    /// A row with links on a third line (a missing workspace): `padding: 4px 0`, the name on an 18-point
    /// line, 2 between the note and the links.
    static let blockPadding = Scale.length(4)
    static let nameLine = Scale.length(18)
    static let linksGap = Scale.length(2)
    /// The × that stops a running setup, in place of the chip: 22 square, a 12-point icon.
    static let stopButton: CGFloat = 22
    static let stopIcon: CGFloat = 12
    /// A project's label after the note of a workspace of several repositories: `height: 16px; padding: 0 5px`,
    /// 4 apart, 8 after the note.
    static let projectLabelHeight = Scale.length(16)
    static let projectLabelPadding = Scale.length(5)
    static let projectLabelGap = Scale.length(4)
    static let projectLabelsGap = Scale.length(8)
}

/// The grid of the rows under a workspace or main: tabs, `⑂ N agent worktrees` and copies.
///
/// Left: a row of level L has a 10-point chevron slot and a 6-point gap (empty without a chevron), the
/// icon in a 14-point column, a gap of 8, then the name; each level is 16 further in. Right: one status
/// column 64 wide ending 10 from the edge, the dot at its start and the word after it, counts before it.
package enum SidebarGridMetrics {
    /// How far each level sits in from the one above.
    package static let levelStep = Scale.length(16)
    /// Where the chevron slot of level 1 starts: tabs and the group under a workspace or main.
    static let firstLevel = Scale.length(14)
    static let chevronSlot: CGFloat = 10
    static let iconColumn = Scale.length(14)
    /// Between the icon column and the name.
    static let nameGap = Scale.length(8)
    /// The status column: `min-width: 64px`, 10 from the row's right edge.
    package static let statusColumn = Scale.length(64)
    package static let rightPadding = Scale.length(10)
    /// Between the dot and the word.
    static let dotGap = Scale.length(6)
    /// Between `+N −M` and the dot.
    static let countsGap = Scale.length(8)

    /// Left edge of the chevron slot of a row at `level`, 1 for a tab.
    static func chevronX(level: Int) -> CGFloat {
        firstLevel + CGFloat(level - 1) * levelStep
    }

    /// Left edge of the icon column of a row at `level`: 30, 46, 62.
    static func iconX(level: Int) -> CGFloat {
        chevronX(level: level) + levelStep
    }

    /// Left edge of the name of a row at `level`: 52, 68, 84.
    static func nameX(level: Int) -> CGFloat {
        iconX(level: level) + iconColumn + nameGap
    }

    /// Width of the status column around a dot and its word `content` wide: 64, or wider for a word
    /// that does not fit, which moves only that row's dot left.
    static func statusWidth(_ content: CGFloat) -> CGFloat {
        max(statusColumn, content)
    }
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
    /// The project a child lives in when it is only there: dimmed, a tag in place of the counts.
    var elsewhere: String?
    /// `▬ 81%` on a line under the note: a claude of the row has half its context window or more in use.
    var context: ContextMeter?
    /// The first line of the setup a × on the right stops while it runs; `nil` hides the ×.
    var runningSetup: String?
    /// The labels of a workspace of several repositories after the note: `api  web  +1`.
    var projects: GroupRowProjects?

    /// How far in the rows under a workspace at `depth` sit: as far as its own dot.
    static func indent(ofDepth depth: Int) -> CGFloat {
        CGFloat(depth) * RowMetrics.childIndent
    }

    /// Left edge of the name and the note in a row at depth 0, past the padding, the dot's column and
    /// the gap: the links under the row start here too, so both take this one sum of scaled lengths.
    static let textX = RowMetrics.padding * 2 + RowMetrics.dotGap

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint && lhs.ringColor == rhs.ringColor
            && lhs.isLocked == rhs.isLocked && lhs.link == rhs.link && lhs.depth == rhs.depth
            && lhs.elsewhere == rhs.elsewhere && lhs.context == rhs.context && lhs.runningSetup == rhs.runningSetup
            && lhs.projects == rhs.projects
    }
}

/// A row of YOUR BRANCH or WORKSPACES: dot, name, note, `+a −d` chip, or × while its setup runs; the menu
/// opens on right-click.
package final class WorkspaceRowView: Surface {
    var onOpen: (() -> Void)?
    var onReview: (() -> Void)?
    /// Stops the setup the row's × shows running.
    var onStopSetup: (() -> Void)?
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
    private let stopSetup = ChromeButton(icon: .close, style: .tabClose)
    private let lock = IconView(.lock, size: WorktreeRowMetrics.lockSize)
    private let linkChip = LinkChip()
    private let projectTag = ProjectTag()
    private let contextMeter = ContextMeterView()
    /// Links on a line of their own under the note, in the name's column.
    private let links = RowActionsView(indent: WorktreeRowMetrics.workspaceActionIndent)
    /// The project labels after the note and the `+N` of those not shown.
    private var projectLabels: [ProjectLabel] = []
    private let moreProjects = TextLabel("", style: DesignTokens.Text.monoTiny, color: Theme.Color.textMuted)
    private var content: WorkspaceRowContent?
    /// The row's menu is open under it (a click on a row without tabs): the row looks selected.
    var isMenuOpen = false {
        didSet { if isMenuOpen != oldValue { applySelection() } }
    }

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        chip.onPress = { [weak self] in self?.onReview?() }
        stopSetup.iconSize = RowMetrics.stopIcon
        stopSetup.setAccessibilityLabel("Stop setup")
        stopSetup.onPress = { [weak self] in self?.onStopSetup?() }
        stopSetup.isHidden = true
        lock.isHidden = true
        linkChip.isHidden = true
        projectTag.isHidden = true
        contextMeter.isHidden = true
        links.isHidden = true
        moreProjects.isHidden = true
        [dot, name, note, chip, stopSetup, lock, linkChip, projectTag, contextMeter, links, moreProjects]
            .forEach(addSubview)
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
            chip.show(additions: diff.additions, deletions: diff.deletions)
        }
        stopSetup.isHidden = content.runningSetup == nil
        stopSetup.toolTip = content.runningSetup.map { $0.isEmpty ? "Stop setup" : "Stop setup · \($0)" }
        showProjects(content.projects)
        toolTip = content.hint
        needsLayout = true
    }

    /// Shows the labels of `projects` after the note, none for `nil`.
    private func showProjects(_ projects: GroupRowProjects?) {
        let names = projects?.shown ?? []
        if projectLabels.map(\.text) != names {
            projectLabels.forEach { $0.removeFromSuperview() }
            projectLabels = names.map(ProjectLabel.init)
            projectLabels.forEach(addSubview)
        }
        let more = projects?.more ?? 0
        moreProjects.stringValue = more > 0 ? "+\(more)" : ""
        moreProjects.isHidden = more == 0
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
        for view in [stopSetup, chip, projectTag] as [NSView] where !view.isHidden {
            let width: CGFloat
            let viewHeight: CGFloat
            switch view {
            case projectTag: (width, viewHeight) = (projectTag.fittingWidth, Dims.tagHeight)
            case stopSetup: (width, viewHeight) = (Dims.stopButton, Dims.stopButton)
            default: (width, viewHeight) = (chip.fittingSize.width, Dims.chipHeight)
            }
            view.frame = NSRect(x: right - width, y: (height - viewHeight) / 2, width: width, height: viewHeight)
            right -= width + DesignTokens.Space.s6
        }
        let textX = indent + WorkspaceRowContent.textX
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
        layoutNote(x: textX, y: top + nameHeight, width: textWidth, height: noteHeight)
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

    /// Lays out the note's line: the note, then the project labels and `+N`.
    ///
    /// A label that does not fit joins the `+N` count: labels go from the last one, `+N` stays while it
    /// fits itself.
    private func layoutNote(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        typealias Dims = RowMetrics
        let counted = content?.projects?.more ?? 0
        guard !projectLabels.isEmpty || counted > 0 else {
            note.frame = NSRect(x: x, y: y, width: width, height: height)
            return
        }
        let noteWidth = note.stringValue.isEmpty ? 0 : min(note.fittingWidth, width)
        note.frame = NSRect(x: x, y: y, width: noteWidth, height: height)
        let start = x + noteWidth + (noteWidth > 0 ? Dims.projectLabelsGap : 0)
        let end = x + width
        let widths = projectLabels.map(\.fittingWidth)
        var kept = widths.count
        while kept > 0, start + labelsWidth(widths, kept: kept, more: counted + widths.count - kept) > end {
            kept -= 1
        }
        let more = counted + widths.count - kept
        moreProjects.stringValue = more > 0 ? "+\(more)" : ""
        var next = start
        for (index, label) in projectLabels.enumerated() {
            label.isHidden = index >= kept
            let top = y + (height - Dims.projectLabelHeight) / 2
            label.frame = NSRect(x: next, y: top, width: widths[index], height: Dims.projectLabelHeight)
            if index < kept { next += widths[index] + Dims.projectLabelGap }
        }
        let moreWidth = moreProjects.fittingWidth
        moreProjects.isHidden = more == 0 || next + moreWidth > end
        moreProjects.frame = NSRect(x: next, y: y, width: moreWidth, height: height)
    }

    /// Width of the first `kept` labels of `widths` with the `+N` of `more` after them.
    private func labelsWidth(_ widths: [CGFloat], kept: Int, more: Int) -> CGFloat {
        typealias Dims = RowMetrics
        let labels = widths.prefix(kept).reduce(0) { $0 + $1 + Dims.projectLabelGap }
        guard more > 0 else { return labels - Dims.projectLabelGap }
        moreProjects.stringValue = "+\(more)"
        return labels + moreProjects.fittingWidth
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

/// Whether a row's optional text, such as `28 clean ·` before Clean up, keeps its place.
package enum OptionalTextFit {
    /// True while the whole name fits with everything after it; a narrow sidebar drops the optional
    /// text before the name is cut.
    ///
    /// - Parameters:
    ///   - name: Width of the whole name.
    ///   - others: What stays on the line besides the name, with its gaps.
    ///   - optional: The optional text with its gap.
    ///   - available: Width of the name's line.
    /// - Returns: False when the optional text has to go for the name to show whole.
    package static func keeps(name: CGFloat, others: CGFloat, optional: CGFloat, available: CGFloat) -> Bool {
        name + others + optional <= available
    }
}

/// Something on the name's line after it: the lock, the `⇄` chip.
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

/// A project of a workspace of several repositories after its row's note: `api`, outlined.
private final class ProjectLabel: Surface {
    private let label = TextLabel("", style: DesignTokens.Text.monoTiny, color: Theme.Color.textMuted)

    var text: String { label.stringValue }

    init(_ text: String) {
        label.stringValue = text
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        label.fittingWidth + RowMetrics.projectLabelPadding * 2
    }

    override func layout() {
        super.layout()
        let padding = RowMetrics.projectLabelPadding
        place(label, x: padding, height: bounds.height, width: bounds.width - padding * 2)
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
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Grid = SidebarGridMetrics
        let height = bounds.height
        place(glyph, x: depthIndent + Grid.iconX(level: 1), height: height, width: Grid.iconColumn)
        let gap = DesignTokens.Space.s8
        let hasStatus = !trailing.isHidden
        var right = bounds.width - Grid.rightPadding
        if hasStatus {
            // The dot starts the status column, so the dots of tabs and copies stand one under another.
            let width = Grid.statusWidth(trailing.intrinsicContentSize.width)
            trailing.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + Grid.countsGap
        }
        // The meter and the status keep their place in a narrow sidebar: the count and the name give way.
        let meterWidth = contextMeter.isHidden ? 0 : contextMeter.fittingWidth + gap
        let nameX = depthIndent + Grid.nameX(level: 1)
        count.isHidden = true
        if !countText.isEmpty {
            // "2 panes" stands 8 before the dot, as `+N −M` on a copy's row; without a status it is the
            // word of the status column, where `working` starts after the dot.
            let dotSlot = Metrics.dotMedium + Grid.dotGap
            func taken(_ width: CGFloat) -> CGFloat {
                hasStatus ? width + gap : Grid.statusWidth(dotSlot + width) + gap
            }
            let probe = TextLabel(String(name.stringValue.prefix(3)), font: Typography.row, color: Theme.Color.textBody)
            count.stringValue = countText
            let full = count.fittingWidth
            count.stringValue = shortCountText
            let short = count.fittingWidth
            let fit = CountFit.choose(
                available: right - meterWidth - nameX,
                name: name.fittingWidth,
                minName: probe.fittingWidth,
                full: taken(full),
                short: taken(short)
            )
            if fit != .hidden {
                let width = fit == .full ? full : short
                count.stringValue = fit == .full ? countText : shortCountText
                let x = hasStatus ? right - width : right - Grid.statusWidth(dotSlot + width) + dotSlot
                place(count, x: x, height: height, width: width)
                count.isHidden = false
                right -= taken(width)
            }
        }
        if !contextMeter.isHidden {
            let width = contextMeter.fittingWidth
            let meterHeight = ContextMeterMetrics.height
            contextMeter.frame = NSRect(
                x: right - width,
                y: (height - meterHeight) / 2,
                width: width,
                height: meterHeight
            )
            right -= meterWidth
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

    private var textX: CGFloat { depthIndent + WorkspaceRowContent.textX }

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
