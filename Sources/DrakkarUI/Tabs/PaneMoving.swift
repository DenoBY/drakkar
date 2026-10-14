import AppKit
import DrakkarCore
import DrakkarState

/// Sizes and colours of moving a pane, from `PaneToTab.dc.html`.
enum PaneDragMetrics {
    /// The mouse moves this far with the button down before a press on the header becomes a drag,
    /// so a click on the header only focuses the pane.
    static let threshold: CGFloat = 4
    /// How close to the edge between two tabs a drop opens a new tab there.
    static let gapReach: CGFloat = 10
    /// Tabs that take nothing fade to 40 % (`opacity: .4`).
    static let fadedAlpha: CGFloat = 0.4
    /// The copy of the header sits below and right of the mouse (`margin: 10px 0 0 14px`).
    static let ghostOffset = NSPoint(x: 14, y: 10)
    /// The copy of the header: 28 tall, `padding: 0 12px; gap: 8px`, 6-point corners, 96 % opaque.
    static let ghostHeight: CGFloat = 28
    static let ghostPadding: CGFloat = 12
    static let ghostGap: CGFloat = 8
    static let ghostRadius: CGFloat = 6
    static let ghostAlpha: CGFloat = 0.96
    /// The rule between the header and the hint: 1×14.
    static let ruleHeight: CGFloat = 14
    /// The copy is lighter than any surface token so it reads above the panes (`#3A3D40`,
    /// border `#5C6166`, which is also the rule's colour).
    static let ghostFill = RGBA(hex: 0x3A3D40)
    static let ghostBorder = RGBA(hex: 0x5C6166)
    /// The insertion marker: 3 wide in a 2-point ring of the strip's colour, 5 from the strip's edges.
    static let markerWidth: CGFloat = 3
    static let markerRing: CGFloat = 2
    static let markerInset: CGFloat = 5
    /// The Move to list opens 16 points in from the header's left edge, just under it.
    static let listInset: CGFloat = 16
    static let listGap: CGFloat = 4
    static let escapeKey: UInt16 = 53
}

/// What a dragged pane header would do if dropped where the mouse is.
enum PaneDrop: Equatable {
    /// Nothing lights; a drop cancels.
    case none
    /// A new tab in the gap at `x` of the strip.
    case newTab(PaneDestination, x: CGFloat)
    /// The right half of the tab with this id.
    case tab(UUID)
    /// A tab that does not take the pane: one of another copy, or not a terminal tab.
    case refused(UUID)
}

/// The orange bar in the gap where a dropped pane opens a new tab.
final class PaneDropMarker: Surface {
    private let bar = Surface(background: Theme.Color.accent, cornerRadius: PaneDragMetrics.markerWidth / 2)

    init() {
        let ring = PaneDragMetrics.markerRing
        super.init(
            background: Theme.Color.surfaceSidebar,
            cornerRadius: PaneDragMetrics.markerWidth / 2 + ring
        )
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The marker's frame for the edge at `x` of a strip `height` tall.
    static func frame(at x: CGFloat, height: CGFloat) -> NSRect {
        let ring = PaneDragMetrics.markerRing
        let width = PaneDragMetrics.markerWidth + ring * 2
        let inset = PaneDragMetrics.markerInset - ring
        return NSRect(x: x - width / 2, y: inset, width: width, height: max(0, height - inset * 2))
    }

    override func layout() {
        super.layout()
        bar.frame = bounds.insetBy(dx: PaneDragMetrics.markerRing, dy: PaneDragMetrics.markerRing)
    }
}

/// The copy of a pane header that follows the mouse while it is dragged, with what a drop would do.
private final class PaneDragGhost: Surface {
    private let glyph: TextLabel
    private let name: TextLabel
    private let path: TextLabel
    private let rule = Surface(background: PaneDragMetrics.ghostBorder)
    private let hint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init(_ parts: PaneHeaderParts) {
        glyph = TextLabel(parts.glyph, font: DesignTokens.Text.small.nsFont, color: parts.glyphColor)
        name = TextLabel(parts.name, style: DesignTokens.Text.small, color: Theme.Color.textBody)
        path = TextLabel(parts.path, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(
            background: PaneDragMetrics.ghostFill,
            border: PaneDragMetrics.ghostBorder,
            cornerRadius: PaneDragMetrics.ghostRadius
        )
        alphaValue = PaneDragMetrics.ghostAlpha
        [glyph, name, path, rule, hint].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows what a drop would do; a refusal is muted, a move is lit.
    func show(_ text: String, refused: Bool) {
        hint.stringValue = text
        hint.color = refused ? Theme.Color.textMuted : Theme.Color.statusWaiting
        needsLayout = true
    }

    private var parts: [NSView] { [glyph, name, path, rule, hint] }

    private func width(of view: NSView) -> CGFloat {
        (view as? TextLabel)?.fittingWidth ?? 1
    }

    var fittingWidth: CGFloat {
        let content = parts.map(width(of:)).reduce(0, +)
        return ceil(content + PaneDragMetrics.ghostGap * CGFloat(parts.count - 1) + PaneDragMetrics.ghostPadding * 2)
    }

    override func layout() {
        super.layout()
        var x = PaneDragMetrics.ghostPadding
        for view in parts {
            let width = width(of: view)
            if view === rule {
                let height = PaneDragMetrics.ruleHeight
                rule.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
            } else {
                place(view, x: x, height: bounds.height, width: width)
            }
            x += width + PaneDragMetrics.ghostGap
        }
    }
}

/// One drag of a pane header: the lifted pane, the faded tabs and the copy under the mouse.
@MainActor
private final class PaneDragSession {
    private weak var view: PaneView?
    private let strip: TabStripView
    private let ghost: PaneDragGhost

    init(pane: PaneModel, view: PaneView, strip: TabStripView, window: NSWindow) {
        self.view = view
        self.strip = strip
        ghost = PaneDragGhost(view.headerParts)
        view.isLifted = true
        strip.beginPaneDrag(pane)
        OverlayHost.of(window)?.addSubview(ghost)
    }

    /// Follows the mouse at `point`, in window coordinates.
    func move(to point: NSPoint, drop: PaneDrop, hint: String) {
        var refused = false
        if case .refused = drop { refused = true }
        strip.showPaneDrop(drop)
        ghost.show(hint, refused: refused)
        if let host = ghost.superview {
            let local = host.convert(point, from: nil)
            ghost.frame = NSRect(
                x: local.x + PaneDragMetrics.ghostOffset.x,
                y: local.y + PaneDragMetrics.ghostOffset.y,
                width: ghost.fittingWidth,
                height: PaneDragMetrics.ghostHeight
            )
        }
        (refused ? NSCursor.operationNotAllowed : NSCursor.arrow).set()
    }

    func end() {
        ghost.removeFromSuperview()
        strip.endPaneDrag()
        view?.isLifted = false
        NSCursor.arrow.set()
    }
}

extension WorkspacesArea: PaneHeaderDelegate {
    // MARK: - Menus

    func showMenu(for pane: PaneModel, at point: NSPoint) {
        guard let project, let window, let tab = project.tab(of: pane) else { return }
        tab.focusedPaneID = pane.id
        let keys = shortcuts(in: project)
        let right = MenuItem("Split right…", icon: .splitRight, key: keys("splitr")) { [weak self] in
            self?.tabStrip.showSplitMenu(.sideBySide)
        }
        let down = MenuItem("Split down…", icon: .splitDown, key: keys("splitd")) { [weak self] in
            self?.tabStrip.showSplitMenu(.stacked)
        }
        var toNewTab = MenuItem(
            "Move to new tab",
            icon: .moveToNewTab,
            key: keys("movePaneToNewTab"),
            action: newTabAction(pane, after: tab, in: project)
        )
        toNewTab.isEnabled = project.canMoveToNewTab(pane)
        var toTab = MenuItem("Move to tab…", icon: .moveToTab, key: keys("movePaneToTab")) { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.showMoveList(for: pane)
        }
        toTab.isEnabled = !project.moveTargets(for: pane).isEmpty
        let close = MenuItem("Close pane", icon: .close, key: keys("closep")) { [weak project] in
            project?.requestCloseFocusedPane()
        }
        let entries: [MenuEntry] = [
            header("PANE", for: pane, in: project),
            .item(right), .item(down), .divider, .item(toNewTab), .item(toTab), .divider, .item(close),
        ]
        PopupMenu(entries, width: Metrics.paneMenuWidth).show(in: window, anchor: nil, placement: .at(point))
    }

    /// Opens the Move to list under the pane's header: New tab, then the other tabs of its copy,
    /// 1–9 picking them.
    func showMoveList(for pane: PaneModel) {
        guard let project, let window, let tab = project.tab(of: pane) else { return }
        let keys = shortcuts(in: project)
        var newTab = MenuItem(
            "New tab",
            icon: .plus,
            key: keys("movePaneToNewTab"),
            action: newTabAction(pane, after: tab, in: project)
        )
        newTab.isEnabled = project.canMoveToNewTab(pane)
        var entries: [MenuEntry] = [header("MOVE TO", for: pane, in: project), .item(newTab)]
        let targets = project.moveTargets(for: pane)
        if !targets.isEmpty { entries.append(.divider) }
        for (index, target) in targets.enumerated() {
            let names = target.orderedPanes.map { name(of: $0, in: project) }.joined(separator: ", ")
            let key = index < 9 ? String(index + 1) : nil
            let title = "\(project.title(of: target)) · \(names)"
            var item = MenuItem(title, key: key) { [weak project, weak pane, weak target] in
                guard let project, let pane, let target else { return }
                project.move(pane, to: .tab(target.id))
            }
            if target.primaryKind == .claude {
                item.glyph = "✻"
                item.iconColor = Theme.Color.accent
            } else {
                item.icon = .terminal
                item.iconColor = Theme.Color.textMuted
            }
            item.accessKey = key?.first
            item.isSelected = index == 0
            entries.append(.item(item))
        }
        let headerFrame = paneView(of: pane)?.headerFrameInWindow ?? .zero
        let point = NSPoint(
            x: headerFrame.minX + PaneDragMetrics.listInset,
            y: headerFrame.minY - PaneDragMetrics.listGap
        )
        PopupMenu(entries, width: Metrics.moveMenuWidth).show(in: window, anchor: nil, placement: .at(point))
    }

    /// Moves the pane into a new tab right after `tab` (⌃⌘T), holding nothing strongly.
    private func newTabAction(_ pane: PaneModel, after tab: TabModel, in project: ProjectStore) -> () -> Void {
        { [weak project, weak pane, weak tab] in
            guard let project, let pane, let tab else { return }
            project.move(pane, to: .newTabAfter(tab.id))
        }
    }

    /// The shortcut text of an app menu command by its Keymap id, as the user set it.
    private func shortcuts(in project: ProjectStore) -> (String) -> String? {
        let keymap = project.app?.settings.keymap ?? [:]
        return { Keymap.keys(ofCommand: $0, in: keymap) }
    }

    private func header(_ title: String, for pane: PaneModel, in project: ProjectStore) -> MenuEntry {
        let name = name(of: pane, in: project)
        return pane.kind == .claude
            ? .header(title, trailingGlyph: "✻", glyphColor: Theme.Color.accent, trailing: name)
            : .header(title, trailingIcon: .terminal, trailing: name)
    }

    private func name(of pane: PaneModel, in project: ProjectStore) -> String {
        pane.kind == .claude ? "claude" : PaneView.shellName(project.app?.settings.shell)
    }

    // MARK: - Dragging

    func trackHeader(of pane: PaneModel, in view: PaneView, from mouseDown: NSEvent) {
        guard let window else { return }
        let start = mouseDown.locationInWindow
        var drag: PaneDragSession?
        // A loop of its own rather than an AppKit drag session: the drop targets are views of
        // this window, and Esc must cancel.
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) {
            let point = event.locationInWindow
            switch event.type {
            case .leftMouseDragged:
                drag = drag ?? startDrag(of: pane, in: view, from: start, at: point)
                let drop = tabStrip.paneDrop(at: point)
                drag?.move(to: point, drop: drop, hint: hint(for: drop, moving: pane))
            case .leftMouseUp:
                guard let drag else {
                    view.focusTerminal()
                    return
                }
                let drop = tabStrip.paneDrop(at: point)
                drag.end()
                if let destination = drop.destination { project?.move(pane, to: destination) }
                return
            case .keyDown where event.keyCode == PaneDragMetrics.escapeKey:
                guard let drag else { continue }
                drag.end()
                return
            default:
                continue
            }
        }
    }

    /// A drag of the header once the mouse moved far enough from where it was pressed.
    private func startDrag(of pane: PaneModel, in view: PaneView, from start: NSPoint, at point: NSPoint)
        -> PaneDragSession?
    {
        guard let window, hypot(point.x - start.x, point.y - start.y) >= PaneDragMetrics.threshold else { return nil }
        return PaneDragSession(pane: pane, view: view, strip: tabStrip, window: window)
    }

    /// Shows a drag of the pane's header held still, for the debug harness: over `tab` (or the edge
    /// after it), or over the pane itself without one.
    package func previewHeaderDrag(of pane: PaneModel, over tab: TabModel?, edgeAfter: Bool = false) {
        guard let window, let view = paneView(of: pane) else { return }
        let point =
            tab.flatMap { tabStrip.windowPoint(of: $0, edgeAfter: edgeAfter) }
            ?? view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let session = PaneDragSession(pane: pane, view: view, strip: tabStrip, window: window)
        let drop = tabStrip.paneDrop(at: point)
        session.move(to: point, drop: drop, hint: hint(for: drop, moving: pane))
    }

    /// Opens a pane's header menu as a right click near the header's start does, for the debug harness.
    package func showHeaderMenu(of pane: PaneModel) {
        guard let frame = paneView(of: pane)?.headerFrameInWindow else { return }
        showMenu(for: pane, at: NSPoint(x: frame.minX + PaneDragMetrics.listInset, y: frame.minY))
    }

    /// The words next to the dragged header.
    private func hint(for drop: PaneDrop, moving pane: PaneModel) -> String {
        let anywhere = "Drop between tabs or on a tab"
        guard let project else { return anywhere }
        switch drop {
        case .none:
            return anywhere
        case .newTab:
            return "New tab here"
        case .tab(let id):
            guard let tab = project.tab(id: id) else { return anywhere }
            let closes = project.tab(of: pane)?.orderedPanes.count == 1
            return "Into \(project.title(of: tab)) · right half" + (closes ? " · this tab closes" : "")
        case .refused(let id):
            guard let tab = project.tab(id: id), tab.content == .panes else { return anywhere }
            let copy = project.workspace(of: tab)
            return "\(copy.isMain ? project.mainName : copy.name) is another copy"
        }
    }
}

extension PaneDrop {
    /// Where a drop here moves the pane; `nil` when it cancels.
    var destination: PaneDestination? {
        switch self {
        case .newTab(let destination, _): destination
        case .tab(let id): .tab(id)
        case .none, .refused: nil
        }
    }
}
