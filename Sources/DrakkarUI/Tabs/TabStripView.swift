import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the inner tab strip, from the tab bar of `Main.dc.html`; the × of a tab is the one
/// of the file tabs in `Editor.dc.html`, so every tab closes the same way.
private enum StripMetrics {
    /// Split buttons: 32×28.
    static let splitWidth: CGFloat = 32
    static let button: CGFloat = 28
    /// The "+" button: 28×26, 4 points after the last tab.
    static let newHeight: CGFloat = 26
    static let newGap: CGFloat = 4
    static let icon: CGFloat = 13
    /// Room kept for "+" and the narrowest a tab gets when squeezed.
    static let newButtonRoom: CGFloat = 40
    static let squeezedTabWidth: CGFloat = 80
    /// A tab: `padding: 0 14px`, glyph column 14 points.
    static let tabPadding: CGFloat = 14
    static let glyphColumn: CGFloat = 14
    /// The rename field inside a tab.
    static let renameMinWidth: CGFloat = 180
    static let renameHeight: CGFloat = 24
    static let renamePull: CGFloat = 4
    static let renameRight: CGFloat = 10
    /// The × of a tab: a 20-point button with a 12-point icon, 6 after the name, 8 from the
    /// right edge (`padding: 0 8px 0 14px; gap: 6px` of the Editor board's file tab).
    static let closeButton: CGFloat = 20
    static let closeIcon: CGFloat = 12
    static let closeGap: CGFloat = 6
    static let closeRightPadding: CGFloat = 8
}

/// The tabs of a project above its panes: tab buttons, "+" for a new tab and split buttons.
package final class TabStripView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    private var tabButtons: [TabButton] = []
    private let newButton = ChromeButton(icon: .plus, style: .toolbar)
    private let splitRightButton = ChromeButton(icon: .splitRight, style: .toolbar)
    private let splitDownButton = ChromeButton(icon: .splitDown, style: .toolbar)
    private var draggedPane: PaneModel?
    private var paneDrop: PaneDrop = .none
    /// The tab a dragged pane rests on and how far its wait to open has gone, from 0 to 1.
    private var hoverProgress: (tab: UUID, fraction: CGFloat)?
    private let dropMarker = PaneDropMarker()
    private var loop: ObservationLoop?

    init(project: ProjectStore, hooks: WindowHooks) {
        self.project = project
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        newButton.iconSize = StripMetrics.icon
        newButton.toolTip = "New tab (⌘T)"
        newButton.onPress = { [weak self] in self?.showNewTabMenu() }
        splitRightButton.toolTip = "Split right: a shell or claude in this tab's folder"
        splitDownButton.toolTip = "Split down: a shell or claude in this tab's folder"
        splitRightButton.onPress = { [weak self] in self?.showSplitMenu(.sideBySide) }
        splitDownButton.onPress = { [weak self] in self?.showSplitMenu(.stacked) }
        [newButton, splitRightButton, splitDownButton].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let open = project.openTabs
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons = open.map { tab in
            let button = TabButton(tab: tab, project: project, hooks: hooks)
            button.onSelect = { [weak project] in project?.activate(tab) }
            button.onMenu = { [weak self] point in self?.showTabMenu(for: tab, at: point) }
            button.onClose = { [weak project] in project?.requestClose(tab) }
            addSubview(button)
            return button
        }
        let hasPanes = project.activeTab?.content == .panes
        splitRightButton.isEnabled = hasPanes
        splitDownButton.isEnabled = hasPanes
        applyPaneDrag()
        needsLayout = true
    }

    // MARK: - Dragging a pane

    /// Starts showing what a dragged pane can drop on: tabs that do not take it fade.
    func beginPaneDrag(_ pane: PaneModel) {
        draggedPane = pane
        paneDrop = .none
        applyPaneDrag()
    }

    /// Lights the gap or tab of `drop`.
    func showPaneDrop(_ drop: PaneDrop) {
        guard drop != paneDrop else { return }
        paneDrop = drop
        applyPaneDrag()
        needsLayout = true
    }

    /// Back to the plain strip.
    func endPaneDrag() {
        draggedPane = nil
        paneDrop = .none
        hoverProgress = nil
        applyPaneDrag()
    }

    /// Fills the bar along the bottom of the tab a dragged pane rests on, `fraction` of the wait to
    /// open it; `nil` hides it.
    func showHoverProgress(_ progress: (tab: UUID, fraction: CGFloat)?) {
        hoverProgress = progress
        applyPaneDrag()
    }

    /// Where the dragged pane would go if dropped at `windowPoint`.
    ///
    /// Near the edge between two tabs it is a new tab there, when one of the two is a tab of the
    /// pane's copy and the pane is not alone in its tab (a lone pane is a tab already). Over a tab
    /// it is that tab's right half, if the tab is of the same copy; over its own tab nothing.
    func paneDrop(at windowPoint: NSPoint) -> PaneDrop {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else { return .none }
        let point = convert(windowPoint, from: nil)
        guard point.y >= 0, point.y <= bounds.height, point.x <= newButton.frame.maxX else { return .none }
        if source.orderedPanes.count > 1, let gap = gap(at: point.x, source: source, project: project) {
            return gap
        }
        guard let button = tabButtons.first(where: { $0.frame.minX <= point.x && point.x < $0.frame.maxX }),
            button.tab !== source
        else { return .none }
        return project.canMove(pane, to: .tab(button.tab.id)) ? .tab(button.tab.id) : .refused(button.tab.id)
    }

    /// The middle of a tab's button, or of the edge after it, in window coordinates.
    func windowPoint(of tab: TabModel, edgeAfter: Bool) -> NSPoint? {
        guard let button = tabButtons.first(where: { $0.tab === tab }) else { return nil }
        let x = edgeAfter ? button.frame.maxX : button.frame.midX
        return convert(NSPoint(x: x, y: bounds.midY), to: nil)
    }

    private func gap(at x: CGFloat, source: TabModel, project: ProjectStore) -> PaneDrop? {
        let edges = [0] + tabButtons.map(\.frame.maxX)
        let reach = PaneDragMetrics.gapReach
        for (index, edge) in edges.enumerated() {
            // After the last tab the gap reaches to the end of "+".
            let after = index == edges.count - 1 ? max(reach, newButton.frame.maxX - edge) : reach
            guard x >= edge - reach, x <= edge + after else { continue }
            let left = index > 0 ? PaneDestination.newTabAfter(tabButtons[index - 1].tab.id) : nil
            let right = index < tabButtons.count ? PaneDestination.newTabBefore(tabButtons[index].tab.id) : nil
            let place = [left, right].compactMap(\.self).first { destination in
                draggedPane.map { project.canMove($0, to: destination) } ?? false
            }
            if let place { return .newTab(place, x: edge) }
        }
        return nil
    }

    private func applyPaneDrag() {
        guard let project, let pane = draggedPane, let source = project.tab(of: pane) else {
            for button in tabButtons {
                button.alphaValue = 1
                button.isDropTarget = false
                button.hoverFraction = nil
            }
            dropMarker.isHidden = true
            return
        }
        let alone = source.orderedPanes.count == 1
        for button in tabButtons {
            let tab = button.tab
            // A lone pane's tab closes when the pane goes, so it fades with the tabs that take nothing.
            let fades = tab === source ? alone : !project.canMove(pane, to: .tab(tab.id))
            button.alphaValue = fades ? PaneDragMetrics.fadedAlpha : 1
            button.isDropTarget = paneDrop == .tab(tab.id)
            button.hoverFraction = hoverProgress?.tab == tab.id ? hoverProgress?.fraction : nil
        }
        if case .newTab = paneDrop {
            dropMarker.isHidden = false
            // Above the tab buttons, which are made again on every change.
            addSubview(dropMarker)
        } else {
            dropMarker.isHidden = true
        }
    }

    override package func layout() {
        super.layout()
        typealias Dims = StripMetrics
        // The bottom divider is not part of the strip.
        let height = bounds.height - 1
        let buttonTop = (height - Dims.button) / 2
        var right = bounds.width - DesignTokens.Space.s8
        for button in [splitDownButton, splitRightButton] {
            button.frame = NSRect(x: right - Dims.splitWidth, y: buttonTop, width: Dims.splitWidth, height: Dims.button)
            right -= Dims.splitWidth + DesignTokens.Space.s2
        }
        var x: CGFloat = 0
        let available = right - Dims.newButtonRoom
        for button in tabButtons {
            let width = min(button.fittingWidth, max(Dims.squeezedTabWidth, available - x))
            button.frame = NSRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        newButton.frame = NSRect(
            x: x + Dims.newGap,
            y: (height - Dims.newHeight) / 2,
            width: Dims.button,
            height: Dims.newHeight
        )
        if case .newTab(_, let edge) = paneDrop {
            dropMarker.frame = PaneDropMarker.frame(at: edge, height: height)
        }
    }

    // MARK: - Menus

    private func placeName(_ project: ProjectStore) -> (String, Icon) {
        project.repository.isGit ? ("IN YOUR BRANCH", .branch) : ("IN THIS FOLDER", .folder)
    }

    /// The Shell and Claude rows of the "+" and split menus; `1` and `2` pick them, as shown on the right.
    private func agentRows(
        shellHint: String,
        claudeHint: String,
        selectsShell: Bool = false,
        pick: @escaping (AgentKind) -> Void
    ) -> [MenuEntry] {
        var shell = MenuItem("Shell", glyph: "❯", key: "1", hint: shellHint) { pick(.shell) }
        shell.iconColor = Theme.Color.textMuted
        shell.accessKey = "1"
        shell.isSelected = selectsShell
        var claude = MenuItem("Claude", glyph: "✻", key: "2", hint: claudeHint) { pick(.claude) }
        claude.iconColor = Theme.Color.accent
        claude.accessKey = "2"
        return [.item(shell), .item(claude)]
    }

    func showNewTabMenu() {
        guard let project, let window else { return }
        let (title, icon) = placeName(project)
        let place = project.repository.isGit ? project.mainName : project.project.name
        let rows = agentRows(
            shellHint: "A shell in your main checkout",
            claudeHint: "claude in your main checkout: works on your files and your branch directly",
            selectsShell: true
        ) { [weak project] kind in project?.newTab(kind) }
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place)] + rows,
            width: Metrics.newTabMenuWidth
        )
        newButton.isOn = true
        let anchor = newButton.convert(newButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.newButton.isOn = false }
    }

    func showSplitMenu(_ axis: SplitAxis) {
        guard let project, let window, let tab = project.activeTab, tab.content == .panes else { return }
        let button = axis == .sideBySide ? splitRightButton : splitDownButton
        let workspace = project.workspace(of: tab)
        let place = workspace.isMain ? project.mainName : workspace.name
        let rows = agentRows(
            shellHint: "A shell in the same folder",
            claudeHint: "Another claude in the same folder"
        ) { [weak project] kind in project?.split(axis, kind: kind, in: tab) }
        let title = axis == .sideBySide ? "SPLIT RIGHT" : "SPLIT DOWN"
        let icon: Icon = project.repository.isGit ? .branch : .folder
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place)] + rows,
            width: Metrics.rowMenuWidth
        )
        button.isOn = true
        let anchor = button.convert(button.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowTrailing) { [weak button] in button?.isOn = false }
    }

    private func showTabMenu(for tab: TabModel, at point: NSPoint) {
        guard let project, let window else { return }
        let isWorkspace = !project.workspace(of: tab).isMain
        var rename = MenuItem(
            "Rename tab…",
            icon: .pencil,
            hint: isWorkspace ? "Only the tab title; the workspace keeps its name" : nil
        ) { [weak project] in project?.beginRename(.tab(tab.id)) }
        rename.iconColor = Theme.Color.textBody
        let rightHint = "A shell or claude next to it, in the same copy"
        let right = MenuItem("Split right", icon: .splitRight, hint: rightHint) { [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.sideBySide)
        }
        let downHint = "A shell or claude below it, in the same copy"
        let down = MenuItem("Split down", icon: .splitDown, hint: downHint) { [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.stacked)
        }
        let closeHint =
            tab.isBusy
            ? "Asks first: its agent is busy"
            : (isWorkspace
                ? "The workspace stays in the sidebar; click it to continue a session or open a new tab"
                : "Closes without asking")
        let close = MenuItem("Close tab", icon: .close, key: "⌘W", hint: closeHint) { [weak project] in
            project?.requestClose(tab)
        }
        let others = MenuItem("Close other tabs", hint: "Workspaces stay in the sidebar") { [weak project] in
            project?.closeOtherTabs(than: tab)
        }
        let glyph = tab.primaryKind == .claude ? "✻" : "❯"
        let entries: [MenuEntry] = [
            .header(
                "TAB",
                trailingGlyph: glyph,
                glyphColor: tab.primaryKind == .claude ? Theme.Color.accent : Theme.Color.textMuted,
                trailing: project.title(of: tab)
            ),
            .item(rename), .item(right), .item(down), .divider, .item(close), .item(others),
        ]
        let menu = PopupMenu(entries, width: Metrics.tabMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(point))
    }
}

/// One tab of the strip: glyph, name, status dot, pane count, and × on the active tab or under the
/// mouse; an inline field while renamed.
private final class TabButton: Surface {
    var onSelect: (() -> Void)?
    var onMenu: ((NSPoint) -> Void)?
    /// The × or a middle click: closes the tab as its menu's Close tab does.
    var onClose: (() -> Void)?
    let tab: TabModel
    private weak var project: ProjectStore?
    private let icon: NSView
    private let name: TextLabel
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count: TextLabel
    private let accentLine = Surface(background: Theme.Color.accent)
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private var renameField: FieldBox?
    private let isSelected: Bool
    /// Lit while a dragged pane would go into this tab: the selected fill with an accent edge.
    var isDropTarget = false {
        didSet {
            guard isDropTarget != oldValue else { return }
            background = isDropTarget ? Theme.Color.surfaceSelected : (isSelected ? Theme.Color.surfaceTerminal : nil)
            border = isDropTarget ? Theme.Color.accent : nil
        }
    }
    /// How far a dragged pane's wait to open this tab has gone, as a bar filling along the bottom.
    var hoverFraction: CGFloat? {
        didSet {
            guard hoverFraction != oldValue else { return }
            hoverBar.isHidden = hoverFraction == nil
            needsLayout = true
        }
    }
    private let hoverBar = Surface(background: Theme.Color.statusWaiting)
    private var hovering = false {
        didSet { updateClose() }
    }

    init(tab: TabModel, project: ProjectStore, hooks: WindowHooks) {
        self.tab = tab
        self.project = project
        isSelected = project.activeTabID == tab.id
        let nameColor =
            isSelected
            ? Theme.Color.textPrimary : (tab.primaryKind == .shell ? Theme.Color.textMuted : Theme.Color.textBody)
        switch tab.content {
        case .custom(let content):
            // The boards draw a custom tab's icon in the colour of its name.
            if let symbol = hooks.tabIcons[content.kind] {
                icon = IconView(symbol, size: StripMetrics.icon, color: nameColor)
            } else {
                icon = TextLabel(content.glyph, font: Typography.glyph, color: Theme.Color.textMuted)
            }
        case .panes where tab.primaryKind == .claude:
            icon = TextLabel("✻", font: Typography.glyph, color: Theme.Color.accent)
        case .panes:
            icon = IconView(.terminal, size: StripMetrics.icon, color: Theme.Color.textMuted)
        }
        name = TextLabel(project.title(of: tab), font: DesignTokens.Text.body.nsFont, color: nameColor)
        let panes = tab.orderedPanes.count
        count = TextLabel(
            panes > 1 ? "\(panes) panes" : "",
            style: DesignTokens.Text.caption,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceTerminal : nil)
        showsPointingHand = true
        dividers = [.right]
        dot.style = tab.agentPane == nil ? .hidden : tab.status.dotStyle
        dot.toolTip = tab.agentPane?.statusWord
        close.iconSize = StripMetrics.closeIcon
        close.toolTip = "Close tab"
        close.onPress = { [weak self] in self?.onClose?() }
        [icon, name, dot, count, close, accentLine, hoverBar].forEach(addSubview)
        accentLine.isHidden = !isSelected
        hoverBar.isHidden = true
        if project.renaming == .tab(tab.id) { startRename(project) }
        updateClose()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func startRename(_ project: ProjectStore) {
        let field = FieldBox(
            text: project.title(of: tab),
            font: DesignTokens.Text.body.nsFont,
            padding: DesignTokens.Space.s6
        )
        field.showsFocus = true
        field.field.delegate = self
        addSubview(field)
        renameField = field
        updateClose()
        DispatchQueue.main.async { [weak field] in
            guard let field else { return }
            field.window?.makeFirstResponder(field.field)
            field.field.currentEditor()?.selectAll(nil)
        }
    }

    var fittingWidth: CGFloat {
        typealias Dims = StripMetrics
        // The × keeps its room on every tab, so names do not move when it shows.
        var width =
            Dims.tabPadding + Dims.glyphColumn + DesignTokens.Space.s8 + name.fittingWidth + Dims.closeGap
            + Dims.closeButton + Dims.closeRightPadding
        if dot.style != .hidden { width += DesignTokens.Space.s8 + Metrics.dotMedium }
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        if renameField != nil { width = max(width, Dims.renameMinWidth) }
        return ceil(width)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        let bar = PaneDragMetrics.hoverBarHeight
        hoverBar.frame = NSRect(x: 0, y: height - bar, width: bounds.width * (hoverFraction ?? 0), height: bar)
        typealias Dims = StripMetrics
        var x = Dims.tabPadding
        let iconSize = icon is IconView ? Dims.icon : Dims.glyphColumn
        if let label = icon as? TextLabel {
            place(label, x: x, height: height, width: Dims.glyphColumn)
        } else {
            icon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        }
        x += Dims.glyphColumn + DesignTokens.Space.s8
        let closeX = bounds.width - Dims.closeRightPadding - Dims.closeButton
        close.frame = NSRect(
            x: closeX,
            y: (height - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )
        if let renameField {
            renameField.frame = NSRect(
                x: x - Dims.renamePull,
                y: (height - Dims.renameHeight) / 2,
                width: bounds.width - x - Dims.renameRight,
                height: Dims.renameHeight
            )
            name.isHidden = true
            return
        }
        let trailing =
            (dot.style == .hidden ? 0 : DesignTokens.Space.s8 + Metrics.dotMedium)
            + (count.stringValue.isEmpty ? 0 : DesignTokens.Space.s8 + count.fittingWidth)
        let nameWidth = min(name.fittingWidth, max(0, closeX - Dims.closeGap - x - trailing))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth
        if dot.style != .hidden {
            x += DesignTokens.Space.s8
            dot.frame = NSRect(
                x: x,
                y: (height - Metrics.dotMedium) / 2,
                width: Metrics.dotMedium,
                height: Metrics.dotMedium
            )
            x += Metrics.dotMedium
        }
        if !count.stringValue.isEmpty {
            place(count, x: x + DesignTokens.Space.s8, height: height, width: count.fittingWidth)
        }
    }

    private func updateClose() {
        close.isHidden = renameField != nil || !(isSelected || hovering)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
        hovering = isMouseInside
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        if renameField == nil { onSelect?() }
    }

    override func otherMouseUp(with event: NSEvent) {
        // A middle click closes the tab, as in browsers and the file tabs.
        if event.buttonNumber == 2, renameField == nil { onClose?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event.locationInWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

extension TabButton: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            project?.rename(tab, to: control.stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            project?.cancelRename()
            return true
        default:
            return false
        }
    }
}
