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
    /// Review sits 6 points left of the split buttons.
    static let reviewGap: CGFloat = 6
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

/// The tabs of a project above its panes: tab buttons, "+" for a new tab, Review and split buttons.
package final class TabStripView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    private var tabButtons: [TabButton] = []
    private let newButton = ChromeButton(icon: .plus, style: .toolbar)
    private let reviewButton = ChromeButton("Review", icon: .review, style: .outline)
    private let splitRightButton = ChromeButton(icon: .splitRight, style: .toolbar)
    private let splitDownButton = ChromeButton(icon: .splitDown, style: .toolbar)
    private var loop: ObservationLoop?

    init(project: ProjectStore, hooks: WindowHooks) {
        self.project = project
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        newButton.iconSize = StripMetrics.icon
        newButton.toolTip = "New tab (⌘T)"
        newButton.onPress = { [weak self] in self?.showNewTabMenu() }
        reviewButton.keyHint = "⌘R"
        reviewButton.iconSize = StripMetrics.icon
        reviewButton.onPress = { [weak self] in self?.review() }
        splitRightButton.toolTip = "Split right: a shell or claude in this tab's folder"
        splitDownButton.toolTip = "Split down: a shell or claude in this tab's folder"
        splitRightButton.onPress = { [weak self] in self?.showSplitMenu(.sideBySide) }
        splitDownButton.onPress = { [weak self] in self?.showSplitMenu(.stacked) }
        [newButton, reviewButton, splitRightButton, splitDownButton].forEach(addSubview)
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
        reviewButton.isHidden = !project.repository.isGit
        if let tab = project.activeTab {
            reviewButton.toolTip = "Review changes of \(project.workspace(of: tab).name)"
        }
        let hasPanes = project.activeTab?.content == .panes
        splitRightButton.isEnabled = hasPanes
        splitDownButton.isEnabled = hasPanes
        needsLayout = true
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
        if !reviewButton.isHidden {
            let width = reviewButton.intrinsicContentSize.width
            reviewButton.frame = NSRect(
                x: right - Dims.reviewGap - width,
                y: buttonTop,
                width: width,
                height: Dims.button
            )
            right -= width + Dims.reviewGap + DesignTokens.Space.s2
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
    }

    // MARK: - Menus

    private func placeName(_ project: ProjectStore) -> (String, Icon) {
        project.repository.isGit ? ("IN YOUR BRANCH", .branch) : ("IN THIS FOLDER", .folder)
    }

    func showNewTabMenu() {
        guard let project, let window else { return }
        let (title, icon) = placeName(project)
        let place = project.repository.isGit ? project.mainName : project.project.name
        var shell = MenuItem("Shell", glyph: "❯", key: "1", hint: "A shell in your main checkout") { [weak project] in
            project?.newTab(.shell)
        }
        shell.iconColor = Theme.Color.textMuted
        shell.accessKey = "1"
        shell.isSelected = true
        var claude = MenuItem(
            "Claude",
            glyph: "✻",
            key: "2",
            hint: "claude in your main checkout: works on your files and your branch directly"
        ) { [weak project] in project?.newTab(.claude) }
        claude.iconColor = Theme.Color.accent
        claude.accessKey = "2"
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place), .item(shell), .item(claude)],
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
        var shell = MenuItem("Shell", glyph: "❯", hint: "A shell in the same folder") { [weak project] in
            project?.split(axis, kind: .shell, in: tab)
        }
        shell.iconColor = Theme.Color.textMuted
        shell.accessKey = "1"
        var claude = MenuItem("Claude", glyph: "✻", hint: "Another claude in the same folder") { [weak project] in
            project?.split(axis, kind: .claude, in: tab)
        }
        claude.iconColor = Theme.Color.accent
        claude.accessKey = "2"
        let title = axis == .sideBySide ? "SPLIT RIGHT" : "SPLIT DOWN"
        let icon: Icon = project.repository.isGit ? .branch : .folder
        let menu = PopupMenu(
            [.header(title, trailingIcon: icon, trailing: place), .item(shell), .item(claude)],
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
                ? "The workspace stays in the sidebar; click it to open the tab again" : "Closes without asking")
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

    private func review() {
        guard let project, let tab = project.activeTab else { return }
        hooks.review?(project, project.workspace(of: tab))
    }
}

/// One tab of the strip: glyph, name, status dot, pane count, and × on the active tab or under the
/// mouse; an inline field while renamed.
private final class TabButton: Surface {
    var onSelect: (() -> Void)?
    var onMenu: ((NSPoint) -> Void)?
    /// The × or a middle click: closes the tab as its menu's Close tab does.
    var onClose: (() -> Void)?
    private let tab: TabModel
    private weak var project: ProjectStore?
    private let icon: NSView
    private let name: TextLabel
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count: TextLabel
    private let accentLine = Surface(background: Theme.Color.accent)
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private var renameField: FieldBox?
    private let isSelected: Bool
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
        [icon, name, dot, count, close, accentLine].forEach(addSubview)
        accentLine.isHidden = !isSelected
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
