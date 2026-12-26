import AppKit
import DrakkarCore
import DrakkarState

/// How the pane menus name a pane: its agent, such as `Claude`, or a shell by its folder.
enum PaneNames {
    /// The last part of the path a pane's header shows: `tests` for `drakkar/.worktrees/fix-reattach/tests`.
    static func folder(of directory: URL, root: URL, name: String, home: URL?) -> String {
        let path = StatusBarView.locationPath(of: directory, root: root, name: name, home: home)
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    /// Names in order; a name two panes share is replaced by the pane's terminal title, when it has
    /// one that tells it apart.
    static func distinct(_ panes: [(name: String, title: String?)]) -> [String] {
        let counts = Dictionary(panes.map { ($0.name, 1) }, uniquingKeysWith: +)
        return panes.map { pane in
            let title = pane.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (counts[pane.name] ?? 0) > 1 && !title.isEmpty ? title : pane.name
        }
    }
}

/// Sizes and colours of moving a pane.
enum PaneDragMetrics {
    /// The mouse moves this far with the button down before a press on the header becomes a drag,
    /// so a click on the header only focuses the pane.
    static let threshold: CGFloat = 4
    /// How close to the edge between two tabs a drop opens a new tab there.
    static let gapReach: CGFloat = 10
    /// Tabs that take nothing fade to 40 % (`opacity: .4`).
    static let fadedAlpha = CGFloat(DesignTokens.Opacity.faded)
    /// The copy of the header sits below and right of the mouse (`margin: 10px 0 0 14px`).
    static let ghostOffset = NSPoint(x: 14, y: 10)
    /// The copy of the header: 28 tall, `padding: 0 12px; gap: 8px`, 6-point corners, 96 % opaque.
    static let ghostHeight: CGFloat = DesignTokens.Size.s28
    static let ghostPadding: CGFloat = DesignTokens.Space.s12
    static let ghostGap: CGFloat = DesignTokens.Space.s8
    static let ghostRadius = DesignTokens.Radius.sm
    static let ghostAlpha = CGFloat(DesignTokens.Opacity.ghost)
    /// The rule between the header and the hint: 1×14.
    static let ruleHeight: CGFloat = DesignTokens.Size.s14
    /// The copy is lighter than any surface so it reads above the panes; its border is also the rule's colour.
    static let ghostFill = Theme.Color.dragGhostFill
    static let ghostBorder = Theme.Color.dragGhostBorder
    /// The insertion marker: 2 wide, the strip's full height, square, in a 2-point ring of the strip's colour on
    /// its sides.
    static let markerWidth: CGFloat = 2
    static let markerRing: CGFloat = 2
    /// The Move to list opens 16 points in from the header's left edge, just under it.
    static let listInset: CGFloat = DesignTokens.Space.s16
    static let listGap: CGFloat = DesignTokens.Space.s4
    static let escapeKey: UInt16 = 53
    /// A lit drop zone: `pane-drop-zone` in an accent border, 6-point corners; the dragged pane's own place gets
    /// the same frame dashed.
    static let zoneFill = Theme.Color.paneDropZone
    static let zoneRadius = DesignTokens.Radius.sm
    static let dash: [CGFloat] = [3, 3]
    /// The Swap chip: 26 tall, `padding: 0 10px; gap: 6px`, a 13-point icon.
    static let chipHeight: CGFloat = DesignTokens.Size.s26
    static let chipPadding: CGFloat = DesignTokens.Space.s10
    static let chipGap: CGFloat = DesignTokens.Space.s6
    static let chipIcon: CGFloat = 13
    /// Resting on a tab of the copy this long opens it; a bar 3 tall fills along its bottom meanwhile.
    static let hoverDelay: TimeInterval = 0.5
    static let hoverBarHeight: CGFloat = 3
    /// How often the bar grows while the mouse rests.
    static let hoverFrame: TimeInterval = 1.0 / 60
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
    /// A zone of the pane with this id in the shown tab: an edge splits it there, the middle swaps.
    case pane(UUID, PaneDropZone)
    /// The dragged pane itself, or a side of a neighbour that would leave the layout as it is: a
    /// drop there cancels.
    case own
}

/// The orange bar in the gap where a dropped pane opens a new tab.
final class PaneDropMarker: Surface {
    private let bar = Surface(background: Theme.Color.accent)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The marker's frame for the edge at `x` of a strip `height` tall.
    static func frame(at x: CGFloat, height: CGFloat) -> NSRect {
        let width = PaneDragMetrics.markerWidth + PaneDragMetrics.markerRing * 2
        return NSRect(x: x - width / 2, y: 0, width: width, height: max(0, height))
    }

    override func layout() {
        super.layout()
        bar.frame = bounds.insetBy(dx: PaneDragMetrics.markerRing, dy: 0)
    }
}

/// The copy of a pane header that follows the mouse while it is dragged, with what a drop would do.
private final class PaneDragGhost: Surface {
    private let glyph: NSView
    private let name: TextLabel
    private let path: TextLabel
    private let rule = Surface(background: PaneDragMetrics.ghostBorder)
    private let hint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)

    init(_ parts: PaneHeaderParts) {
        glyph = parts.mark()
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

    /// Shows what a drop would do; a refusal is muted, a move is lit. `nil` shows the header alone.
    func show(_ text: String?, refused: Bool) {
        hint.showMarked(text ?? "")
        hint.color = refused ? Theme.Color.textMuted : Theme.Color.statusWaiting
        hint.isHidden = text == nil
        rule.isHidden = text == nil
        needsLayout = true
    }

    private var parts: [NSView] { [glyph, name, path, rule, hint].filter { !$0.isHidden } }

    private func width(of view: NSView) -> CGFloat {
        if view is IconView { return PaneMetrics.shellIconSize }
        return (view as? TextLabel)?.fittingWidth ?? 1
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
            if view === rule || view is IconView {
                let height = view === rule ? PaneDragMetrics.ruleHeight : width
                view.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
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
    /// The tab shown when the drag began; a cancelled drag shows it again.
    let originTabID: UUID?
    /// The tab the pane rests on and since when.
    private var hover: (tab: UUID, since: Date)?

    init(pane: PaneModel, view: PaneView, strip: TabStripView, window: NSWindow, originTabID: UUID?) {
        self.view = view
        self.strip = strip
        self.originTabID = originTabID
        ghost = PaneDragGhost(view.headerParts)
        view.isLifted = true
        strip.beginPaneDrag(pane)
        OverlayHost.of(window)?.addSubview(ghost)
    }

    /// When the tracking loop should wake with no event: the next frame of the bar while the pane
    /// rests on a tab.
    var wakeDate: Date {
        hover == nil ? .distantFuture : Date(timeIntervalSinceNow: PaneDragMetrics.hoverFrame)
    }

    /// Follows the rest on the tab of `drop` (one that is not shown); returns that tab once the
    /// pane rested there long enough to open it.
    func rest(on drop: PaneDrop, shownTabID: UUID?) -> UUID? {
        guard case .tab(let id) = drop, id != shownTabID else {
            stopResting()
            return nil
        }
        let since = hover?.tab == id ? hover?.since ?? Date() : Date()
        hover = (id, since)
        let fraction = Date().timeIntervalSince(since) / PaneDragMetrics.hoverDelay
        guard fraction < 1 else {
            stopResting()
            return id
        }
        strip.showHoverProgress((id, CGFloat(fraction)))
        return nil
    }

    func stopResting() {
        guard hover != nil else { return }
        hover = nil
        strip.showHoverProgress(nil)
    }

    /// Follows the mouse at `point`, in window coordinates.
    func move(to point: NSPoint, drop: PaneDrop, hint: String?) {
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
        hover = nil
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
        toNewTab.isEnabled = project.tabState.canMoveToNewTab(pane)
        var toTab = MenuItem("Move to tab…", icon: .moveToTab, key: keys("movePaneToTab")) { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.showMoveList(for: pane)
        }
        toTab.isEnabled = !project.tabState.moveTargets(for: pane).isEmpty
        let close = MenuItem("Close pane", icon: .close, key: keys("closep")) { [weak self, weak project] in
            guard let self, let project else { return }
            self.pool.foregrounds.closeFocusedPane(in: project)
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
        newTab.isEnabled = project.tabState.canMoveToNewTab(pane)
        var entries: [MenuEntry] = [header("MOVE TO", for: pane, in: project), .item(newTab)]
        let targets = project.tabState.moveTargets(for: pane)
        if !targets.isEmpty { entries.append(.divider) }
        for (index, target) in targets.enumerated() {
            let names = names(of: target.orderedPanes, in: project).joined(separator: ", ")
            let key = index < 9 ? String(index + 1) : nil
            let title = "\(project.tabState.title(of: target)) · \(names)"
            var item = MenuItem(title, key: key) { [weak project, weak pane, weak target] in
                guard let project, let pane, let target else { return }
                project.tabState.move(pane, to: .tab(target.id))
            }
            item.shiftAction = { [weak project, weak pane, weak target] in
                guard let project, let pane, let target else { return }
                project.tabState.move(pane, to: .tabBottom(target.id))
            }
            if target.primaryKind.isAgent {
                item.glyph = target.primaryKind.mark
                item.iconColor = target.primaryKind.markColor
            } else {
                item.icon = .terminal
                item.iconColor = Theme.Color.textMuted
            }
            item.accessKey = key?.first
            entries.append(.item(item))
        }
        let headerFrame = paneView(of: pane)?.headerFrameInWindow ?? .zero
        let point = NSPoint(
            x: headerFrame.minX + PaneDragMetrics.listInset,
            y: headerFrame.minY - PaneDragMetrics.listGap
        )
        let hints = [KeyHint("↵", "right half"), KeyHint("⇧↵", "bottom half"), KeyHint("Esc", "close")]
        PopupMenu(entries, width: Metrics.moveMenuWidth, keyHints: hints)
            .show(in: window, anchor: nil, placement: .at(point))
    }

    /// Moves the pane into a new tab right after `tab` (⌃⌘T), holding nothing strongly.
    private func newTabAction(_ pane: PaneModel, after tab: TabModel, in project: ProjectStore) -> () -> Void {
        { [weak project, weak pane, weak tab] in
            guard let project, let pane, let tab else { return }
            project.tabState.move(pane, to: .newTabAfter(tab.id))
        }
    }

    /// The shortcut text of an app menu command by its Keymap id, as the user set it.
    private func shortcuts(in project: ProjectStore) -> (String) -> String? {
        let keymap = project.windowApp?.settings.keymap ?? [:]
        return { Keymap.keys(ofCommand: $0, in: keymap) }
    }

    private func header(_ title: String, for pane: PaneModel, in project: ProjectStore) -> MenuEntry {
        let name = name(of: pane, in: project)
        return pane.kind.isAgent
            ? .header(title, trailingGlyph: pane.kind.mark, glyphColor: pane.kind.markColor, trailing: name)
            : .header(title, trailingIcon: .terminal, trailing: name)
    }

    /// Its agent, such as `Claude`, or a shell's folder, the last part of its header's path: `PANE >_ tests`.
    private func name(of pane: PaneModel, in project: ProjectStore) -> String {
        guard pane.kind == .shell else { return pane.kind.displayName }
        return PaneNames.folder(
            of: pane.directory,
            root: project.project.root,
            name: project.project.name,
            home: project.machineHome
        )
    }

    /// The names of a tab's panes in the Move to list, `Claude, tests`; shells in one folder go by
    /// their terminal titles.
    private func names(of panes: [PaneModel], in project: ProjectStore) -> [String] {
        PaneNames.distinct(panes.map { (name(of: $0, in: project), $0.kind == .shell ? $0.terminalTitle : nil) })
    }

    // MARK: - Dragging

    func trackHeader(of pane: PaneModel, in view: PaneView, from mouseDown: NSEvent) {
        guard let window else { return }
        let start = mouseDown.locationInWindow
        var point = start
        var drag: PaneDragSession?
        // A loop of its own rather than an AppKit drag session: the drop targets are views of
        // this window, and Esc must cancel. While the pane rests on a tab the loop also wakes with
        // no event, each frame, to fill the bar and open the tab.
        while true {
            let event = nextDragEvent(in: window, drag: drag, of: pane, at: point)
            point = event.locationInWindow
            switch event.type {
            case .leftMouseDragged:
                drag = drag ?? startDrag(of: pane, in: view, from: start, at: point)
                if let drag { follow(drag, of: pane, to: point) }
            case .leftMouseUp:
                guard let drag else {
                    view.focusTerminal()
                    return
                }
                drop(pane, with: drag, at: point)
                return
            case .keyDown where event.keyCode == PaneDragMetrics.escapeKey:
                guard let drag else { continue }
                finish(drag)
                showOrigin(of: drag)
                return
            default:
                continue
            }
        }
    }

    /// The next event of a press on the header; while none comes and the pane rests on a tab, it
    /// keeps following the mouse at `point` each frame.
    private func nextDragEvent(in window: NSWindow, drag: PaneDragSession?, of pane: PaneModel, at point: NSPoint)
        -> NSEvent
    {
        while true {
            if let event = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                until: drag?.wakeDate ?? .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) {
                return event
            }
            if let drag { follow(drag, of: pane, to: point) }
        }
    }

    /// A drag of the header once the mouse moved far enough from where it was pressed.
    private func startDrag(of pane: PaneModel, in view: PaneView, from start: NSPoint, at point: NSPoint)
        -> PaneDragSession?
    {
        guard let window, hypot(point.x - start.x, point.y - start.y) >= PaneDragMetrics.threshold else { return nil }
        return PaneDragSession(
            pane: pane,
            view: view,
            strip: tabStrip,
            window: window,
            originTabID: project?.activeTabID
        )
    }

    /// Shows what a drop at `point` would do, and opens the tab the pane rested on long enough.
    private func follow(_ drag: PaneDragSession, of pane: PaneModel, to point: NSPoint) {
        guard let project else { return }
        let inside = window?.contentView.map { $0.convert($0.bounds, to: nil).contains(point) } ?? true
        if !inside {
            // Out of the window the drag goes back to the tab it began in, as a cancel would.
            drag.stopResting()
            showOrigin(of: drag)
        }
        var drop = paneDrop(at: point, moving: pane)
        if let id = drag.rest(on: drop, shownTabID: project.activeTabID), let tab = project.tab(id: id) {
            project.tabState.activate(tab)
            drop = paneDrop(at: point, moving: pane)
        }
        drag.move(to: point, drop: drop, hint: hint(for: drop, moving: pane))
        showZone(of: drop, moving: pane)
    }

    /// Ends the drag with the drop at `point`: a move, a swap, or a cancel back to the first tab.
    private func drop(_ pane: PaneModel, with drag: PaneDragSession, at point: NSPoint) {
        let drop = paneDrop(at: point, moving: pane)
        finish(drag)
        guard let project else { return }
        if case .pane(let id, .middle) = drop, let other = shownTabView?.tab.panes[id] {
            project.tabState.swap(pane, with: other)
        } else if let destination = drop.destination {
            project.tabState.move(pane, to: destination)
        } else {
            showOrigin(of: drag)
        }
    }

    private func finish(_ drag: PaneDragSession) {
        drag.end()
        dropOverlay.clear()
    }

    /// Shows the tab the drag began in again, when resting on another tab opened that one.
    private func showOrigin(of drag: PaneDragSession) {
        guard let project, let id = drag.originTabID, project.activeTabID != id, let tab = project.tab(id: id)
        else { return }
        project.tabState.activate(tab)
    }

    /// Where the dragged pane would go if dropped at `windowPoint`: a gap or tab of the strip, or a
    /// zone of a pane in the tab shown.
    private func paneDrop(at windowPoint: NSPoint, moving pane: PaneModel) -> PaneDrop {
        let stripDrop = tabStrip.paneDrop(at: windowPoint)
        guard stripDrop == .none else { return stripDrop }
        guard let project, let target = shownTabView?.paneView(at: windowPoint) else { return .none }
        if target.pane === pane { return .own }
        let frame = dropOverlay.convert(target.bounds, from: target)
        guard var zone = PaneDropZone.at(dropOverlay.convert(windowPoint, from: nil), in: frame) else { return .none }
        if let edge = zone.edge, project.tabState.isNoOp(pane, to: .pane(target.pane.id, edge)) { return .own }
        // An edge that only trades the two places duplicates the middle.
        if let edge = zone.edge, project.tabState.isSwap(pane, to: .pane(target.pane.id, edge)) {
            zone = .middle
        }
        let allowed =
            zone.edge.map { project.tabState.canMove(pane, to: .pane(target.pane.id, $0)) }
            ?? project.tabState.canSwap(pane, with: target.pane)
        return allowed ? .pane(target.pane.id, zone) : .none
    }

    /// Lights the zone of `drop` over the panes; the dragged pane's own place keeps a dashed frame
    /// through the whole drag while its tab is shown.
    private func showZone(of drop: PaneDrop, moving pane: PaneModel) {
        let own = paneView(of: pane).flatMap { view -> NSRect? in
            guard !view.isHiddenOrHasHiddenAncestor else { return nil }
            return dropOverlay.convert(view.bounds, from: view)
        }
        switch drop {
        case .pane(let id, let zone):
            guard let target = shownTabView?.existingPaneView(id) else {
                dropOverlay.clear()
                return
            }
            let frame = dropOverlay.convert(target.bounds, from: target)
            dropOverlay.show(zone: zone.highlight(in: frame), swap: zone == .middle, own: own)
        case .none, .own, .newTab, .tab, .refused:
            dropOverlay.show(zone: nil, swap: false, own: own)
        }
    }

    /// Shows a drag of the pane's header held still, for the debug harness: over `tab` (or the edge
    /// after it), or over the pane itself without one. `rest` fills that much of the bar of the wait
    /// to open `tab`.
    package func previewHeaderDrag(
        of pane: PaneModel,
        over tab: TabModel?,
        edgeAfter: Bool = false,
        rest: Double? = nil
    ) {
        guard let window, let view = paneView(of: pane) else { return }
        let point =
            tab.flatMap { tabStrip.windowPoint(of: $0, edgeAfter: edgeAfter) }
            ?? view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let session = PaneDragSession(
            pane: pane,
            view: view,
            strip: tabStrip,
            window: window,
            originTabID: project?.activeTabID
        )
        let drop = paneDrop(at: point, moving: pane)
        session.move(to: point, drop: drop, hint: hint(for: drop, moving: pane))
        showZone(of: drop, moving: pane)
        if let tab, let rest { tabStrip.showHoverProgress((tab.id, CGFloat(rest))) }
    }

    /// Shows a drag of the pane's header held still over `zone` of pane `target` in the tab shown,
    /// for the debug harness.
    package func previewHeaderDrop(of pane: PaneModel, onto target: PaneModel, zone: PaneDropZone) {
        guard let window, let view = paneView(of: pane), let targetView = paneView(of: target) else { return }
        let frame = dropOverlay.convert(targetView.bounds, from: targetView)
        let reach = PaneDropZone.band / 2
        let local =
            switch zone {
            case .left: NSPoint(x: frame.minX + frame.width * reach, y: frame.midY)
            case .right: NSPoint(x: frame.maxX - frame.width * reach, y: frame.midY)
            case .top: NSPoint(x: frame.midX, y: frame.minY + frame.height * reach)
            case .bottom: NSPoint(x: frame.midX, y: frame.maxY - frame.height * reach)
            case .middle: NSPoint(x: frame.midX, y: frame.midY)
            }
        let point = dropOverlay.convert(local, to: nil)
        let session = PaneDragSession(
            pane: pane,
            view: view,
            strip: tabStrip,
            window: window,
            originTabID: project?.activeTabID
        )
        let drop = paneDrop(at: point, moving: pane)
        session.move(to: point, drop: drop, hint: hint(for: drop, moving: pane))
        showZone(of: drop, moving: pane)
    }

    /// Opens a pane's header menu as a right click near the header's start does, for the debug harness.
    package func showHeaderMenu(of pane: PaneModel) {
        guard let frame = paneView(of: pane)?.headerFrameInWindow else { return }
        showMenu(for: pane, at: NSPoint(x: frame.minX + PaneDragMetrics.listInset, y: frame.minY))
    }

    /// The words next to the dragged header, only where the window does not show it.
    ///
    /// They name a pane that leaves for another tab, its own tab that closes, or a tab that refuses it; a swap, a
    /// place beside a pane and a new tab are shown by the chip, the dashed frame and the marker.
    private func hint(for drop: PaneDrop, moving pane: PaneModel) -> String? {
        guard let project else { return nil }
        switch drop {
        case .none, .own, .newTab:
            return nil
        case .tab(let id):
            guard let tab = project.tab(id: id) else { return nil }
            if id != project.activeTabID { return "Drop: right half · hold: open the tab" }
            let closes = project.tab(of: pane)?.orderedPanes.count == 1
            return "Into \(project.tabState.title(of: tab)) · right half" + (closes ? " · this tab closes" : "")
        case .refused(let id):
            guard let tab = project.tab(id: id), tab.content == .panes else { return nil }
            let copy = project.workspace(of: tab)
            return "\(copy.isMain ? project.mainName : copy.name) is another copy"
        case .pane(let id, let zone):
            guard let target = project.tabs.lazy.compactMap({ $0.panes[id] }).first else { return nil }
            return hint(for: zone, of: target, moving: pane, in: project)
        }
    }

    /// The words for a drop in `zone` of pane `target` that closes the pane's own tab: where the pane goes, and that
    /// tab; `nil` when no tab closes.
    private func hint(for zone: PaneDropZone, of target: PaneModel, moving pane: PaneModel, in project: ProjectStore)
        -> String?
    {
        let name = name(of: target, in: project)
        let text =
            switch zone {
            case .left: "Left of \(name)"
            case .right: "Right of \(name)"
            case .top: "Above \(name)"
            case .bottom: "Below \(name)"
            case .middle: "Swap with \(name)"
            }
        // A lone pane leaving for a pane of another tab closes its own tab; a swap fills it again.
        guard zone != .middle, let source = project.tab(of: pane), source.orderedPanes.count == 1 else { return nil }
        return "\(text) · \(source.primaryKind.mark) \(project.tabState.title(of: source)) closes"
    }
}

extension PaneDrop {
    /// Where a drop here moves the pane; `nil` when it cancels or swaps.
    var destination: PaneDestination? {
        switch self {
        case .newTab(let destination, _): destination
        case .tab(let id): .tab(id)
        case .pane(let id, let zone): zone.edge.map { .pane(id, $0) }
        case .none, .refused, .own: nil
        }
    }
}

extension PaneDropZone {
    /// The side of the target a drop in this zone puts the pane on; `nil` in the middle, which swaps.
    var edge: PaneEdge? {
        switch self {
        case .left: .left
        case .right: .right
        case .top: .top
        case .bottom: .bottom
        case .middle: nil
        }
    }
}
