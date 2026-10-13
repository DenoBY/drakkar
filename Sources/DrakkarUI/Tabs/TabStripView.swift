import AppKit
import DrakkarCore
import DrakkarState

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
        newButton.iconSize = 13
        newButton.toolTip = "New tab (⌘T)"
        newButton.onPress = { [weak self] in self?.showNewTabMenu() }
        reviewButton.keyHint = "⌘R"
        reviewButton.iconSize = 13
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
            let button = TabButton(tab: tab, project: project)
            button.onSelect = { [weak project] in project?.activate(tab) }
            button.onMenu = { [weak self] point in self?.showTabMenu(for: tab, at: point) }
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
        let height = bounds.height - 1
        var right = bounds.width - DesignTokens.Space.s8
        for button in [splitDownButton, splitRightButton] {
            button.frame = NSRect(x: right - 32, y: (height - 28) / 2, width: 32, height: 28)
            right -= 32 + DesignTokens.Space.s2
        }
        if !reviewButton.isHidden {
            let width = reviewButton.intrinsicContentSize.width
            reviewButton.frame = NSRect(x: right - 6 - width, y: (height - 28) / 2, width: width, height: 28)
            right -= width + 6 + DesignTokens.Space.s2
        }
        var x: CGFloat = 0
        let available = right - 40
        for button in tabButtons {
            let width = min(button.fittingWidth, max(80, available - x))
            button.frame = NSRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        newButton.frame = NSRect(x: x + 4, y: (height - 26) / 2, width: 28, height: 26)
    }

    // MARK: - Menus

    private func placeName(_ project: ProjectStore, for tab: TabModel?) -> (String, Icon, RGBA) {
        guard project.repository.isGit else { return ("IN THIS FOLDER", .folder, Theme.Color.textMuted) }
        return ("IN YOUR BRANCH", .branch, Theme.Color.statusRemote)
    }

    func showNewTabMenu() {
        guard let project, let window else { return }
        let (title, icon, _) = placeName(project, for: nil)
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
        menu.show(in: window, anchor: newButton.convert(newButton.bounds, to: nil), placement: .belowLeading) {
            [weak self] in self?.newButton.isOn = false
        }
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
        menu.show(in: window, anchor: button.convert(button.bounds, to: nil), placement: .belowTrailing) {
            [weak button] in button?.isOn = false
        }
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
        let right = MenuItem("Split right", icon: .splitRight, hint: "A shell or claude next to it, in the same copy") {
            [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.sideBySide)
        }
        let down = MenuItem("Split down", icon: .splitDown, hint: "A shell or claude below it, in the same copy") {
            [weak self] in
            project.activate(tab)
            self?.showSplitMenu(.stacked)
        }
        let closeHint =
            tab.isBusy
            ? "Asks first: its agent is busy"
            : (isWorkspace ? "The workspace stays in the sidebar; click it to open the tab again" : "Closes without asking")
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

/// One tab of the strip: glyph, name, status dot, pane count; an inline field while renamed.
private final class TabButton: Surface {
    var onSelect: (() -> Void)?
    var onMenu: ((NSPoint) -> Void)?
    private let tab: TabModel
    private weak var project: ProjectStore?
    private let icon: NSView
    private let name: TextLabel
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count: TextLabel
    private let accentLine = Surface(background: Theme.Color.accent)
    private var renameField: FieldBox?
    private let isSelected: Bool

    init(tab: TabModel, project: ProjectStore) {
        self.tab = tab
        self.project = project
        isSelected = project.activeTabID == tab.id
        switch tab.content {
        case .custom(let content):
            icon = TextLabel(content.glyph, font: Typography.glyph, color: Theme.Color.textMuted)
        case .panes where tab.primaryKind == .claude:
            icon = TextLabel("✻", font: Typography.glyph, color: Theme.Color.accent)
        case .panes:
            icon = IconView(.terminal, size: 13, color: Theme.Color.textMuted)
        }
        let nameColor =
            isSelected ? Theme.Color.textPrimary : (tab.primaryKind == .shell ? Theme.Color.textMuted : Theme.Color.textBody)
        name = TextLabel(project.title(of: tab), font: DesignTokens.Text.body.nsFont, color: nameColor)
        let panes = tab.orderedPanes.count
        count = TextLabel(panes > 1 ? "\(panes) panes" : "", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
        super.init(background: isSelected ? Theme.Color.surfaceTerminal : nil)
        dividers = [.right]
        dot.style = tab.agentPane == nil ? .hidden : tab.status.dotStyle
        dot.toolTip = tab.agentPane?.statusWord
        [icon, name, dot, count, accentLine].forEach(addSubview)
        accentLine.isHidden = !isSelected
        if project.renaming == .tab(tab.id) { startRename(project) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func startRename(_ project: ProjectStore) {
        let field = FieldBox(text: project.title(of: tab), font: DesignTokens.Text.body.nsFont, padding: DesignTokens.Space.s6)
        field.showsFocus = true
        field.field.delegate = self
        addSubview(field)
        renameField = field
        DispatchQueue.main.async { [weak field] in
            guard let field else { return }
            field.window?.makeFirstResponder(field.field)
            field.field.currentEditor()?.selectAll(nil)
        }
    }

    var fittingWidth: CGFloat {
        let padding = DesignTokens.Space.s12 + 2
        var width = padding * 2 + 14 + DesignTokens.Space.s8 + name.fittingWidth
        if dot.style != .hidden { width += DesignTokens.Space.s8 + Metrics.dotMedium }
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        if renameField != nil { width = max(width, 180) }
        return ceil(width)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        var x = DesignTokens.Space.s12 + 2
        let iconSize: CGFloat = icon is IconView ? 13 : 14
        if let label = icon as? TextLabel {
            place(label, x: x, height: height, width: 14)
        } else {
            icon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        }
        x += 14 + DesignTokens.Space.s8
        if let renameField {
            renameField.frame = NSRect(x: x - 4, y: (height - 24) / 2, width: bounds.width - x - 10, height: 24)
            name.isHidden = true
            return
        }
        let trailing =
            (dot.style == .hidden ? 0 : DesignTokens.Space.s8 + Metrics.dotMedium)
            + (count.stringValue.isEmpty ? 0 : DesignTokens.Space.s8 + count.fittingWidth)
        let nameWidth = min(name.fittingWidth, bounds.width - x - trailing - DesignTokens.Space.s12)
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth
        if dot.style != .hidden {
            x += DesignTokens.Space.s8
            dot.frame = NSRect(x: x, y: (height - Metrics.dotMedium) / 2, width: Metrics.dotMedium, height: Metrics.dotMedium)
            x += Metrics.dotMedium
        }
        if !count.stringValue.isEmpty {
            place(count, x: x + DesignTokens.Space.s8, height: height, width: count.fittingWidth)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if renameField == nil { onSelect?() }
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

    func controlTextDidEndEditing(_ notification: Notification) {
        if project?.renaming == .tab(tab.id) { project?.cancelRename() }
    }
}
