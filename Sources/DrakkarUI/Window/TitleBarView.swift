import AppKit
import DrakkarCore
import DrakkarState

/// The window's title bar: traffic lights, sidebar toggle, project tabs, "+", and the branch widget.
///
/// Project tabs can be dragged to reorder them, into another window's title bar, or out of every
/// window into a new one.
package final class TitleBarView: Surface {
    private let model: WindowModel
    private let store: AppStore
    private let hooks: WindowHooks
    private let sidebarButton = ChromeButton(icon: .sidebar, style: .toolbar)
    private var tabs: [ProjectTabButton] = []
    private let openButton = ChromeButton(icon: .plus, style: .toolbar)
    private let branchButton = BranchButton()
    private var dropIndex: Int?
    private var loop: ObservationLoop?
    /// Opens a folder as a new project tab.
    var onOpenFolder: (() -> Void)?

    static let projectTabType = NSPasteboard.PasteboardType("dev.drakkar.project-tab")

    /// Creates the title bar of `window`.
    package init(window: WindowModel, store: AppStore, hooks: WindowHooks) {
        self.model = window
        self.store = store
        self.hooks = hooks
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.bottom]
        sidebarButton.onPress = { [weak self] in self?.model.selectedProject?.toggleSidebar() }
        openButton.iconSize = 14
        openButton.toolTip = "Open a project"
        openButton.onPress = { [weak self] in self?.onOpenFolder?() }
        branchButton.onPress = { [weak self] in self?.showBranchMenu() }
        [sidebarButton, openButton, branchButton].forEach(addSubview)
        registerForDraggedTypes([Self.projectTabType])
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        let selected = model.selectedProject
        tabs.forEach { $0.removeFromSuperview() }
        tabs = model.projects.map { project in
            let tab = ProjectTabButton(project: project, isSelected: project === selected)
            tab.onSelect = { [weak self, weak project] in
                guard let self, let project else { return }
                self.store.select(project)
            }
            tab.onDetach = { [weak self, weak project] screenPoint in
                guard let self, let project else { return }
                self.detach(project, at: screenPoint)
            }
            addSubview(tab)
            return tab
        }
        let hidden = selected?.isSidebarHidden ?? false
        sidebarButton.isOn = hidden
        sidebarButton.toolTip = hidden ? "Show sidebar (⌘B)" : "Hide sidebar (⌘B)"
        if let selected, selected.repository.isGit {
            branchButton.isHidden = false
            branchButton.show(branch: selected.mainName, ahead: selected.ahead, behind: selected.behind)
        } else {
            branchButton.isHidden = true
        }
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let height = bounds.height - 1
        let lightsWidth = Metrics.trafficLightInset * 2 + Metrics.trafficLightSpacing * 2 + 12
        sidebarButton.frame = NSRect(x: lightsWidth, y: (height - 28) / 2, width: 28, height: 28)
        var x = lightsWidth + 28 + DesignTokens.Space.s8
        let branchWidth = branchButton.isHidden ? 0 : branchButton.fittingWidth
        let right = bounds.width - (branchButton.isHidden ? 0 : branchWidth + DesignTokens.Space.s12 * 2)
        for (index, tab) in tabs.enumerated() {
            if dropIndex == index { x += 24 }
            let width = min(tab.fittingWidth, max(100, right - x - 44))
            tab.frame = NSRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        if dropIndex == tabs.count { x += 24 }
        openButton.frame = NSRect(x: x + 8, y: (height - 28) / 2, width: 28, height: 28)
        if !branchButton.isHidden {
            branchButton.frame = NSRect(
                x: bounds.width - DesignTokens.Space.s12 - branchWidth,
                y: (height - 28) / 2,
                width: branchWidth,
                height: 28
            )
        }
        positionTrafficLights()
    }

    /// Centres the window buttons in the 40-point bar, 16 points from the left edge.
    func positionTrafficLights() {
        guard let nsWindow = window, !nsWindow.styleMask.contains(.fullScreen),
            let close = nsWindow.standardWindowButton(.closeButton),
            let container = close.superview?.superview
        else { return }
        let barHeight = DesignTokens.Size.titlebar
        if container.frame.height != barHeight {
            container.frame = NSRect(
                x: container.frame.minX,
                y: nsWindow.frame.height - barHeight,
                width: container.frame.width,
                height: barHeight
            )
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, kind) in kinds.enumerated() {
            guard let button = nsWindow.standardWindowButton(kind), let parent = button.superview else { continue }
            let size = button.frame.size
            let centerY = parent.convert(NSPoint(x: 0, y: container.frame.height / 2), from: container).y
            let x = Metrics.trafficLightInset - (size.width - 12) / 2 + CGFloat(index) * Metrics.trafficLightSpacing
            button.setFrameOrigin(NSPoint(x: x, y: (centerY - size.height / 2).rounded()))
        }
    }

    // MARK: - Window dragging

    override package func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.performZoom(nil)
        } else {
            window?.performDrag(with: event)
        }
    }

    // MARK: - Dropping project tabs

    override package func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override package func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let point = convert(sender.draggingLocation, from: nil)
        let index = tabs.firstIndex { point.x < $0.frame.midX } ?? tabs.count
        if dropIndex != index {
            dropIndex = index
            needsLayout = true
        }
        return .move
    }

    override package func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropIndex = nil
        needsLayout = true
    }

    override package func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            dropIndex = nil
            needsLayout = true
        }
        guard let path = sender.draggingPasteboard.string(forType: Self.projectTabType),
            let project = store.project(at: URL(filePath: path, directoryHint: .isDirectory))
        else { return false }
        var index = dropIndex ?? model.projects.count
        if let current = model.projects.firstIndex(where: { $0 === project }), current < index { index -= 1 }
        store.move(project, to: model, at: index)
        return true
    }

    private func detach(_ project: ProjectStore, at screenPoint: NSPoint) {
        let size = window?.frame.size ?? NSSize(width: 1200, height: 800)
        let frame = WindowGeometry(
            x: screenPoint.x - 120,
            y: screenPoint.y - size.height + 20,
            width: size.width,
            height: size.height
        )
        store.detach(project, frame: frame)
    }

    // MARK: - Branch menu

    private func showBranchMenu() {
        guard let project = model.selectedProject, let nsWindow = window else { return }
        branchButton.isOn = true
        Task { [weak self] in
            let refs = await project.branchRefs()
            guard let self else { return }
            let entries = BranchMenu.entries(for: project, refs: refs, hooks: self.hooks)
            let menu = PopupMenu(
                entries,
                width: Metrics.branchMenuWidth,
                searchPlaceholder: "Search branches and actions"
            )
            let anchor = self.branchButton.convert(self.branchButton.bounds, to: nil)
            menu.show(in: nsWindow, anchor: anchor, placement: .belowTrailing) { [weak self] in
                self?.branchButton.isOn = false
            }
        }
    }
}

/// A project tab: worst status dot, name, tab count.
private final class ProjectTabButton: Surface, NSDraggingSource {
    var onSelect: (() -> Void)?
    /// The tab was dropped outside every Drakkar window, at a point on screen.
    var onDetach: ((NSPoint) -> Void)?
    private weak var project: ProjectStore?
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name: TextLabel
    private let count: TextLabel
    private var mouseDownPoint: NSPoint?

    init(project: ProjectStore, isSelected: Bool) {
        self.project = project
        name = TextLabel(
            project.project.name,
            font: isSelected ? DesignTokens.Text.bodyStrong.nsFont : DesignTokens.Text.body.nsFont,
            color: isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        )
        let tabCount = project.openTabs.count
        count = TextLabel(
            isSelected && tabCount > 1 ? "\(tabCount) tabs" : "",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceChrome : nil)
        dividers = [.right]
        dot.style = project.tabs.isEmpty ? .idle : project.status.dotStyle
        if project.status == .idle || project.status == .stopped { dot.style = .idle }
        toolTip = project.project.root.path(percentEncoded: false)
        [dot, name, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        var width = DesignTokens.Space.s16 * 2 + Metrics.dotLarge + DesignTokens.Space.s8 + name.fittingWidth
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        return max(160, ceil(width))
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s16
        dot.frame = NSRect(x: x, y: (height - 8) / 2, width: 8, height: 8)
        x += 8 + DesignTokens.Space.s8
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        let nameWidth = min(name.fittingWidth, bounds.width - x - DesignTokens.Space.s16 - countWidth)
        place(name, x: x, height: height, width: nameWidth)
        if countWidth > 0 {
            place(count, x: x + nameWidth + DesignTokens.Space.s8, height: height, width: countWidth)
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        onSelect?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let project else { return }
        let distance = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        guard distance > 6 else { return }
        mouseDownPoint = nil
        let item = NSPasteboardItem()
        item.setString(project.project.root.path(percentEncoded: false), forType: TitleBarView.projectTabType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == [] else { return }
        // Dropped on a window's content (not a title bar) counts as no move either.
        let overWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        if !overWindow { onDetach?(screenPoint) }
    }
}

/// The branch widget: `⎇ main ↑2 ▾`.
private final class BranchButton: ChromeButton {
    private let branchIcon = IconView(.branch, size: 14, color: Theme.Color.statusRemote)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: 10, color: Theme.Color.textMuted)

    init() {
        super.init(style: .secondary)
        toolTip = "Branch of the project in your main checkout"
        [branchIcon, name, counts, chevron].forEach(addSubview)
    }

    func show(branch: String, ahead: Int, behind: Int) {
        name.stringValue = branch
        var parts: [String] = []
        if ahead > 0 { parts.append("↑\(ahead)") }
        if behind > 0 { parts.append("↓\(behind)") }
        counts.stringValue = parts.joined(separator: " ")
        needsLayout = true
        needsDisplay = true
    }

    var fittingWidth: CGFloat {
        var width =
            DesignTokens.Space.s10 * 2 + 14 + DesignTokens.Space.s8 + name.fittingWidth + DesignTokens.Space.s8 + 10
        if !counts.stringValue.isEmpty { width += DesignTokens.Space.s8 + counts.fittingWidth }
        return ceil(width)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = DesignTokens.Radius.sm
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        (isOn ? Theme.Color.surfaceSelected : Theme.Color.surfaceChrome).nsColor.setFill()
        shape.fill()
        Theme.Color.borderControl.nsColor.setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = DesignTokens.Space.s10
        branchIcon.frame = NSRect(x: x, y: (height - 14) / 2, width: 14, height: 14)
        x += 14 + DesignTokens.Space.s8
        let nameWidth = name.fittingWidth
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8
        if !counts.stringValue.isEmpty {
            let width = counts.fittingWidth
            place(counts, x: x, height: height, width: width)
            x += width + DesignTokens.Space.s8
        }
        chevron.frame = NSRect(x: x, y: (height - 10) / 2, width: 10, height: 10)
    }
}

/// Rows of the branch menu: git actions, then Recent, Local and Remote branches.
enum BranchMenu {
    static func entries(for project: ProjectStore, refs: [BranchRef], hooks: WindowHooks) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        func action(_ title: String, _ icon: Icon, _ key: String?, _ run: ((ProjectStore) -> Void)?) {
            entries.append(
                .item(
                    MenuItem(title, icon: icon, key: key) { [weak project] in
                        guard let project else { return }
                        run?(project)
                    }
                )
            )
        }
        action("Update project", .update, "⌥⌘T", hooks.updateProject)
        action("Commit…", .commit, "⌘K") { project in
            hooks.commit?(project, CommitRequest(allFiles: false, message: nil) { _ in })
        }
        action(project.ahead > 0 ? "Push… ↑\(project.ahead)" : "Push…", .push, "⇧⌘K", hooks.push)
        entries.append(.divider)
        action("New branch…", .plus, "⌥⌘N", hooks.newBranch)
        action("Checkout tag or revision…", .tag, nil, hooks.checkoutRevision)
        entries.append(.divider)

        let inWorkspace: [String: String] = Dictionary(
            project.workspaces.compactMap { workspace in workspace.branch.map { ($0, workspace.name) } },
            uniquingKeysWith: { first, _ in first }
        )
        let locals = refs.filter { $0.kind == .local }
        let recent = locals.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .filter { inWorkspace[$0.name] == nil }.prefix(3)
        func branchRow(_ ref: BranchRef, depth: Int, note: String?, title: String? = nil) -> MenuEntry {
            let name = title ?? ref.name
            let favourite = ref.kind == .local && ["main", "master"].contains(name)
            var item = MenuItem(name, icon: favourite ? .star : .branch) { [weak project] in
                guard let project else { return }
                hooks.branchActions?(project, ref)
            }
            item.indent = CGFloat(depth) * 16
            item.iconColor = favourite ? Theme.Color.statusWaiting : Theme.Color.statusRemote
            item.iconFill = ref.isCurrent ? Theme.Color.statusWaiting : nil
            item.isSelected = ref.isCurrent && depth == 1 && note == ref.upstream
            if let workspace = inWorkspace[ref.name], ref.kind == .local {
                item.note = "in workspace \(workspace)"
                item.noteColor = Theme.Color.statusWaiting
                item.isEnabled = false
                item.hint = "Checked out in a workspace; open its tab instead"
            } else {
                item.note = note
                item.showsMore = true
            }
            return .item(item)
        }
        func group(_ title: String, depth: Int, icon: Icon = .chevronDown) {
            var item = MenuItem(title, icon: icon)
            item.isGroup = icon == .chevronDown
            item.iconColor = Theme.Color.textMuted
            item.indent = CGFloat(depth) * 16
            entries.append(.item(item))
        }
        if !recent.isEmpty {
            group("Recent", depth: 0)
            for ref in recent { entries.append(branchRow(ref, depth: 1, note: ref.upstream)) }
        }
        if !locals.isEmpty {
            group("Local", depth: 0)
            for ref in locals { entries.append(branchRow(ref, depth: 1, note: nil)) }
        }
        let remotes = refs.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }
        if !remotes.isEmpty {
            group("Remote", depth: 0)
            let byRemote = Dictionary(grouping: remotes) { String($0.name.prefix { $0 != "/" }) }
            for remote in byRemote.keys.sorted() {
                group(remote, depth: 1, icon: .folder)
                for ref in byRemote[remote] ?? [] {
                    entries.append(
                        branchRow(ref, depth: 2, note: nil, title: String(ref.name.dropFirst(remote.count + 1)))
                    )
                }
            }
        }
        return entries
    }
}
