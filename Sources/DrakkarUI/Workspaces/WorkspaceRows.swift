import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the sidebar rows under YOUR BRANCH and WORKSPACES.
private enum RowMetrics {
    /// Left edge of the dot's column, 14 from the row's highlight: room for the unseen ring.
    static let dotX: CGFloat = DesignTokens.Space.s14
    /// The dot's column (`grid-template-columns: 10px …`).
    static let dotColumn: CGFloat = DesignTokens.Space.s10
    /// Gap between the dot column and the text: with the label's own inset, 10 between the ring and the text.
    static let dotGap: CGFloat = DesignTokens.Space.s6
    /// The highlight keeps this off the row's top and bottom: two highlighted rows stand 2 apart.
    static let selectionInset = Scale.length(1)
    /// The `+a −d` chip.
    static let chipHeight: CGFloat = DesignTokens.Size.s24
    static let noteHeight: CGFloat = DesignTokens.Size.s16
    /// The rename row: padding `6px 10px 8px`, the field pulled left onto the text column.
    static let renameTop: CGFloat = DesignTokens.Space.s6
    static let renameBottom: CGFloat = DesignTokens.Space.s8
    static let renameFieldPull: CGFloat = DesignTokens.Space.s7
    /// A child workspace sits one step in: its ring at 30, in the column of its parent's tab glyphs.
    static let childIndent = dotColumn + dotGap
    /// A row with links on a third line (a missing workspace): `padding: 4px 0`, the name on an 18-point
    /// line, 2 between the note and the links.
    static let blockPadding: CGFloat = DesignTokens.Space.s4
    static let nameLine: CGFloat = DesignTokens.Size.s18
    static let linksGap: CGFloat = DesignTokens.Space.s2
    /// The × that stops a running setup, in place of the chip: 22 square, a 12-point icon.
    static let stopButton: CGFloat = 22
    static let stopIcon: CGFloat = 12
    /// A project's label after the note of a workspace of several repositories: `height: 16px; padding: 0 5px`,
    /// 4 apart, 8 after the note.
    static let projectLabelHeight: CGFloat = DesignTokens.Size.s16
    static let projectLabelPadding: CGFloat = DesignTokens.Space.s5
    static let projectLabelGap: CGFloat = DesignTokens.Space.s4
    static let projectLabelsGap: CGFloat = DesignTokens.Space.s8
}

/// The grid of the rows under a workspace or main: tabs, `⑂ N agent worktrees` and copies.
///
/// Left: a row of level L has the icon in a 14-point column, a gap of 3, then the name; each level is 17
/// further in, so a level's icon stands under its parent's text, level 1's under the workspace's. The group's
/// 10-point chevron ends 5 before the icon, so under a tab its centre stands under the centre of the tab's glyph.
/// Right: the dot ends 10 from the edge, so the dots of all rows stand in one column; a word stands 6 before
/// the dot (a row without a dot keeps its place empty), everything else 8 before the word or the dot.
package enum SidebarGridMetrics {
    /// How far each level sits in from the one above.
    package static let levelStep = Scale.length(17)
    static let chevronSlot: CGFloat = 10
    /// Between the chevron and the icon column: the chevron's centre then stands under the centre of the icon
    /// one level up (`levelStep − iconColumn / 2 − chevronSlot / 2`).
    static let chevronGap: CGFloat = DesignTokens.Space.s5
    static let iconColumn: CGFloat = DesignTokens.Size.s14
    /// Between the icon column and the name.
    static let nameGap: CGFloat = DesignTokens.Space.s3
    /// The status column's least width, 10 from the row's right edge: the dot alone.
    package static let statusColumn: CGFloat = Metrics.dotMedium
    package static let rightPadding: CGFloat = DesignTokens.Space.s10
    /// Between the dot and the word.
    static let dotGap: CGFloat = DesignTokens.Space.s6
    /// Between `+N −M` and the dot.
    static let countsGap: CGFloat = DesignTokens.Space.s8

    /// Left edge of the chevron slot of a row at `level`, 1 for a tab: 15, 32, 49.
    static func chevronX(level: Int) -> CGFloat {
        iconX(level: level) - (chevronSlot + chevronGap)
    }

    /// Left edge of the icon column of a row at `level`, level 1 under the text of a workspace's row: 30, 47, 64.
    static func iconX(level: Int) -> CGFloat {
        WorkspaceRowContent.textX + CGFloat(level - 1) * levelStep
    }

    /// Left edge of the name of a row at `level`: 47, 64, 81.
    static func nameX(level: Int) -> CGFloat {
        iconX(level: level) + iconColumn + nameGap
    }

    /// Width of the status column around a dot and the word before it, `content` wide: the dot alone at
    /// least; a word widens the column leftwards, the dot keeps its place.
    static func statusWidth(_ content: CGFloat) -> CGFloat {
        max(statusColumn, content)
    }
}

/// What a workspace row shows.
struct WorkspaceRowContent: Equatable {
    var name: String
    var note: String
    var status: DotStyle
    /// The agents' status the dot stands for, which its tooltip names with the event not seen; `nil` for a row of
    /// no agents.
    var agentStatus: AgentStatus?
    var noteColor: RGBA
    var isCurrent: Bool
    /// `nil` hides the `+a −d` chip.
    var diff: (additions: Int, deletions: Int)?
    var hint: String?
    /// Colour of the ring of an idle dot: red for a workspace whose folder is gone.
    var ringColor = Theme.Color.statusIdle
    /// A lock after the name: git keeps a lock on the worktree.
    var isLocked = false
    /// How many steps the row sits in: 1 for a child workspace, 2 for its child.
    var depth = 0
    /// `▬ 81%` before the chip: an agent of the row's one tab has half its context window or more in use.
    var context: ContextMeter?
    /// The first line of the setup a × on the right stops while it runs; `nil` hides the ×.
    var runningSetup: String?
    /// The labels of a workspace of several repositories after the note: `api  web  +1`.
    var projects: GroupRowProjects?
    /// The server the copy lives on, its label after the name; `nil` on this Mac.
    var machine: MachineSummary?
    /// The machine does not answer: the name and the note are grey.
    var isFaint = false

    /// How far in the rows under a workspace at `depth` sit: as far as its own dot.
    static func indent(ofDepth depth: Int) -> CGFloat {
        CGFloat(depth) * RowMetrics.childIndent
    }

    /// Left edge of the name and the note in a row at depth 0, past the padding, the dot's column and
    /// the gap: the links under the row start here too, so both take this one sum of scaled lengths.
    static let textX = RowMetrics.dotX + RowMetrics.dotColumn + RowMetrics.dotGap

    /// Left edge of a depth 0 row's dot; Review's target rows put theirs here too.
    static let dotX = RowMetrics.dotX

    /// Where the centre of a depth 0 row's dot stands: what lines up under the ring in the sidebar uses it.
    static let dotCenterX = RowMetrics.dotX + Metrics.dotLarge / 2

    /// Lines `button` up with the rows: its icon centred under their rings, its title on the line of their text.
    static func alignWithRows(_ button: ChromeButton) {
        let iconX = dotCenterX - button.iconSize / 2
        button.leadingPadding = iconX
        button.iconTitleGap = textX + ContextMeterMetrics.labelInset - iconX - button.iconSize
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.note == rhs.note && lhs.status == rhs.status && lhs.agentStatus == rhs.agentStatus
            && lhs.noteColor == rhs.noteColor
            && lhs.isCurrent == rhs.isCurrent && lhs.diff?.additions == rhs.diff?.additions
            && lhs.diff?.deletions == rhs.diff?.deletions && lhs.hint == rhs.hint && lhs.ringColor == rhs.ringColor
            && lhs.isLocked == rhs.isLocked && lhs.depth == rhs.depth
            && lhs.context == rhs.context && lhs.runningSetup == rhs.runningSetup
            && lhs.projects == rhs.projects && lhs.machine == rhs.machine && lhs.isFaint == rhs.isFaint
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
    /// The tooltip of the `+a −d` chip, with the shortcut of Review.
    var reviewTip: String? {
        get { chip.toolTip }
        set { chip.toolTip = newValue }
    }
    /// The press began on this row as a single click; see `mouseDown(with:)`.
    private var isPressed = false
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    /// The first letters of the name: how much of it the row keeps showing beside the context meter.
    private let nameStart = TextLabel("", font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chip = DiffStatChip()
    private let stopSetup = ChromeButton(icon: .close, style: .tabClose)
    private let lock = IconView(.lock, size: WorktreeRowMetrics.lockSize)
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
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
        // Rows stand edge to edge: a gap between two selected ones keeps their corners apart.
        fillInsetY = RowMetrics.selectionInset
        showsPointingHand = true
        chip.onPress = { [weak self] in self?.onReview?() }
        stopSetup.iconSize = RowMetrics.stopIcon
        stopSetup.setAccessibilityLabel("Stop setup")
        stopSetup.onPress = { [weak self] in self?.onStopSetup?() }
        stopSetup.isHidden = true
        lock.isHidden = true
        machineLabel.isHidden = true
        contextMeter.isHidden = true
        links.isHidden = true
        moreProjects.isHidden = true
        [dot, name, note, chip, stopSetup, lock, machineLabel, contextMeter, links, moreProjects]
            .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The row's height, the same with a note or without one.
    var height: CGFloat { Metrics.workspaceRowHeight }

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
        machineLabel.isHidden = content.machine == nil
        if let machine = content.machine {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
        }
        name.stringValue = content.name
        nameStart.stringValue = String(content.name.prefix(3))
        note.stringValue = content.note
        note.color = content.noteColor
        if let context = content.context { contextMeter.show(context) }
        applySelection()
        chip.isHidden = content.diff == nil
        if let diff = content.diff {
            chip.show(additions: diff.additions, deletions: diff.deletions)
        }
        stopSetup.isHidden = content.runningSetup == nil
        stopSetup.toolTip = content.runningSetup.map { $0.isEmpty ? "Stop setup" : "Stop setup · \($0)" }
        showProjects(content.projects)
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

    /// Shows `event`, one the user has not seen, after ``show(_:)``: a ring of its colour around the dot of
    /// the rolled-up status; `nil` for none.
    func showUnseen(_ event: AgentStatus?) {
        dot.style = content?.status ?? .hidden
        dot.unseenRing = event?.dotStyle
        dot.toolTip = content?.agentStatus?.dotTip(unseen: event)
    }

    private func applySelection() {
        let isSelected = content?.isCurrent == true || isMenuOpen
        name.color =
            content?.isFaint == true
            ? Theme.Color.textMuted : (isSelected ? Theme.Color.textPrimary : Theme.Color.textBody)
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
        dot.frame = NSRect(x: indent + Dims.dotX, y: dotY, width: dotSize, height: dotSize)
        // The chip and the × end on the status column's right edge; `gap` is what the next thing keeps from them.
        var right = bounds.width - SidebarGridMetrics.rightPadding
        var gap: CGFloat = 0
        for view in [stopSetup, chip] as [NSView] where !view.isHidden {
            let (width, viewHeight) =
                view === stopSetup
                ? (Dims.stopButton, Dims.stopButton) : (chip.fittingSize.width, Dims.chipHeight)
            right -= gap + width
            view.frame = NSRect(x: right, y: (height - viewHeight) / 2, width: width, height: viewHeight)
            gap = DesignTokens.Space.s6
        }
        let textX = indent + WorkspaceRowContent.textX
        let nameHeight = name.fittingSize.height
        let noteHeight = Dims.noteHeight
        // Nothing to say under the name: the row is the name alone, in the middle.
        let hasNote = !note.stringValue.isEmpty || !projectLabels.isEmpty || (content?.projects?.more ?? 0) > 0
        let top =
            hasLinks
            ? Dims.blockPadding + (Dims.nameLine - nameHeight) / 2
            : (height - nameHeight - (hasNote ? noteHeight : 0)) / 2
        // What follows the name on its line, each with the gap before it.
        typealias Worktree = WorktreeRowMetrics
        var after: [AfterName] = []
        if !lock.isHidden {
            let size = NSSize(width: Worktree.lockSize, height: Worktree.lockSize)
            after.append(AfterName(lock, gap: Worktree.lockGap, size: size))
        }
        if !machineLabel.isHidden {
            let size = NSSize(width: machineLabel.fittingWidth, height: MachineLabelView.height)
            after.append(AfterName(machineLabel, gap: DesignTokens.Space.s6, size: size))
        }
        let trailing = after.reduce(0) { $0 + $1.gap + $1.size.width }
        (right, gap) = layoutContextMeter(right: right, gap: gap, nameRoom: right - gap - textX - trailing)
        let textWidth = max(0, right - gap - textX)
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
    }

    /// Places the context meter in the middle of the row, 8 before the chip at `right` (at `right` without one),
    /// as much of it as `nameRoom`, the room for the name without the meter, keeps: the bar gives way first, then
    /// the share, as on a tab row (``TabRowFit``); a share the row hides goes to its tooltip.
    ///
    /// - Parameters:
    ///   - right: The left edge of the chip and the ×, or the row's right padding.
    ///   - gap: What the text keeps from `right`: 6 from the chip, none without it.
    ///   - nameRoom: The room for the name, from its start to `right` less `gap`.
    /// - Returns: The left edge of what the text keeps clear of, and the gap it keeps from it.
    private func layoutContextMeter(right: CGFloat, gap: CGFloat, nameRoom: CGFloat) -> (CGFloat, CGFloat) {
        guard let context = content?.context else {
            contextMeter.isHidden = true
            toolTip = content?.hint
            return (right, gap)
        }
        let meterGap = SidebarGridMetrics.countsGap
        let beforeChip = gap > 0 ? meterGap : 0
        let meterWidth = contextMeter.fittingWidth + meterGap
        let shareWidth = contextMeter.shareWidth + meterGap
        let fit = TabRowFit.choose(
            available: nameRoom + gap - beforeChip,
            TabRowFit.Widths(
                name: name.fittingWidth,
                minName: nameStart.fittingWidth,
                meter: meterWidth,
                meterShare: shareWidth
            )
        )
        contextMeter.isHidden = fit.meter == .hidden
        toolTip = [content?.hint, fit.meter == .hidden ? ContextMeterView.hint(context) : nil]
            .compactMap(\.self).joined(separator: " · ")
        guard fit.meter != .hidden else { return (right, gap) }
        contextMeter.showsBar = fit.meter == .whole
        let width = (fit.meter == .whole ? meterWidth : shareWidth) - meterGap
        let meterHeight = ContextMeterMetrics.height
        let x = right - beforeChip - width
        contextMeter.frame = NSRect(x: x, y: (bounds.height - meterHeight) / 2, width: width, height: meterHeight)
        return (x, meterGap)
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
    // project's rows, drawn under the pointer meanwhile, and would open a tab nobody asked for.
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

/// How much of the context meter a tab row keeps when the sidebar is narrow.
package enum MeterFit: Equatable {
    case whole
    /// The share alone, `81%`, without the bar.
    case share
    case hidden
}

/// What a tab row keeps on a narrow sidebar besides its status, which always stays.
///
/// They give way in order: the bar of the context meter, the background work, its share, the name.
package struct TabRowFit: Equatable {
    /// The widths a row chooses from; those of what follows the name include the gap before it, and 0 means
    /// the row has no such thing.
    package struct Widths {
        package var name: CGFloat
        /// About three letters of the name.
        package var minName: CGFloat
        package var meter: CGFloat = 0
        /// The share of the meter without its bar.
        package var meterShare: CGFloat = 0
        package var background: CGFloat = 0
        package var panesFull: CGFloat = 0
        package var panesShort: CGFloat = 0

        package init(
            name: CGFloat,
            minName: CGFloat,
            meter: CGFloat = 0,
            meterShare: CGFloat = 0,
            background: CGFloat = 0,
            panesFull: CGFloat = 0,
            panesShort: CGFloat = 0
        ) {
            self.name = name
            self.minName = minName
            self.meter = meter
            self.meterShare = meterShare
            self.background = background
            self.panesFull = panesFull
            self.panesShort = panesShort
        }
    }

    package var meter: MeterFit
    package var showsBackground: Bool
    package var panes: CountFit

    package init(meter: MeterFit, showsBackground: Bool, panes: CountFit) {
        self.meter = meter
        self.showsBackground = showsBackground
        self.panes = panes
    }

    /// True when the status keeps its time, `limit · 20:20`, on a row with `room` points from the name's start to
    /// the status column without the time: the time goes before the name keeps less than `minName`, about three
    /// letters, while what else follows the name gives way first.
    ///
    /// - Parameters:
    ///   - room: The room for the name and what follows it, the status column as wide as the word alone.
    ///   - time: How much wider the column is with the time.
    ///   - name: The whole name's width.
    ///   - minName: About three letters of the name.
    /// - Returns: False when the status shows its word alone.
    package static func showsStatusTime(room: CGFloat, time: CGFloat, name: CGFloat, minName: CGFloat) -> Bool {
        room - time >= min(minName, name)
    }

    /// Chooses what stays on a row with `available` points from the name's start to the status column.
    ///
    /// The bar goes only when that shows the background work, `2 panes` or the name whole, or when it leaves the
    /// name less than `minName`. The share goes once it alone leaves the name less than that, and takes the rest
    /// with it. The background work stays only while the whole name fits; beside it `2 panes` is never cut down
    /// to a bare `2`.
    package static func choose(available: CGFloat, _ widths: Widths) -> TabRowFit {
        guard widths.meter > 0 else { return besideMeter(.hidden, room: available, widths) }
        let least = min(widths.minName, widths.name)
        let shareRoom = available - widths.meterShare
        guard shareRoom >= least else { return TabRowFit(meter: .hidden, showsBackground: false, panes: .hidden) }
        let share = besideMeter(.share, room: shareRoom, widths)
        let wholeRoom = available - widths.meter
        guard wholeRoom >= least else { return share }
        let whole = besideMeter(.whole, room: wholeRoom, widths)
        let barCostsSomething =
            (share.showsBackground && !whole.showsBackground) || (share.panes == .full && whole.panes != .full)
            || (share.keepsWholeName(room: shareRoom, widths) && !whole.keepsWholeName(room: wholeRoom, widths))
        return barCostsSomething ? share : whole
    }

    /// True when the name is whole beside what this fit shows after it, in `room`.
    private func keepsWholeName(room: CGFloat, _ widths: Widths) -> Bool {
        let panesWidth: CGFloat =
            switch panes {
            case .full: widths.panesFull
            case .short: widths.panesShort
            case .hidden: 0
            }
        return widths.name + (showsBackground ? widths.background : 0) + panesWidth <= room
    }

    /// What stays in `room`, the row without the meter as `meter` leaves it.
    private static func besideMeter(_ meter: MeterFit, room: CGFloat, _ widths: Widths) -> TabRowFit {
        let name = widths.name
        let hasPanes = widths.panesFull > 0
        guard widths.background > 0 else {
            let panes =
                hasPanes
                ? CountFit.choose(
                    available: room,
                    name: name,
                    minName: widths.minName,
                    full: widths.panesFull,
                    short: widths.panesShort
                )
                : .hidden
            return TabRowFit(meter: meter, showsBackground: false, panes: panes)
        }
        let showsBackground = name + widths.background <= room
        let before = name + (showsBackground ? widths.background : 0)
        let panes: CountFit = hasPanes && before + widths.panesFull <= room ? .full : .hidden
        return TabRowFit(meter: meter, showsBackground: showsBackground, panes: panes)
    }
}

/// A row that stands under a workspace and moves in with it when that workspace is a child.
@MainActor
protocol DepthIndented: AnyObject {
    /// The indent of the workspace above, ``WorkspaceRowContent/indent(ofDepth:)``.
    var depthIndent: CGFloat { get set }
}

/// What the status column of a tab row shows: its status, its word alone and with its time, its colour and the
/// unseen event that rings it.
private struct StatusLook {
    let status: AgentStatus
    let word: String
    /// `limit · 20:20`; `nil` for a status without a time.
    let timed: String?
    let color: RGBA
    let unseen: AgentStatus?
}

/// A tab row under YOUR BRANCH: `❯ shell  2 panes`, `✻ claude  ▬ 53%  1 agent  ● waiting`.
package final class TabRowView: Surface, DepthIndented {
    var onOpen: (() -> Void)?
    /// Opens the tab's menu at a point in the window: a right click or ⌃-click on the row.
    var onMenu: ((NSPoint) -> Void)?
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.textMuted)
    private let name = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    /// The first letters of the name: how much of it the row keeps showing.
    private let nameStart = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    private let trailing = StatusWordView(diameter: Metrics.dotMedium, wordLeads: true)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// What the agent waits on, before the dot: `1 agent · 1 shell`.
    private let backgroundWork = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    /// The tab's context meter, before the status word.
    private let contextMeter = ContextMeterView()
    private var context: ContextMeter?
    private var countText = ""
    private var shortCountText = ""
    /// The whole status word, for the status column's tooltip.
    private var statusWord = ""
    /// The status the column shows: the word alone, and with its time, `limit · 20:20`, when it has one.
    private var statusLook: StatusLook?

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        // Rows stand edge to edge: a gap between two selected ones keeps their corners apart.
        fillInsetY = RowMetrics.selectionInset
        glyph.alignment = .center
        showsPointingHand = true
        contextMeter.isHidden = true
        backgroundWork.isHidden = true
        [glyph, name, trailing, count, backgroundWork, contextMeter].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `tab` named `title`, with `tip` over the name when it says more than the title; `context` is its
    /// meter, `nil` under 50%; `unseen`, an event of its agent the user has not seen, rings the dot in its colour.
    func show(
        tab: TabModel,
        title: String,
        tip: String? = nil,
        isCurrent: Bool,
        context: ContextMeter?,
        unseen: AgentStatus? = nil
    ) {
        self.context = context
        if let context { contextMeter.show(context) }
        glyph.showMark(of: tab.primaryKind)
        name.stringValue = title
        name.toolTip = tip ?? title
        nameStart.stringValue = String(title.prefix(3))
        background = isCurrent ? Theme.Color.surfaceSelected : nil
        let quiet = isCurrent ? Theme.Color.textBody : Theme.Color.textMuted
        count.color = quiet
        backgroundWork.color = quiet
        let panes = tab.orderedPanes.count
        countText = panes > 1 ? "\(panes) panes" : ""
        shortCountText = panes > 1 ? "\(panes)" : ""
        if let pane = tab.statusPane {
            trailing.isHidden = false
            let status = pane.displayStatus
            let parts = pane.statusParts
            statusWord = status.dotTip(word: parts.joined, unseen: unseen)
            backgroundWork.stringValue = parts.background ?? ""
            let wordColor = status.isFailure ? Theme.Color.textBody : quiet
            let timed = parts.timedWord
            statusLook = StatusLook(status: status, word: parts.word, timed: timed, color: wordColor, unseen: unseen)
            trailing.show(status, word: timed ?? parts.word, color: wordColor, unseen: unseen)
        } else {
            trailing.isHidden = true
            statusLook = nil
            statusWord = ""
            backgroundWork.stringValue = ""
        }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        typealias Grid = SidebarGridMetrics
        let height = bounds.height
        place(glyph, x: depthIndent + Grid.iconX(level: 1), height: height, width: Grid.iconColumn)
        let gap = Grid.countsGap
        let hasStatus = !trailing.isHidden
        var right = bounds.width - Grid.rightPadding
        if hasStatus { fitStatusTime(room: right - depthIndent - Grid.nameX(level: 1) - gap) }
        if hasStatus {
            // The dot ends the status column, so the dots of tabs and copies stand one under another.
            let width = Grid.statusWidth(trailing.intrinsicContentSize.width)
            trailing.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + gap
        }
        let nameX = depthIndent + Grid.nameX(level: 1)
        // Only the status keeps its place in a narrow sidebar: the meter's bar gives way first, then the background
        // work, the share and the name, see `TabRowFit`.
        let meterWidth = context == nil ? 0 : contextMeter.fittingWidth + gap
        let shareWidth = context == nil ? 0 : contextMeter.shareWidth + gap
        let backgroundWidth = backgroundWork.stringValue.isEmpty ? 0 : backgroundWork.fittingWidth + gap
        let panes = paneWidths(hasStatus: hasStatus)
        let fit = TabRowFit.choose(
            available: right - nameX,
            TabRowFit.Widths(
                name: name.fittingWidth,
                minName: nameStart.fittingWidth,
                meter: meterWidth,
                meterShare: shareWidth,
                background: backgroundWidth,
                panesFull: panes.full,
                panesShort: panes.short
            )
        )
        backgroundWork.isHidden = !fit.showsBackground
        if fit.showsBackground {
            place(backgroundWork, x: right - (backgroundWidth - gap), height: height, width: backgroundWidth - gap)
            right -= backgroundWidth
        }
        right = placeCount(fit.panes, right: right, hasStatus: hasStatus)
        contextMeter.isHidden = fit.meter == .hidden
        if fit.meter != .hidden {
            contextMeter.showsBar = fit.meter == .whole
            let shown = fit.meter == .whole ? meterWidth : shareWidth
            let meterHeight = ContextMeterMetrics.height
            contextMeter.frame = NSRect(
                x: right - (shown - gap),
                y: (height - meterHeight) / 2,
                width: shown - gap,
                height: meterHeight
            )
            right -= shown
        }
        place(name, x: nameX, height: height, width: max(0, right - nameX))
        updateHints(fit)
    }

    /// Shows the status word with its time, or drops the time when keeping it would leave the name less than about
    /// three letters in `room`, from the name's start to the row's right padding less the gap before the column.
    private func fitStatusTime(room: CGFloat) {
        guard let look = statusLook, let timed = look.timed else { return }
        typealias Grid = SidebarGridMetrics
        trailing.show(look.status, word: look.word, color: look.color, unseen: look.unseen)
        let short = Grid.statusWidth(trailing.intrinsicContentSize.width)
        trailing.show(look.status, word: timed, color: look.color, unseen: look.unseen)
        let full = Grid.statusWidth(trailing.intrinsicContentSize.width)
        let keeps = TabRowFit.showsStatusTime(
            room: room - short,
            time: full - short,
            name: name.fittingWidth,
            minName: nameStart.fittingWidth
        )
        if !keeps { trailing.show(look.status, word: look.word, color: look.color, unseen: look.unseen) }
    }

    /// The room `2 panes` and `2` take with their gaps: 0 without a count, and without a status the word's
    /// place before the empty dot.
    private func paneWidths(hasStatus: Bool) -> (full: CGFloat, short: CGFloat) {
        guard !countText.isEmpty else { return (0, 0) }
        count.stringValue = countText
        let full = count.fittingWidth
        count.stringValue = shortCountText
        let short = count.fittingWidth
        return (paneRoom(full, hasStatus: hasStatus), paneRoom(short, hasStatus: hasStatus))
    }

    private func paneRoom(_ width: CGFloat, hasStatus: Bool) -> CGFloat {
        typealias Grid = SidebarGridMetrics
        let gap = Grid.countsGap
        return hasStatus ? width + gap : Grid.statusWidth(Metrics.dotMedium + Grid.dotGap + width) + gap
    }

    /// Places the count as `fit` says, 8 before the status; without a status it is the word of the status
    /// column, 6 before the dot's empty place.
    ///
    /// - Returns: Where the next thing to the left ends.
    private func placeCount(_ fit: CountFit, right: CGFloat, hasStatus: Bool) -> CGFloat {
        typealias Grid = SidebarGridMetrics
        guard fit != .hidden else {
            count.isHidden = true
            return right
        }
        count.stringValue = fit == .full ? countText : shortCountText
        let width = count.fittingWidth
        let dotSlot = Metrics.dotMedium + Grid.dotGap
        let x = hasStatus ? right - width : right - dotSlot - width
        place(count, x: x, height: bounds.height, width: width)
        count.isHidden = false
        return right - paneRoom(width, hasStatus: hasStatus)
    }

    /// The whole status word over the status column, with `2 panes` and the context share while the row does
    /// not show them; without a status column the row itself carries `2 panes`.
    private func updateHints(_ fit: TabRowFit) {
        let panes = fit.panes == .full || countText.isEmpty ? nil : countText
        guard !trailing.isHidden else {
            trailing.toolTip = nil
            toolTip = panes
            return
        }
        toolTip = nil
        let share = fit.meter == .hidden ? context.map(ContextMeterView.hint) : nil
        trailing.toolTip = [statusWord, panes, share].compactMap(\.self).joined(separator: " · ")
    }

    override package func mouseUp(with event: NSEvent) {
        guard !event.modifierFlags.contains(.control) else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    // ⌃-click is a right click on the Mac: it opens the menu instead.
    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
    }

    override package func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

/// The row of a tab whose name is being edited, from its row's menu: the field takes the name's place; empty, it shows
/// the name it gives back.
package final class TabRenameRow: Surface, DepthIndented {
    let field: InlineRenameField
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.textMuted)

    /// Creates the row of a tab of `kind` named `title`; `automatic` is the title an empty name gives back.
    init(kind: AgentKind, title: String, automatic: String) {
        field = InlineRenameField(
            text: title,
            placeholder: automatic,
            font: Typography.row,
            allowsEmpty: true
        )
        super.init(background: Theme.Color.surfaceSelected, cornerRadius: DesignTokens.Radius.sm)
        glyph.alignment = .center
        glyph.showMark(of: kind)
        [glyph, field].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The field's left edge: 8 after the glyph's column, so its border keeps off the glyph.
    private var fieldX: CGFloat {
        depthIndent + SidebarGridMetrics.iconX(level: 1) + SidebarGridMetrics.iconColumn + DesignTokens.Space.s8
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        RowMetrics.renameTop + field.height(forWidth: width - fieldX - SidebarGridMetrics.rightPadding)
            + RowMetrics.renameBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        typealias Grid = SidebarGridMetrics
        place(
            glyph,
            x: depthIndent + Grid.iconX(level: 1),
            top: Dims.renameTop,
            height: RenameFieldMetrics.fieldHeight,
            width: Grid.iconColumn
        )
        field.frame = NSRect(
            x: fieldX,
            y: Dims.renameTop,
            width: bounds.width - fieldX - Grid.rightPadding,
            height: bounds.height - Dims.renameTop - Dims.renameBottom
        )
    }
}

/// The row of a workspace whose name is being edited: its dot is hidden, the field would run over it.
package final class WorkspaceRenameRow: Surface, DepthIndented {
    let field: InlineRenameField
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }

    init(name: String) {
        field = InlineRenameField(text: name, note: "The tab and the list change; the branch and folder stay.")
        super.init(background: Theme.Color.surfaceSelected, cornerRadius: DesignTokens.Radius.sm)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { depthIndent + WorkspaceRowContent.textX }

    func height(forWidth width: CGFloat) -> CGFloat {
        RowMetrics.renameTop + field.height(forWidth: width - textX - SidebarGridMetrics.rightPadding)
            + RowMetrics.renameBottom
    }

    override package func layout() {
        super.layout()
        typealias Dims = RowMetrics
        field.frame = NSRect(
            x: textX - Dims.renameFieldPull,
            y: Dims.renameTop,
            width: bounds.width - textX - SidebarGridMetrics.rightPadding + Dims.renameFieldPull,
            height: bounds.height - Dims.renameTop - Dims.renameBottom
        )
    }
}
