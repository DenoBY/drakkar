import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the worktree rows: agent copies, missing folders and EXTERNAL; the group's and the
/// copies' columns follow ``SidebarGridMetrics``.
enum WorktreeRowMetrics {
    static let chevronSize: CGFloat = 10
    /// The `⑂` icon: 13 points in the grid's 14-point column.
    static let iconSize: CGFloat = 13
    static let gap: CGFloat = DesignTokens.Space.s8
    static let rightPadding: CGFloat = DesignTokens.Space.s10
    /// The least a copy's name keeps beside its counts, about four characters; below it the counts of the
    /// whole group go to the tooltip.
    static let minCopyName = Scale.length(33)
    /// The links under a row: 11.5 points on 18-point lines, `gap: 2px 10px`, `padding-bottom: 4px`.
    static let actionLine: CGFloat = DesignTokens.Size.s18
    static let actionGapX: CGFloat = DesignTokens.Space.s10
    static let actionGapY: CGFloat = DesignTokens.Space.s2
    static let actionBottom: CGFloat = DesignTokens.Space.s4
    static let workspaceActionIndent = WorkspaceRowContent.textX
    /// The lock after an external worktree's name.
    static let lockSize: CGFloat = 12
    static let lockGap: CGFloat = DesignTokens.Space.s6
}

enum CopyStateDisplay: Equatable {
    case working(additions: Int, deletions: Int)
    case idle(additions: Int, deletions: Int)
    case missing

    init(_ copy: WorkspaceModel, in project: ProjectStore) {
        guard copy.availability != .missing else {
            self = .missing
            return
        }
        let state = project.agentCopies.copyState(of: copy) ?? .clean
        self = Self(state, additions: copy.additions, deletions: copy.deletions)
    }

    init(_ state: AgentCopyState, additions: Int, deletions: Int) {
        switch state {
        case .working: self = .working(additions: additions, deletions: deletions)
        case .merged, .clean: self = .idle(additions: 0, deletions: 0)
        case .abandoned, .unmerged, .noAgentRunning: self = .idle(additions: additions, deletions: deletions)
        }
    }

    var word: String {
        switch self {
        case .missing: "missing"
        case .working: "working"
        case .idle: "idle"
        }
    }

    var shownWord: String { self == .missing ? word : "" }

    static func hint(of copy: WorkspaceModel, in project: ProjectStore, parent: String) -> String? {
        guard copy.availability != .missing else { return nil }
        return hint(project.agentCopies.copyState(of: copy) ?? .clean, work: copy.copyWork, parent: parent)
    }

    static func hint(_ state: AgentCopyState, work: CopyWork, parent: String) -> String? {
        switch state {
        case .working: nil
        case .merged: "Its changes are already in \(parent)"
        case .clean: "Nothing to merge"
        case .abandoned, .unmerged, .noAgentRunning:
            work.holdsOnlyAgentFiles
                ? "\(plural(work.agentFileEdits.count ?? 0, "synced file")) not carried to \(parent)"
                : "Holds work not merged into \(parent)"
        }
    }

    /// `+24`, `` for no additions.
    var additionsText: String { counts.additions > 0 ? "+\(counts.additions)" : "" }

    /// `−3`, `` for no deletions.
    var deletionsText: String { counts.deletions > 0 ? "−\(counts.deletions)" : "" }

    /// `+24 −3`, `` for no lines of its own.
    var countsText: String {
        [additionsText, deletionsText].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var counts: (additions: Int, deletions: Int) {
        switch self {
        case .working(let additions, let deletions), .idle(let additions, let deletions): (additions, deletions)
        case .missing: (0, 0)
        }
    }
}

/// The `+N` and `−M` columns the copies of one group share: as wide as the group's longest value, the numbers
/// ending on one line, so every row with counts leaves its name the same width.
struct CopyCountColumns: Equatable {
    /// Text widths of the longest `+N` and `−M`.
    private var additions: CGFloat = 0
    private var deletions: CGFloat = 0
    /// The status column the counts stand before: the widest among the rows that have counts.
    private(set) var statusColumn = SidebarGridMetrics.statusColumn

    /// The columns of a group of copies showing `displays`.
    init(_ displays: [CopyStateDisplay]) {
        let font = DesignTokens.Text.monoSmall.nsFont
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        for display in displays where !display.countsText.isEmpty {
            additions = max(additions, width(display.additionsText))
            deletions = max(deletions, width(display.deletionsText))
            statusColumn = max(statusColumn, CopyStateView.columnWidth(word: display.shownWord))
        }
    }

    /// True when no row of the group has counts.
    var isEmpty: Bool { additions == 0 && deletions == 0 }

    private var space: CGFloat {
        (" " as NSString).size(withAttributes: [.font: DesignTokens.Text.monoSmall.nsFont]).width
    }

    /// Width of the two columns, the labels' insets included.
    var width: CGFloat {
        guard !isEmpty else { return 0 }
        let inset = ContextMeterMetrics.labelInset
        return (additions + (additions > 0 && deletions > 0 ? space : 0) + deletions).rounded(.up) + inset * 2
    }

    /// How far before the end of the deletions the additions end, 0 without deletions in the group.
    var additionsEndOffset: CGFloat {
        deletions > 0 ? deletions + space : 0
    }
}

final class CopyStateView: FlippedView {
    private let additions = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusDone)
    private let deletions = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let word = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private var display: CopyStateDisplay?
    private var columns = CopyCountColumns([])
    /// False while the row has no room for the counts: they stay in its tooltip.
    var showsCounts = true {
        didSet {
            guard showsCounts != oldValue else { return }
            showCounts()
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    init() {
        super.init(frame: .zero)
        additions.alignment = .right
        deletions.alignment = .right
        additions.isHidden = true
        deletions.isHidden = true
        [additions, deletions, dot, word].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var spokenWord: String {
        let counts = display?.countsText ?? ""
        let word = display?.word ?? ""
        return counts.isEmpty ? word : counts + "  " + word
    }

    var wordHint: String? {
        guard let display, display.shownWord.isEmpty else { return nil }
        return display.word
    }

    /// `+24 −3`, `` for no lines of its own.
    var countsText: String { display?.countsText ?? "" }

    /// Shows `display`; `columns` are the ones its group shares, `nil` for a row on its own.
    func show(_ display: CopyStateDisplay, columns: CopyCountColumns? = nil) {
        let columns = columns ?? CopyCountColumns([display])
        guard display != self.display || columns != self.columns else { return }
        self.display = display
        self.columns = columns
        dot.ringColor = Theme.Color.statusIdle
        word.color = Theme.Color.textMuted
        word.stringValue = display.shownWord
        style(display)
        showCounts()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Sets the dot and the word's colour of `display`.
    private func style(_ display: CopyStateDisplay) {
        switch display {
        case .missing:
            dot.style = .idle
            dot.ringColor = Theme.Color.statusError
            word.color = Theme.Color.statusError
        case .working:
            dot.style = .working
        case .idle:
            dot.style = .idle
        }
    }

    private func showCounts() {
        additions.stringValue = display?.additionsText ?? ""
        deletions.stringValue = display?.deletionsText ?? ""
        additions.isHidden = !showsCounts || additions.stringValue.isEmpty
        deletions.isHidden = !showsCounts || deletions.stringValue.isEmpty
    }

    /// Width of a status column around `word`: the word, its gap and the dot's place; the dot alone without a word.
    static func columnWidth(word: String) -> CGFloat {
        guard !word.isEmpty else { return SidebarGridMetrics.statusColumn }
        let label = TextLabel(word, style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
        return SidebarGridMetrics.statusWidth(Metrics.dotMedium + SidebarGridMetrics.dotGap + label.fittingWidth)
    }

    private var columnWidth: CGFloat {
        Self.columnWidth(word: word.stringValue)
    }

    /// The width with the group's counts before the status column, whether this row has counts or not: the
    /// rows of a group decide together whether the counts fit.
    var widthWithCounts: CGFloat {
        columns.isEmpty ? columnWidth : columns.width + SidebarGridMetrics.countsGap + columns.statusColumn
    }

    override var intrinsicContentSize: NSSize {
        let hasCounts = showsCounts && !countsText.isEmpty
        return NSSize(width: hasCounts ? widthWithCounts : columnWidth, height: word.fittingSize.height)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func layout() {
        super.layout()
        let size = Metrics.dotMedium
        let dotX = bounds.width - size
        dot.frame = NSRect(x: dotX, y: (bounds.height - size) / 2, width: size, height: size)
        let wordEnd = dotX - SidebarGridMetrics.dotGap
        let wordWidth = min(word.fittingWidth, max(0, wordEnd))
        word.isHidden = word.stringValue.isEmpty
        place(word, x: wordEnd - wordWidth, height: bounds.height, width: wordWidth)
        let end = bounds.width - columns.statusColumn - SidebarGridMetrics.countsGap
        if !deletions.isHidden {
            let width = deletions.fittingWidth
            place(deletions, x: end - width, height: bounds.height, width: width)
        }
        if !additions.isHidden {
            let width = additions.fittingWidth
            place(additions, x: end - columns.additionsEndOffset - width, height: bounds.height, width: width)
        }
    }
}

final class WorktreeGroupRow: Surface, DepthIndented {
    var onToggle: (() -> Void)?
    /// Clean up: asks before removing the clean copies.
    var onCleanUp: (() -> Void)?
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    /// ``SidebarGridMetrics/levelStep`` under a tab's row, 0 under the workspace's.
    var tabIndent: CGFloat = 0 {
        didSet { if tabIndent != oldValue { needsLayout = true } }
    }
    private let chevron = IconView(.chevronRight, size: WorktreeRowMetrics.chevronSize)
    private let icon = IconView(.worktree, size: WorktreeRowMetrics.iconSize)
    private let title = TextLabel("", font: Typography.row, color: Theme.Color.textBody)
    private let cleanUp = ChromeButton("Clean up", style: .link)
    private var clean = 0
    /// The press began on this row as a plain click.
    private var isPressed = false
    /// The copies are listed under the row.
    private var isShownOpen = false

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        cleanUp.textFont = DesignTokens.Text.small.nsFont
        cleanUp.onPress = { [weak self] in self?.onCleanUp?() }
        [chevron, icon, title, cleanUp].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(count: Int, isOpen: Bool, clean: Int) {
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        title.stringValue = plural(count, "agent worktree")
        self.clean = clean
        cleanUp.isHidden = clean == 0
        cleanUp.toolTip =
            "Delete \(plural(clean, "copy that holds", "copies that hold")) nothing their parent lacks; asks first"
        isShownOpen = isOpen
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        typealias Grid = SidebarGridMetrics
        let height = bounds.height
        // Level 1 under a workspace or main, its `⑂` in the column of the tabs' glyphs; one step in
        // under a tab.
        let indent = depthIndent + tabIndent
        let chevronTop = (height - Dims.chevronSize) / 2
        let chevronX = indent + Grid.chevronX(level: 1)
        chevron.frame = NSRect(x: chevronX, y: chevronTop, width: Dims.chevronSize, height: Dims.chevronSize)
        let iconTop = (height - Dims.iconSize) / 2
        let iconX = indent + Grid.iconX(level: 1) + (Grid.iconColumn - Dims.iconSize) / 2
        icon.frame = NSRect(x: iconX, y: iconTop, width: Dims.iconSize, height: Dims.iconSize)
        let titleX = indent + Grid.nameX(level: 1)
        var right = bounds.width - Dims.rightPadding
        if !cleanUp.isHidden {
            let width = cleanUp.intrinsicContentSize.width
            cleanUp.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + Dims.gap
        }
        place(title, x: titleX, height: height, width: max(0, right - titleX))
    }

    override func mouseUp(with event: NSEvent) {
        let isClick = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if isClick { onToggle?() }
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        clean > 0 ? "\(title.stringValue), \(clean) clean" : title.stringValue
    }

    override func isAccessibilityExpanded() -> Bool { isShownOpen }

    /// Shows or hides the copies, as a click does.
    override func accessibilityPerformPress() -> Bool {
        guard let onToggle else { return false }
        onToggle()
        return true
    }

    // ⌃-click is a right click on the Mac: it opens the menu, and its mouse-up does nothing.
    override func mouseDown(with event: NSEvent) {
        isPressed = !event.modifierFlags.contains(.control)
        if !isPressed { rightMouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

/// One agent's copy under an open `⑂` row, or under its parent in Review's target list: icon, its name in
/// mono (the branch of its own or the folder, a subagent's without `agent-`), state.
final class AgentCopyRow: Surface, DepthIndented {
    var onOpen: (() -> Void)?
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    /// ``SidebarGridMetrics/levelStep`` under a tab's row, 0 under the workspace's.
    var tabIndent: CGFloat = 0 {
        didSet { if tabIndent != oldValue { needsLayout = true } }
    }
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    private let icon = IconView(.worktree, size: WorktreeRowMetrics.iconSize)
    private let name: TextLabel
    private let state = CopyStateView()
    private let level: Int
    private let rightPadding: CGFloat
    /// The whole name: the tooltip and VoiceOver read it, the row may show it shorter.
    private var fullName = ""
    private var hint: String?
    /// The press began on this row as a plain click.
    private var isPressed = false

    /// Creates a row whose `⑂` and name sit in the columns of grid level `level`, its state
    /// `rightPadding` from the right edge.
    init(level: Int = 2, rightPadding: CGFloat = SidebarGridMetrics.rightPadding) {
        self.level = level
        self.rightPadding = rightPadding
        let font = DesignTokens.Text.monoLabel.nsFont
        name = TextLabel("", font: font, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        // Copies share a prefix (`wf_`, `feat/`) and differ at the end, which a cut keeps.
        name.lineBreakMode = .byTruncatingMiddle
        showsPointingHand = true
        [icon, name, state].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `copy` of `project` with its name, in the `columns` its group shares.
    func show(
        copy: WorkspaceModel,
        in project: ProjectStore,
        state display: CopyStateDisplay,
        columns: CopyCountColumns? = nil,
        hint: String? = nil,
        stateHint: String? = nil
    ) {
        show(
            name: project.name(of: copy),
            shownName: project.shortName(of: copy),
            state: display,
            columns: columns,
            hint: hint,
            stateHint: stateHint
        )
    }

    func show(
        name: String,
        shownName: String? = nil,
        state display: CopyStateDisplay,
        columns: CopyCountColumns? = nil,
        hint: String?,
        stateHint: String? = nil
    ) {
        fullName = name
        self.name.stringValue = shownName ?? name
        self.hint = hint
        state.show(display, columns: columns)
        state.toolTip = stateHint ?? state.wordHint
        needsLayout = true
    }

    var spokenState: String { state.spokenWord }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        typealias Grid = SidebarGridMetrics
        let height = bounds.height
        // In the sidebar level 2, one step in from its group; level 3 under a tab.
        let indent = depthIndent + tabIndent
        icon.frame = NSRect(
            x: indent + Grid.iconX(level: level) + (Grid.iconColumn - Dims.iconSize) / 2,
            y: (height - Dims.iconSize) / 2,
            width: Dims.iconSize,
            height: Dims.iconSize
        )
        let right = bounds.width - rightPadding
        let nameX = indent + Grid.nameX(level: level)
        // One width for the whole group, so its rows drop their counts together.
        state.showsCounts = right - state.widthWithCounts - Dims.gap - nameX >= Dims.minCopyName
        let width = state.intrinsicContentSize.width
        state.frame = NSRect(x: right - width, y: 0, width: width, height: height)
        place(name, x: nameX, height: height, width: max(0, right - width - Dims.gap - nameX))
        toolTip = [fullName, state.showsCounts ? "" : state.countsText, hint ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    override func mouseUp(with event: NSEvent) {
        let isClick = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if isClick { onOpen?() }
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    /// The copy's whole name, whatever the row shows of it.
    override func accessibilityLabel() -> String? { fullName }

    override func accessibilityValue() -> Any? { spokenState }

    /// Opens the copy in Review, as a click does.
    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    // ⌃-click is a right click on the Mac: it opens the menu, and its mouse-up does nothing.
    override func mouseDown(with event: NSEvent) {
        isPressed = !event.modifierFlags.contains(.control)
        if !isPressed { rightMouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }
}

struct RowAction {
    var title: String
    var hint: String?
    var isEnabled = true
    /// A muted link, such as Dismiss next to an accent one.
    var isMuted = false
    var run: () -> Void
}

final class RowActionsView: FlippedView, DepthIndented {
    private let baseIndent: CGFloat
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    private var buttons: [ChromeButton] = []

    init(indent: CGFloat) {
        baseIndent = indent
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ actions: [RowAction]) {
        if buttons.map(\.title) != actions.map(\.title) {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = actions.map { action in
                let button = ChromeButton(action.title, style: .link)
                button.textFont = DesignTokens.Text.hint.nsFont
                addSubview(button)
                return button
            }
        }
        for (button, action) in zip(buttons, actions) {
            button.onPress = action.run
            button.toolTip = action.hint
            button.isEnabled = action.isEnabled
            button.textColor = action.isMuted ? Theme.Color.textMuted : nil
        }
        needsLayout = true
    }

    /// The links' frames from the left edge, wrapped at `width`.
    private func frames(forWidth width: CGFloat) -> [NSRect] {
        typealias Dims = WorktreeRowMetrics
        let indent = depthIndent + baseIndent
        var x = indent
        var y: CGFloat = 0
        return buttons.map { button in
            let buttonWidth = button.intrinsicContentSize.width
            if x > indent, x + buttonWidth > width - Dims.rightPadding {
                x = indent
                y += Dims.actionLine + Dims.actionGapY
            }
            defer { x += buttonWidth + Dims.actionGapX }
            return NSRect(x: x, y: y, width: buttonWidth, height: Dims.actionLine)
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        (frames(forWidth: width).last?.maxY ?? 0) + WorktreeRowMetrics.actionBottom
    }

    override func layout() {
        super.layout()
        for (button, frame) in zip(buttons, frames(forWidth: bounds.width)) { button.frame = frame }
    }
}

/// `EXTERNAL 3 ›`: the group of worktrees Drakkar did not make, at the bottom of the list, closed at first.
///
/// The count follows the label; the chevron stands in the column of the `⌄` of New workspace above.
final class ExternalHeader: Surface {
    var onToggle: (() -> Void)?
    private let chevron = IconView(.chevronRight, size: WorktreeRowMetrics.chevronSize)
    private let label = SectionLabel()
    private let count = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    init() {
        super.init()
        showsPointingHand = true
        label.text = "EXTERNAL"
        [chevron, label, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(count: Int, isOpen: Bool) {
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        self.count.stringValue = "\(count)"
        toolTip = "Worktrees of this repository that Drakkar did not make"
    }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        let height = bounds.height
        let chevronX = SplitChromeButton.moreMidX(width: bounds.width)
        chevron.frame = NSRect(
            x: chevronX - Dims.chevronSize / 2,
            y: (height - Dims.chevronSize) / 2,
            width: Dims.chevronSize,
            height: Dims.chevronSize
        )
        label.frame = bounds
        // 8 between the texts, past the insets the two fields keep around theirs.
        let inset = ContextMeterMetrics.labelInset
        let countX = WorkspacesSidebarMetrics.labelPadding + label.textWidth - inset + DesignTokens.Space.s8 - inset
        place(count, x: countX, height: height, width: count.fittingWidth)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onToggle?() }
    }

    override func mouseDown(with event: NSEvent) {}
}
