import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the worktree rows, from `Main.dc.html`, block
/// "Worktree: копии агентов, пропавшие папки, External, связанные воркспейсы".
enum WorktreeRowMetrics {
    /// `⑂ N agent worktrees`: `padding-left: 30px`, the chevron hangs 14 to the left of it.
    static let groupIndent: CGFloat = 30
    static let chevronX: CGFloat = 16
    static let chevronSize: CGFloat = 10
    /// The chevron's `margin-right: 4px`.
    static let chevronGap: CGFloat = 4
    /// A copy's row: `padding-left: 44px`.
    static let copyIndent: CGFloat = 44
    /// Under a tab's row the group and its copies sit one step in, the `⑂` under the tab's name:
    /// `padding-left` 52 and 66 against 30 and 44 (`Main.dc.html`, "Worktrees").
    static let tabStep: CGFloat = 22
    /// The `⑂` icon: 13 points in a 14-point column.
    static let iconColumn: CGFloat = 14
    static let iconSize: CGFloat = 13
    /// Gap between the icon, the name and the state (`gap: 8px`), and the right padding.
    static let gap: CGFloat = 8
    static let rightPadding: CGFloat = 10
    /// The copy's folder name, mono 12.
    static let nameFont: Double = 12
    /// Dot and word of a state: 7-point dot, `gap: 6px`.
    static let stateGap: CGFloat = 6
    /// The links under a row: 11.5 points on 18-point lines, `gap: 2px 10px`, `padding-bottom: 4px`.
    static let actionFont: Double = 11.5
    static let actionLine: CGFloat = 18
    static let actionGapX: CGFloat = 10
    static let actionGapY: CGFloat = 2
    static let actionBottom: CGFloat = 4
    /// Left edge of the links: under a copy's name, or under a workspace's name.
    static let copyActionIndent: CGFloat = 70
    static let workspaceActionIndent: CGFloat = 30
    /// EXTERNAL's chevron sits left of the label (`margin-left: -14px` on `padding: 0 10px`), pulled in
    /// to stay inside the sidebar's clip.
    static let externalChevronX: CGFloat = -2
    static let labelPadding: CGFloat = 10
    static let countWidth: CGFloat = 30
    /// The lock after an external worktree's name.
    static let lockSize: CGFloat = 12
    static let lockGap: CGFloat = 6
}

/// What the right end of a copy's row shows: its state, or `missing`.
enum CopyStateDisplay: Equatable {
    case state(AgentCopyState)
    /// `+24 −3 working`: an agent works in a copy that holds lines its parent lacks.
    case workingWithChanges(additions: Int, deletions: Int)
    /// `2 agent files` in place of `unmerged`: agent-file edits not carried are all the copy holds.
    case agentFiles(Int)
    case missing

    /// `working` while its subagent runs, whatever the copy holds, with its counts; once it stopped
    /// the usual state: `unmerged` (`2 agent files` when they are all it holds), `clean` when nothing is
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
}

/// A copy's state at the end of its row: `● working`, `+24 −3 unmerged`, `2 agent files`, `○ abandoned`,
/// `no agent running`, `○ merged`, `○ clean`, `○ missing`.
final class CopyStateView: FlippedView {
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let word = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private var display: CopyStateDisplay?
    private var isUnseen = false

    init() {
        super.init(frame: .zero)
        addSubview(dot)
        addSubview(word)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The state in words, as the row shows it: `working`, `+1 unmerged`.
    var spokenWord: String { word.stringValue }

    /// Shows `display`; `unseen` puts a done dot in a ring before it: a subagent finished in the copy and
    /// the user has not looked at it in Review.
    func show(_ display: CopyStateDisplay, unseen: Bool = false) {
        guard display != self.display || unseen != isUnseen else { return }
        self.display = display
        isUnseen = unseen
        dot.isHidden = false
        dot.ringColor = Theme.Color.statusIdle
        word.use(DesignTokens.Text.caption)
        word.color = Theme.Color.textMuted
        style(display)
        dot.showsUnseenRing = unseen
        if unseen {
            dot.isHidden = false
            dot.style = .done
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Sets the dot and the word of `display`.
    private func style(_ display: CopyStateDisplay) {
        switch display {
        case .missing:
            dot.style = .idle
            dot.ringColor = Theme.Color.statusError
            word.color = Theme.Color.statusError
            word.stringValue = "missing"
        case .state(.working):
            dot.style = .working
            word.stringValue = "working"
        case .workingWithChanges(let additions, let deletions):
            dot.style = .working
            word.attributedStringValue = Self.counted("working", additions: additions, deletions: deletions)
        case .state(.abandoned):
            dot.style = .idle
            dot.ringColor = Theme.Color.statusWaiting
            word.color = Theme.Color.statusWaiting
            word.stringValue = "abandoned"
        case .state(.unmerged(let additions, let deletions)):
            dot.isHidden = true
            word.attributedStringValue = Self.counted("unmerged", additions: additions, deletions: deletions)
        case .agentFiles(let count):
            dot.isHidden = true
            let files = count == 1 ? "1 agent file" : "\(count) agent files"
            word.attributedStringValue = Self.counted(files, additions: 0, deletions: 0)
        case .state(.noAgentRunning):
            dot.isHidden = true
            word.stringValue = "no agent running"
        case .state(.merged):
            dot.style = .idle
            word.stringValue = "merged"
        case .state(.clean):
            dot.style = .idle
            word.stringValue = "clean"
        }
    }

    /// `+24 −3 unmerged`, `+24 −3 working` in mono: the counts green and red, the word muted.
    private static func counted(_ word: String, additions: Int, deletions: Int) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString()
        func append(_ string: String, _ color: RGBA) {
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor]))
        }
        if additions > 0 { append("+\(additions)", Theme.Color.statusDone) }
        if deletions > 0 { append((additions > 0 ? " " : "") + "−\(deletions)", Theme.Color.statusError) }
        // The board's `gap: 6px` between the counts and the word, as two spaces of mono 11.
        append(text.length > 0 ? "  \(word)" : word, Theme.Color.textMuted)
        return text
    }

    override var intrinsicContentSize: NSSize {
        let dotWidth = dot.isHidden ? 0 : Metrics.dotMedium + WorktreeRowMetrics.stateGap
        return NSSize(width: dotWidth + word.fittingWidth, height: word.fittingSize.height)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func layout() {
        super.layout()
        let size = Metrics.dotMedium
        dot.frame = NSRect(x: 0, y: (bounds.height - size) / 2, width: size, height: size)
        let x = dot.isHidden ? 0 : size + WorktreeRowMetrics.stateGap
        place(word, x: x, height: bounds.height, width: bounds.width - x)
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
    /// ``WorktreeRowMetrics/tabStep`` under a tab's row, 0 under the workspace's.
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
    /// The row shows its copies' most important state (`Main.dc.html`): one that outranks clean and
    /// merged stays before `28 clean · Clean up`, which stands for those two on its own.
    ///
    /// `unseen`: a closed row's copy holds a finish the user has not seen, which its dot shows in a ring.
    func show(count: Int, isOpen: Bool, rollup: CopyStateDisplay?, clean: Int?, unseen: Bool = false) {
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        title.stringValue = count == 1 ? "1 agent worktree" : "\(count) agent worktrees"
        let showsClean = (clean ?? 0) > 0
        cleanCount.isHidden = !showsClean
        cleanUp.isHidden = !showsClean
        self.clean = clean ?? 0
        if showsClean { cleanCount.stringValue = "\(self.clean) clean ·" }
        let saysClean = rollup == .state(.clean) || rollup == .state(.merged)
        state.isHidden = rollup == nil || (showsClean && saysClean && !unseen)
        if let rollup { state.show(rollup, unseen: unseen) }
        toolTip = isOpen ? "Hide the copies agents made here" : "Show the copies agents made here"
        isShownOpen = isOpen
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        let height = bounds.height
        let chevronTop = (height - Dims.chevronSize) / 2
        let chevronX = depthIndent + tabIndent + Dims.chevronX
        chevron.frame = NSRect(x: chevronX, y: chevronTop, width: Dims.chevronSize, height: Dims.chevronSize)
        let iconX = chevronX + Dims.chevronSize + Dims.chevronGap + Dims.gap
        let iconTop = (height - Dims.iconSize) / 2
        let iconInset = (Dims.iconColumn - Dims.iconSize) / 2
        icon.frame = NSRect(x: iconX + iconInset, y: iconTop, width: Dims.iconSize, height: Dims.iconSize)
        let titleX = iconX + Dims.iconColumn + Dims.gap
        var right = bounds.width - Dims.rightPadding
        let stateWidth = state.isHidden ? 0 : state.intrinsicContentSize.width
        if !cleanUp.isHidden {
            let width = cleanUp.intrinsicContentSize.width
            cleanUp.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + Dims.gap
            let countWidth = cleanCount.fittingWidth
            // The title and the state outrank `28 clean ·`: a narrow row keeps only the link, its
            // tooltip the count.
            let keepsCount = ByAgentFit.keeps(
                name: title.fittingWidth,
                others: width + Dims.gap + (state.isHidden ? 0 : stateWidth + Dims.gap),
                byAgent: countWidth + Dims.gap,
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

/// One agent's copy under an open `⑂` row: icon, folder name in mono, state.
final class AgentCopyRow: Surface, DepthIndented {
    var onOpen: (() -> Void)?
    var depthIndent: CGFloat = 0 {
        didSet { if depthIndent != oldValue { needsLayout = true } }
    }
    /// ``WorktreeRowMetrics/tabStep`` under a tab's row, 0 under the workspace's.
    var tabIndent: CGFloat = 0 {
        didSet { if tabIndent != oldValue { needsLayout = true } }
    }
    /// Opens the row menu at a point in window coordinates.
    var onMenu: ((NSPoint) -> Void)?
    private let icon = IconView(.worktree, size: WorktreeRowMetrics.iconSize)
    private let name: TextLabel
    private let state = CopyStateView()
    /// The press began on this row as a plain click.
    private var isPressed = false

    init() {
        let font = DesignTokens.Text.code.resized(to: WorktreeRowMetrics.nameFont)
        name = TextLabel("", font: font, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        // Copies share a prefix (`agent-`, `wf_`) and differ at the end, which a cut keeps.
        name.lineBreakMode = .byTruncatingMiddle
        showsPointingHand = true
        [icon, name, state].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the copy; `stateHint` is the tooltip of its state, such as where a merged copy's changes are.
    ///
    /// `unseen`: its subagent finished and the user has not opened it in Review; a done dot in a ring.
    func show(
        name: String,
        state display: CopyStateDisplay,
        hint: String,
        stateHint: String? = nil,
        unseen: Bool = false
    ) {
        self.name.stringValue = name
        state.show(display, unseen: unseen)
        state.toolTip = stateHint
        toolTip = hint
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        let height = bounds.height
        let inset = (Dims.iconColumn - Dims.iconSize) / 2
        let copyIndent = depthIndent + tabIndent + Dims.copyIndent
        icon.frame = NSRect(
            x: copyIndent + inset,
            y: (height - Dims.iconSize) / 2,
            width: Dims.iconSize,
            height: Dims.iconSize
        )
        let width = state.intrinsicContentSize.width
        let right = bounds.width - Dims.rightPadding
        state.frame = NSRect(x: right - width, y: 0, width: width, height: height)
        let nameX = copyIndent + Dims.iconColumn + Dims.gap
        place(name, x: nameX, height: height, width: max(0, right - width - Dims.gap - nameX))
    }

    override func mouseUp(with event: NSEvent) {
        let isClick = isPressed && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if isClick { onOpen?() }
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    /// The copy's folder name, as the row reads.
    override func accessibilityLabel() -> String? { name.stringValue }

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
    var hint: String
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
    /// ``WorktreeRowMetrics/tabStep`` under a copy listed under a tab's row.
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

/// `› EXTERNAL  3`: the closed group of worktrees Drakkar did not make, at the bottom of the list.
final class ExternalHeader: Surface {
    var onToggle: (() -> Void)?
    private let chevron = IconView(.chevronRight, size: WorktreeRowMetrics.chevronSize)
    private let label = SectionLabel()
    private let count = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    init() {
        super.init()
        showsPointingHand = true
        label.text = "EXTERNAL"
        count.alignment = .right
        [chevron, label, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(count: Int, isOpen: Bool) {
        chevron.icon = isOpen ? .chevronDown : .chevronRight
        self.count.stringValue = "\(count)"
        toolTip =
            isOpen
            ? "Hide the worktrees of this repository that Drakkar did not make"
            : "Worktrees of this repository that Drakkar did not make"
    }

    override func layout() {
        super.layout()
        typealias Dims = WorktreeRowMetrics
        let height = bounds.height
        chevron.frame = NSRect(
            x: Dims.externalChevronX,
            y: (height - Dims.chevronSize) / 2,
            width: Dims.chevronSize,
            height: Dims.chevronSize
        )
        label.frame = bounds
        place(
            count,
            x: bounds.width - Dims.labelPadding - Dims.countWidth,
            height: height,
            width: Dims.countWidth
        )
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onToggle?() }
    }

    override func mouseDown(with event: NSEvent) {}
}
