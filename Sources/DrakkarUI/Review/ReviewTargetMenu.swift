import AppKit
import DrakkarCore
import DrakkarState

/// The list of review targets under the target chip: YOUR BRANCH, then WORKSPACES with each child
/// workspace indented under its parent and marked "by claude", each with its agent status and `+N −M`
/// (`Git.dc.html`, "Proposal — agent workspaces", block 1), and EXTERNAL last (`Git.dc.html`,
/// "Proposal: worktrees in Review", block 1).
///
/// Agents' copies with work sit under their parent as in the sidebar; clean ones are one line, "N clean
/// copies not listed" (`Git.dc.html`, "Proposal — agent worktrees in the Review target list").
///
/// ↑↓ move, Return or a click picks, Esc or a click outside closes (`ReviewMode.dc.html`, state 3).
final class ReviewTargetMenu: Surface, OverlayMenu {
    private let onPick: (WorkspaceModel) -> Void
    private var rows: [TargetRow] = []
    private var highlighted: Int?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?
    private var contentHeight: CGFloat = 0
    /// The rows; they scroll when the window is too short for all of them.
    private let content = FlippedView()
    private let scrollView = ChromeScrollView()

    /// Creates the menu of the copies of `project`, the target of `store` marked.
    ///
    /// `onPick` runs after the menu closed.
    init(project: ProjectStore, store: ReviewStore, onPick: @escaping (WorkspaceModel) -> Void) {
        self.onPick = onPick
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = content
        addSubview(scrollView)
        build(project: project, store: store)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func build(project: ProjectStore, store: ReviewStore) {
        let current = store.target
        typealias Dims = ReviewMetrics
        let padding = Dims.targetMenuPadding
        let width = Dims.targetMenuWidth - padding * 2
        var y = padding
        func header(_ title: String) {
            let label = MenuCaps(title)
            label.frame = NSRect(x: padding, y: y, width: width, height: Dims.targetHeaderHeight)
            content.addSubview(label)
            y += Dims.targetHeaderHeight
        }
        func row(_ workspace: WorkspaceModel, depth: Int, copyState: AgentCopyState? = nil) {
            var look = ReviewTargetLook(workspace, in: project)
            if workspace === current { look.useCounts(of: store) }
            let row = TargetRow(
                workspace: workspace,
                look: look,
                isCurrent: workspace === current,
                copyState: copyState
            )
            row.indent = CGFloat(depth) * Dims.targetChildIndent
            let height = copyState == nil ? Dims.targetRowHeight : Dims.targetCopyHeight
            row.frame = NSRect(x: padding, y: y, width: width, height: height)
            row.onHover = { [weak self, weak row] in
                guard let self, let row, let index = self.rows.firstIndex(where: { $0 === row }) else { return }
                self.highlight(index)
            }
            row.onPick = { [weak self, weak row] in
                guard let row else { return }
                self?.pick(row.workspace)
            }
            content.addSubview(row)
            rows.append(row)
            y += height
        }
        func copies(under parent: WorkspaceModel, depth: Int) {
            let (shown, cleanLeftOut) = project.reviewCopies(under: parent, current: current)
            for copy in shown { row(copy, depth: depth, copyState: copy.copyState ?? .clean) }
            guard cleanLeftOut > 0 else { return }
            let note = TextLabel(
                "\(cleanLeftOut) clean \(cleanLeftOut == 1 ? "copy" : "copies") not listed",
                style: DesignTokens.Text.caption,
                color: Theme.Color.textMuted
            )
            let left =
                CGFloat(depth) * Dims.targetChildIndent + Dims.targetRowLeft + Dims.targetCopyIcon + Dims.targetCopyGap
            note.frame = NSRect(
                x: padding + left,
                y: y + Dims.targetCopyNoteTop,
                width: width - left,
                height: Dims.targetNoteLine
            )
            content.addSubview(note)
            y += Dims.targetCopyNoteHeight
        }
        func divider() {
            let divider = Surface(background: Theme.Color.borderControl)
            y += Dims.targetDividerMargin
            divider.frame = NSRect(
                x: padding + Dims.targetDividerInset,
                y: y,
                width: width - Dims.targetDividerInset * 2,
                height: 1
            )
            content.addSubview(divider)
            y += 1 + Dims.targetDividerMargin
        }
        header("YOUR BRANCH")
        row(project.main, depth: 0)
        copies(under: project.main, depth: 1)
        if !project.workspaces.isEmpty {
            divider()
            header("WORKSPACES")
            for (workspace, depth) in project.workspaceTree {
                row(workspace, depth: depth)
                copies(under: workspace, depth: depth + 1)
            }
        }
        if !project.externalWorktrees.isEmpty {
            divider()
            header("EXTERNAL")
            for external in project.externalWorktrees { row(external, depth: 0) }
        }
        y += padding
        contentHeight = y
        content.frame = NSRect(x: 0, y: 0, width: Dims.targetMenuWidth, height: y)
        highlight(rows.firstIndex { $0.isCurrent } ?? 0)
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
    }

    /// Shows the menu under `anchor` (window coordinates); `onClose` runs when it closes for any reason.
    func show(in window: NSWindow, below anchor: NSRect, onClose: @escaping () -> Void) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor, from: nil)
        let width = ReviewMetrics.targetMenuWidth
        var origin = NSPoint(x: rect.minX, y: rect.maxY + ReviewMetrics.targetMenuGap)
        origin.x = max(DesignTokens.Space.s8, min(origin.x, host.bounds.width - width - DesignTokens.Space.s8))
        let height = min(contentHeight, host.bounds.height - origin.y - DesignTokens.Space.s8)
        frame = NSRect(origin: origin, size: NSSize(width: width, height: max(0, height)))
        scrollView.frame = bounds
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: self)
        // After present: before it the scroll view has no window and its clip view may not be tiled.
        reveal(highlighted)
    }

    /// Closes the menu without picking.
    func close() {
        guard let host else { return }
        self.host = nil
        host.dismiss(self)
        onClose?()
        onClose = nil
    }

    private func pick(_ workspace: WorkspaceModel) {
        close()
        onPick(workspace)
    }

    private func highlight(_ index: Int?) {
        for (offset, row) in rows.enumerated() { row.isHighlighted = offset == index }
        highlighted = index
    }

    /// Scrolls the row at `index` into view; the pointer's highlight does not scroll.
    private func reveal(_ index: Int?) {
        guard let index, rows.indices.contains(index) else { return }
        content.scrollToVisible(rows[index].frame)
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .downArrow?:
            highlight(((highlighted ?? -1) + 1) % max(rows.count, 1))
            reveal(highlighted)
        case .upArrow?:
            highlight(((highlighted ?? rows.count) - 1 + rows.count) % max(rows.count, 1))
            reveal(highlighted)
        case .carriageReturn?, .enter?:
            if let highlighted, rows.indices.contains(highlighted) { pick(rows[highlighted].workspace) }
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// A caps group label of the target menu: YOUR BRANCH, WORKSPACES, EXTERNAL.
private final class MenuCaps: FlippedView {
    private let label: TextLabel

    init(_ title: String) {
        label = TextLabel(title, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
        label.attributedStringValue = NSAttributedString(
            string: title,
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.size * DesignTokens.Text.labelCaps.tracking,
            ]
        )
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        label.frame = NSRect(
            x: ReviewMetrics.targetRowLeft,
            y: (bounds.height - height) / 2,
            width: bounds.width - ReviewMetrics.targetRowLeft,
            height: height
        )
    }
}

/// A target: status dot, name over its note, "by claude" for a workspace an agent asked for, and the
/// `+N −M` chip, outlined in the accent on the current target.
///
/// An agent's copy is one line: ⑂, its name in mono and its state word.
private final class TargetRow: Surface {
    let workspace: WorkspaceModel
    let isCurrent: Bool
    /// How far in a child workspace sits.
    var indent: CGFloat = 0
    var onHover: (() -> Void)?
    var onPick: (() -> Void)?
    var isHighlighted = false {
        didSet {
            background = isHighlighted ? Theme.Color.surfaceSelected : nil
            name.color = isHighlighted ? Theme.Color.textPrimary : Theme.Color.textBody
        }
    }
    private let dot: StatusDotView
    /// ⑂ in place of the dot on an agent's copy.
    private let fork = IconView(.worktree, size: ReviewMetrics.targetCopyIcon)
    private let isCopy: Bool
    private let name: TextLabel
    private let note: TextLabel
    private let stat: Surface
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let byAgent = TextLabel("by claude", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)

    /// Creates the row of `workspace`.
    ///
    /// - Parameters:
    ///   - workspace: The target the row picks.
    ///   - look: Its name, note, dot and counts.
    ///   - isCurrent: True for the review's target.
    ///   - copyState: The state of an agent's copy, `nil` for the main checkout or a workspace.
    init(
        workspace: WorkspaceModel,
        look: ReviewTargetLook,
        isCurrent: Bool,
        copyState: AgentCopyState? = nil
    ) {
        self.workspace = workspace
        self.isCurrent = isCurrent
        isCopy = copyState != nil
        dot = StatusDotView(look.dot, diameter: ReviewMetrics.targetDot)
        let font = copyState == nil ? DesignTokens.Text.bodyStrong.nsFont : DesignTokens.Text.code.nsFont
        name = TextLabel(look.name, font: font, color: Theme.Color.textBody)
        if let copyState {
            let (word, color) = Self.word(for: copyState)
            note = TextLabel(word, style: DesignTokens.Text.caption, color: color)
        } else {
            note = TextLabel(look.note, style: DesignTokens.Text.caption, color: look.noteColor)
        }
        stat = Surface(
            border: isCurrent ? Theme.Color.accent : Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.xs
        )
        super.init(cornerRadius: DesignTokens.Radius.sm)
        counts.attributedStringValue = look.counts(font: DesignTokens.Text.monoSmall.nsFont)
        stat.addSubview(counts)
        showsPointingHand = true
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel("\(look.name), \(note.stringValue)")
        byAgent.isHidden = isCopy || workspace.createdBy != .agent
        dot.isHidden = isCopy
        fork.isHidden = !isCopy
        [dot, fork, name, note, byAgent, stat].forEach(addSubview)
    }

    /// The state word of a copy and its colour, as at the end of its sidebar row.
    private static func word(for state: AgentCopyState) -> (String, RGBA) {
        switch state {
        case .working: ("working", Theme.Color.statusWorking)
        case .abandoned: ("abandoned", Theme.Color.statusWaiting)
        case .unmerged: ("unmerged", Theme.Color.textMuted)
        case .noAgentRunning: ("no agent running", Theme.Color.textMuted)
        case .merged: ("merged", Theme.Color.textMuted)
        case .clean: ("clean", Theme.Color.textMuted)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let height = bounds.height
        let dotSize = Dims.targetDot
        let left = indent + Dims.targetRowLeft
        dot.frame = NSRect(x: left, y: (height - dotSize) / 2, width: dotSize, height: dotSize)
        let countsWidth = counts.fittingWidth
        let statWidth = countsWidth + Dims.targetStatPadding * 2
        let statX = bounds.width - Dims.targetRowRight - statWidth
        stat.frame = NSRect(
            x: statX,
            y: (height - Dims.targetStatHeight) / 2,
            width: statWidth,
            height: Dims.targetStatHeight
        )
        let countsHeight = counts.fittingSize.height
        counts.frame = NSRect(
            x: Dims.targetStatPadding,
            y: (Dims.targetStatHeight - countsHeight) / 2,
            width: countsWidth,
            height: countsHeight
        )
        if isCopy {
            layoutCopy(left: left, statX: statX)
            return
        }
        let textX = left + Dims.targetDot + Dims.targetRowGap
        let textWidth = max(0, statX - Dims.targetRowGap - textX)
        let nameHeight = name.fittingSize.height
        let top = (height - nameHeight - Dims.targetNoteLine) / 2
        var nameWidth = textWidth
        if !byAgent.isHidden {
            let width = byAgent.fittingWidth
            let byHeight = byAgent.fittingSize.height
            let byX = max(textX, statX - Dims.targetByAgentGap - width)
            byAgent.frame = NSRect(x: byX, y: top + (nameHeight - byHeight) / 2, width: width, height: byHeight)
            nameWidth = max(0, byX - Dims.targetByAgentGap - textX)
        }
        name.frame = NSRect(x: textX, y: top, width: nameWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: Dims.targetNoteLine)
    }

    /// ⑂, the name and its state word on one line; the word keeps its width, the name gives way.
    private func layoutCopy(left: CGFloat, statX: CGFloat) {
        typealias Dims = ReviewMetrics
        let height = bounds.height
        fork.frame = NSRect(
            x: left,
            y: (height - Dims.targetCopyIcon) / 2,
            width: Dims.targetCopyIcon,
            height: Dims.targetCopyIcon
        )
        let textX = left + Dims.targetCopyIcon + Dims.targetCopyGap
        let right = statX - Dims.targetRowGap
        let wordWidth = note.fittingWidth
        let nameHeight = name.fittingSize.height
        let nameWidth = min(name.fittingWidth, max(0, right - textX - Dims.targetCopyGap - wordWidth))
        name.frame = NSRect(x: textX, y: (height - nameHeight) / 2, width: nameWidth, height: nameHeight)
        let wordHeight = note.fittingSize.height
        let wordX = textX + nameWidth + Dims.targetCopyGap
        note.frame = NSRect(
            x: wordX,
            y: (height - wordHeight) / 2,
            width: max(0, min(wordWidth, right - wordX)),
            height: wordHeight
        )
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
    }

    // The click catcher under the menu shows the arrow over the whole window; the row on top wins
    // the cursor update.
    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPick?()
    }

    override func mouseDown(with event: NSEvent) {}
}
