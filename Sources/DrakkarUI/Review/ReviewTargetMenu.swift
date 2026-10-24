import AppKit
import DrakkarCore
import DrakkarState

/// The list of review targets under the target chip: YOUR BRANCH, then WORKSPACES with each child
/// workspace indented under its parent, each with its agent status and `+N −M`, and EXTERNAL last.
///
/// Agents' copies with work sit under their parent as in the sidebar; clean ones are one line, "N clean
/// copies not listed".
///
/// ↑↓ move, Return or a click picks, Esc or a click outside closes.
final class ReviewTargetMenu: Surface, OverlayMenu {
    private let onPick: (WorkspaceModel) -> Void
    private var rows: [TargetMenuRow] = []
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
        dropShadow = DesignTokens.Shadow.menu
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
        func add(_ row: TargetMenuRow, height: CGFloat) {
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
        func row(_ workspace: WorkspaceModel, depth: Int) {
            var look = ReviewTargetLook(workspace, in: project)
            if workspace === current { look.useCounts(of: store) }
            let row = TargetRow(workspace: workspace, look: look, isCurrent: workspace === current)
            row.indent = CGFloat(depth) * Dims.targetChildIndent
            add(row, height: Dims.targetRowHeight)
        }
        func copies(under parent: WorkspaceModel, depth: Int) {
            let (shown, cleanLeftOut) = project.reviewCopies(under: parent, current: current)
            for copy in shown {
                add(
                    CopyTargetRow(copy: copy, in: project, depth: depth, isCurrent: copy === current),
                    height: Dims.targetCopyHeight
                )
            }
            guard cleanLeftOut > 0 else { return }
            let note = TextLabel(
                "\(cleanLeftOut) clean \(cleanLeftOut == 1 ? "copy" : "copies") not listed",
                style: DesignTokens.Text.caption,
                color: Theme.Color.textMuted
            )
            // Under the copies' names.
            let left = CGFloat(depth - 1) * Dims.targetChildIndent + SidebarGridMetrics.nameX(level: 1)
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

    private static let escapeKey: UInt16 = 53

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        // By its key code, as PopupMenu does: AppKit turns Esc into cancelOperation only while the app is active.
        if event.keyCode == Self.escapeKey {
            close()
            return
        }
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

/// A row of the target menu: highlighted by the pointer or the arrows, picks its target on click.
private class TargetMenuRow: Surface {
    let workspace: WorkspaceModel
    let isCurrent: Bool
    var onHover: (() -> Void)?
    var onPick: (() -> Void)?
    var isHighlighted = false {
        didSet { background = isHighlighted ? Theme.Color.surfaceSelected : nil }
    }

    init(workspace: WorkspaceModel, isCurrent: Bool) {
        self.workspace = workspace
        self.isCurrent = isCurrent
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        setAccessibilityRole(.menuItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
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

/// A target: status dot, name over its note and the `+N −M` chip, outlined in the accent on the current
/// target.
private final class TargetRow: TargetMenuRow {
    /// How far in a child workspace sits.
    var indent: CGFloat = 0
    override var isHighlighted: Bool {
        didSet { name.color = isHighlighted ? Theme.Color.textPrimary : Theme.Color.textBody }
    }
    private let dot: StatusDotView
    private let name: TextLabel
    private let note: TextLabel
    private let stat: Surface
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    /// Creates the row of `workspace` with `look`, its name, note, dot and counts; `isCurrent` for the
    /// review's target.
    init(workspace: WorkspaceModel, look: ReviewTargetLook, isCurrent: Bool) {
        dot = StatusDotView(look.dot, diameter: ReviewMetrics.targetDot)
        name = TextLabel(look.name, font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
        note = TextLabel(look.note, style: DesignTokens.Text.caption, color: look.noteColor)
        stat = Surface(
            border: isCurrent ? Theme.Color.accent : Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.xs
        )
        super.init(workspace: workspace, isCurrent: isCurrent)
        counts.attributedStringValue = look.counts(font: DesignTokens.Text.monoSmall.nsFont)
        stat.addSubview(counts)
        setAccessibilityLabel("\(look.name), \(look.note)")
        [dot, name, note, stat].forEach(addSubview)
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
        let textX = left + Dims.targetDot + Dims.targetRowGap
        let textWidth = max(0, statX - Dims.targetRowGap - textX)
        let nameHeight = name.fittingSize.height
        let top = (height - nameHeight - Dims.targetNoteLine) / 2
        name.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: Dims.targetNoteLine)
    }
}

/// An agent's copy under its parent: the sidebar's row of the copy, its `⑂` under the parent's name.
private final class CopyTargetRow: TargetMenuRow {
    private let row = AgentCopyRow(level: 1, rightPadding: ReviewMetrics.targetRowRight)

    /// Creates the row of `copy`, `depth` steps in: one under main or a top workspace.
    init(copy: WorkspaceModel, in project: ProjectStore, depth: Int, isCurrent: Bool) {
        super.init(workspace: copy, isCurrent: isCurrent)
        row.depthIndent = CGFloat(depth - 1) * ReviewMetrics.targetChildIndent
        row.show(
            name: SubagentCopy.rowName(branch: copy.branch, madeOn: copy.markerBranch, folder: copy.folderName),
            state: CopyStateDisplay(copy, in: project),
            hint: nil
        )
        setAccessibilityLabel("\(row.accessibilityLabel() ?? ""), \(row.spokenState)")
        addSubview(row)
    }

    override func layout() {
        super.layout()
        row.frame = bounds
    }

    // The menu row takes the clicks and the pointer, not the copy's row inside it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func accessibilityChildren() -> [Any]? { [] }
}
