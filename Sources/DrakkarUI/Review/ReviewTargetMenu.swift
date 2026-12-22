import AppKit
import DrakkarCore
import DrakkarModel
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
    private var rows: [MenuRowView] = []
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
            let label = MenuHeaderView(
                title: title,
                glyph: nil,
                glyphColor: Theme.Color.textMuted,
                icon: nil,
                trailing: nil
            )
            label.frame = NSRect(x: padding, y: y, width: width, height: Metrics.menuHeaderHeight)
            content.addSubview(label)
            y += Metrics.menuHeaderHeight
        }
        func add(_ workspace: WorkspaceModel, shows shown: any TargetRowContent, height: CGFloat) {
            var item = MenuItem(shown.spokenLabel)
            item.tick = workspace === current
            item.isCurrent = workspace === current
            item.makeContent = { shown }
            let row = MenuRowView(item: item, entryIndex: rows.count)
            row.frame = NSRect(x: padding, y: y, width: width, height: height)
            row.onHover = { [weak self, weak row] in
                guard let self, let row, let index = self.rows.firstIndex(where: { $0 === row }) else { return }
                self.highlight(index)
            }
            row.onPick = { [weak self] _ in self?.pick(workspace) }
            content.addSubview(row)
            rows.append(row)
            y += height
        }
        func row(_ workspace: WorkspaceModel, depth: Int) {
            var look = ReviewTargetLook(workspace, in: project)
            if workspace === current { look.useCounts(of: store) }
            let row = TargetRow(look: look)
            row.indent = MenuTick.column + WorkspaceRowContent.indent(ofDepth: depth)
            add(workspace, shows: row, height: Dims.targetRowHeight)
        }
        func copies(under parent: WorkspaceModel, depth: Int) {
            let (shown, cleanLeftOut) = project.reviewCopies(under: parent, current: current)
            for copy in shown {
                add(copy, shows: CopyTargetRow(copy: copy, in: project, depth: depth), height: Dims.targetCopyHeight)
            }
            guard cleanLeftOut > 0 else { return }
            let note = TextLabel(
                plural(cleanLeftOut, "clean copy", "clean copies") + " not listed",
                style: DesignTokens.Text.caption,
                color: Theme.Color.textMuted
            )
            // Under the copies' names.
            let left =
                MenuTick.column + WorkspaceRowContent.indent(ofDepth: depth - 1) + SidebarGridMetrics.nameX(level: 1)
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
            let divider = MenuDivider.view()
            divider.frame = MenuDivider.frame(top: y, width: width).offsetBy(dx: padding, dy: 0)
            content.addSubview(divider)
            y += MenuDivider.height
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
        highlight(rows.firstIndex { $0.item.isCurrent } ?? 0)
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
            if let highlighted, rows.indices.contains(highlighted) { rows[highlighted].onPick?(false) }
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private protocol TargetRowContent: MenuRowContent {
    var spokenLabel: String { get }
}

/// A target: status dot, name over its note and the `+N −M` chip.
private final class TargetRow: FlippedView, TargetRowContent {
    /// How far in a child workspace sits.
    var indent: CGFloat = 0
    let spokenLabel: String
    private let dot: StatusDotView
    private let name: TextLabel
    private let note: TextLabel
    private let stat: Surface
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(look: ReviewTargetLook) {
        dot = StatusDotView(look.dot, diameter: ReviewMetrics.targetDot)
        name = TextLabel(look.name, font: DesignTokens.Text.bodyStrong.nsFont, color: Theme.Color.textBody)
        note = TextLabel(look.note, style: DesignTokens.Text.caption, color: look.noteColor)
        stat = Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        spokenLabel = look.note.isEmpty ? look.name : "\(look.name), \(look.note)"
        super.init(frame: .zero)
        counts.attributedStringValue = look.counts(font: DesignTokens.Text.monoSmall.nsFont)
        stat.addSubview(counts)
        [dot, name, note, stat].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(isLit: Bool) {
        name.color = isLit ? Theme.Color.textPrimary : Theme.Color.textBody
    }

    override func layout() {
        super.layout()
        typealias Dims = ReviewMetrics
        let height = bounds.height
        let dotSize = Dims.targetDot
        let left = indent + WorkspaceRowContent.dotX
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
        let textX = indent + WorkspaceRowContent.textX
        let textWidth = max(0, statX - Dims.targetRowGap - textX)
        let nameHeight = name.fittingSize.height
        // Without a note the name stands alone in the middle, as on the sidebar's row.
        let top = (height - nameHeight - (note.stringValue.isEmpty ? 0 : Dims.targetNoteLine)) / 2
        name.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
        note.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: Dims.targetNoteLine)
    }
}

/// An agent's copy under its parent: the sidebar's row of the copy, its `⑂` under the parent's name.
private final class CopyTargetRow: FlippedView, TargetRowContent {
    private let row = AgentCopyRow(level: 1, rightPadding: ReviewMetrics.targetRowRight)
    let spokenLabel: String

    /// Creates the row of `copy`, `depth` steps in: one under main or a top workspace.
    init(copy: WorkspaceModel, in project: ProjectStore, depth: Int) {
        row.depthIndent = MenuTick.column + WorkspaceRowContent.indent(ofDepth: depth - 1)
        row.show(copy: copy, in: project, state: CopyStateDisplay(copy, in: project))
        spokenLabel = "\(row.accessibilityLabel() ?? ""), \(row.spokenState)"
        super.init(frame: .zero)
        addSubview(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(isLit: Bool) {}

    override func layout() {
        super.layout()
        row.frame = bounds
        row.layoutSubtreeIfNeeded()
        toolTip = row.toolTip
    }

    // The menu row takes the clicks and the pointer, not the copy's row inside it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityChildren() -> [Any]? { [] }
}
