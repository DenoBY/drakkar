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
    /// Gap between the state, `28 clean ·` and Clean up (`gap: 8px`), and the right padding.
    static let gap = Scale.length(8)
    static let rightPadding = Scale.length(10)
    /// The copy's name, mono 12.
    static let nameFont = Scale.font(12)
    /// The least a copy's name keeps beside its counts, about four characters; below it the counts of the
    /// whole group go to the tooltip.
    static let minCopyName = Scale.length(33)
    /// The links under a row: 11.5 points on 18-point lines, `gap: 2px 10px`, `padding-bottom: 4px`.
    static let actionFont = Scale.font(11.5)
    static let actionLine = Scale.length(18)
    static let actionGapX = Scale.length(10)
    static let actionGapY = Scale.length(2)
    static let actionBottom = Scale.length(4)
    /// Left edge of the links: under a copy's name, past its label's inset, or under a workspace's name.
    static let copyActionIndent = SidebarGridMetrics.nameX(level: 2) + ContextMeterMetrics.labelInset
    static let workspaceActionIndent = WorkspaceRowContent.textX
    /// The lock after an external worktree's name.
    static let lockSize: CGFloat = 12
    static let lockGap = Scale.length(6)
}

/// What the right end of a copy's row shows: its state, or `missing`.
enum CopyStateDisplay: Equatable {
    case state(AgentCopyState)
    /// `+24 −3 working`: an agent works in a copy that holds lines its parent lacks.
    case workingWithChanges(additions: Int, deletions: Int)
    /// `2 synced files` in place of `unmerged`: agent-file edits not carried are all the copy holds.
    case agentFiles(Int)
    case missing

    /// `working` while its subagent runs, whatever the copy holds, with its counts; once it stopped
    /// the usual state: `unmerged` (`2 synced files` when they are all it holds), `clean` when nothing is
    /// left.
    init(_ copy: WorkspaceModel, in project: ProjectStore) {
        guard copy.availability != .missing else {
            self = .missing
            return
        }
        let state = project.copyState(of: copy) ?? .clean
        if case .unmerged = state, copy.copyWork.holdsOnlyAgentFiles, let count = copy.agentFileEdits.count {
            self = .agentFiles(count)
        } else {
            self = Self(state, additions: copy.additions, deletions: copy.deletions)
        }
    }

    /// The display of `state` for a copy with `additions` and `deletions` against its parent.
    init(_ state: AgentCopyState, additions: Int, deletions: Int) {
        if state == .working, additions > 0 || deletions > 0 {
            self = .workingWithChanges(additions: additions, deletions: deletions)
        } else {
            self = .state(state)
        }
    }

    /// The word in the status column.
    var word: String {
        switch self {
        case .missing: "missing"
        case .state(.working), .workingWithChanges: "working"
        case .state(.abandoned): "abandoned"
        case .state(.unmerged): "unmerged"
        case .agentFiles(let count): count == 1 ? "1 synced file" : "\(count) synced files"
        case .state(.noAgentRunning): "no agent running"
        case .state(.merged): "merged"
        case .state(.clean): "clean"
        }
    }

    /// The word beside the dot: none while an agent works in the copy, its dot tells it.
    var shownWord: String {
        switch self {
        case .state(.working), .workingWithChanges: ""
        default: word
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
        case .workingWithChanges(let additions, let deletions), .state(.unmerged(let additions, let deletions)):
            (additions, deletions)
        default: (0, 0)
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

/// A copy's state at the end of its row, in the sidebar's status column: `●` (working), `+24 −3 unmerged`,
/// `2 synced files`, `abandoned ○`, `no agent running`, `merged ○`, `clean ○`, `missing ○`.
///
/// The dot ends the column and the word stands before it; a state without a dot keeps the dot's place
/// empty, so every word ends on one line. `+N −M` stands before the column, in the columns the group shares.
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

    /// The state in words: `working`, `+1  unmerged`; the counts also while they are hidden.
    var spokenWord: String {
        let counts = display?.countsText ?? ""
        let word = display?.word ?? ""
        return counts.isEmpty ? word : counts + "  " + word
    }

    /// The tooltip of a state that shows its dot alone, `working`; `nil` while the word shows.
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
        dot.isHidden = false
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
        case .state(.working), .workingWithChanges:
            dot.style = .working
        case .state(.abandoned):
            dot.style = .idle
            dot.ringColor = Theme.Color.statusWaiting
            word.color = Theme.Color.statusWaiting
        case .state(.unmerged), .agentFiles, .state(.noAgentRunning):
            dot.isHidden = true
        case .state(.merged), .state(.clean):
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

/// `⑂ N agent worktrees` under a workspace, YOUR BRANCH or one of their tabs: a chevron, the count and
/// either the most important state of the copies (closed) or `28 clean · Clean up`.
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
    private let state = CopyStateView()
    private let cleanCount = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let cleanUp = ChromeButton("Clean up", style: .link)
    /// The copies Clean up would remove, for its tooltip once a narrow row drops `28 clean ·`.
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
        [chevron, icon, title, state, cleanCount, cleanUp].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the count of copies with `rollup`, the state a closed row shows, and `clean`, the copies
    /// Clean up would remove.
    ///
    /// The row shows its copies' most important state: one that outranks clean and
    /// merged stays before `28 clean · Clean up`, which stands for those two on its own.
    func show(count: Int, isOpen: Bool, rollup: CopyStateDisplay?, clean: Int?) {
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        title.stringValue = count == 1 ? "1 agent worktree" : "\(count) agent worktrees"
        let showsClean = (clean ?? 0) > 0
        cleanCount.isHidden = !showsClean
        cleanUp.isHidden = !showsClean
        self.clean = clean ?? 0
        if showsClean { cleanCount.stringValue = "\(self.clean) clean ·" }
        let saysClean = rollup == .state(.clean) || rollup == .state(.merged)
        state.isHidden = rollup == nil || (showsClean && saysClean)
        if let rollup { state.show(rollup) }
        state.toolTip = state.wordHint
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
        let stateWidth = state.isHidden ? 0 : state.intrinsicContentSize.width
        if !cleanUp.isHidden {
            let width = cleanUp.intrinsicContentSize.width
            cleanUp.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + Dims.gap
            let countWidth = cleanCount.fittingWidth
            // The title and the state outrank `28 clean ·`: a narrow row keeps only the link, its
            // tooltip the count.
            let keepsCount = OptionalTextFit.keeps(
                name: title.fittingWidth,
                others: width + Dims.gap + (state.isHidden ? 0 : stateWidth + Dims.gap),
                optional: countWidth + Dims.gap,
                available: bounds.width - Dims.rightPadding - titleX
            )
            if keepsCount {
                place(cleanCount, x: right - countWidth, height: height, width: countWidth)
                right -= countWidth + Dims.gap
                cleanUp.toolTip = "Delete the copies that hold nothing their parent lacks; asks first"
            } else {
                cleanCount.frame = .zero
                cleanUp.toolTip = clean == 1 ? "1 clean copy can go" : "\(clean) clean copies can go"
            }
        }
        if !state.isHidden {
            state.frame = NSRect(x: right - stateWidth, y: 0, width: stateWidth, height: height)
            right -= stateWidth + Dims.gap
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

    /// The row as it reads: `1 agent worktree, +1 unmerged`, `3 agent worktrees, 2 clean`.
    override func accessibilityLabel() -> String? {
        var parts = [title.stringValue]
        if !state.isHidden { parts.append(state.spokenWord) }
        if !cleanCount.isHidden { parts.append("\(clean) clean") }
        return parts.joined(separator: ", ")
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
    private let parentText: CGFloat
    private let rightPadding: CGFloat
    /// The whole name: the tooltip and VoiceOver read it, the row may show it shorter.
    private var fullName = ""
    private var hint: String?
    /// The press began on this row as a plain click.
    private var isPressed = false

    /// Creates a row whose `⑂` and name sit in the columns of grid level `level` under a parent whose text
    /// starts at `parentText`, its state `rightPadding` from the right edge.
    init(
        level: Int = 2,
        parentText: CGFloat = WorkspaceRowContent.textX,
        rightPadding: CGFloat = SidebarGridMetrics.rightPadding
    ) {
        self.level = level
        self.parentText = parentText
        self.rightPadding = rightPadding
        let font = DesignTokens.Text.code.resized(to: WorktreeRowMetrics.nameFont)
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

    /// The name a row shows for a copy named `name` in `folder`: a subagent's id, which is all its folder
    /// says that the row's place does not; any other name as it is, `agent-fix` on a branch among them.
    static func shownName(_ name: String, folder: String, copyNames: [SubagentCopyNames]) -> String {
        guard name == folder, let id = copyNames.agentID(name: name) else { return name }
        return id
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
        let agents = project.agents
        let name = agents.copyRowName(branch: copy.branch, madeOn: copy.markerBranch, folder: copy.folderName)
        show(
            name: name,
            shownName: Self.shownName(name, folder: copy.folderName, copyNames: agents.subagentCopyNames),
            state: display,
            columns: columns,
            hint: hint,
            stateHint: stateHint
        )
    }

    /// Shows the copy named `name` as `shownName`, `name` itself without one; `hint` ends its tooltip,
    /// `stateHint` is the tooltip of its state, such as where a merged copy's changes are.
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

    /// The state in words, as the row shows it: `working`, `+1  unmerged`.
    var spokenState: String { state.spokenWord }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        typealias Grid = SidebarGridMetrics
        let height = bounds.height
        // In the sidebar level 2, one step in from its group; level 3 under a tab.
        let indent = depthIndent + tabIndent
        icon.frame = NSRect(
            x: indent + Grid.iconX(level: level, parentText: parentText) + (Grid.iconColumn - Dims.iconSize) / 2,
            y: (height - Dims.iconSize) / 2,
            width: Dims.iconSize,
            height: Dims.iconSize
        )
        let right = bounds.width - rightPadding
        let nameX = indent + Grid.nameX(level: level, parentText: parentText)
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

/// An action link under a row, such as Review or Forget.
struct RowAction {
    var title: String
    var hint: String?
    var isEnabled = true
    /// A muted link, such as Dismiss next to an accent one.
    var isMuted = false
    var run: () -> Void
}

/// Accent links under a row, wrapping onto a second line in a narrow sidebar:
/// `Review  Send to claude  Delete…`, `Forget  Show where it was`.
final class RowActionsView: FlippedView, DepthIndented {
    private let baseIndent: CGFloat
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    /// ``SidebarGridMetrics/levelStep`` under a copy listed under a tab's row.
    var tabIndent: CGFloat = 0 {
        didSet { if tabIndent != oldValue { needsLayout = true } }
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
                button.textFont = DesignTokens.Text.body.resized(to: WorktreeRowMetrics.actionFont)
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
        let indent = depthIndent + tabIndent + baseIndent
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

/// `EXTERNAL 3 ›`: the group of worktrees Drakkar did not make, at the bottom of the list, closed at first. The count
/// follows the label; the chevron stands in the column of the `⌄` of New workspace above.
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
        let chevronX = SplitChromeButton.moreMidX(width: bounds.width, trailingInset: SidebarGridMetrics.rightPadding)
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
