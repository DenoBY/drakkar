import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the sidebar's mode items and of the status bar, the same in every window.
private enum SidebarMetrics {
    /// Divider under the mode items: `margin: 8px 4px`.
    static let dividerMargin = Scale.length(8)
    static let dividerInset = Scale.length(4)
    /// Mode item: `padding: 0 10px; gap: 10px`, icon 15, dot 7, count at least 16 wide.
    static let itemPadding = Scale.length(10)
    static let itemIcon: CGFloat = 15
    static let itemGap = Scale.length(10)
    static let countMinWidth = Scale.length(16)
    /// Status bar: `gap: 18px; padding: 0 14px`.
    static let statusGap = Scale.length(18)
    static let statusPadding = Scale.length(14)
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}

/// The sidebar: mode items (Workspaces ⌘1, Sessions ⌘2, Review ⌘3, Files ⌘4, Backlog ⌘5) and the mode's content.
///
/// A folder without git has no Review item.
package final class SidebarView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    private let modeItems: [ModeItem]
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let scroll = ChromeScrollView()
    private let workspaces: WorkspacesSidebar
    private var providedSidebars: [WorkMode: NSView] = [:]
    private var loop: ObservationLoop?

    /// Creates the sidebar of `project`; `onNewWorkspaceWithOptions` opens the New workspace form.
    package init(
        project: ProjectStore,
        hooks: WindowHooks,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        self.project = project
        self.hooks = hooks
        modeItems = [
            ModeItem(.workspaces, title: "Workspaces", icon: .workspaces, command: "workspaces"),
            ModeItem(.sessions, title: "Sessions", icon: .sessions, command: "sessions"),
            ModeItem(.review, title: "Review", icon: .review, command: "reviewMode"),
            ModeItem(.files, title: "Files", icon: .folder, command: "files"),
            ModeItem(.backlog, title: "Backlog", icon: .backlog, command: "backlog"),
        ]
        workspaces = WorkspacesSidebar(project: project, hooks: hooks)
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        workspaces.onNewWorkspaceWithOptions = onNewWorkspaceWithOptions
        for item in modeItems {
            let mode = item.mode
            item.onPick = { [weak project] in project?.show(mode) }
            addSubview(item)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // A legacy scroller ("Show scroll bars: Always") takes its width from the rows, so their right
        // ends (counts, a copy's state) keep the sidebar's padding instead of running under it.
        scroll.tracksContentWidth = true
        scroll.documentView = workspaces
        addSubview(divider)
        addSubview(scroll)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let keymap = project.app?.settings.keymap ?? [:]
        for item in modeItems {
            item.isSelected = project.mode == item.mode
            item.toolTip = Keymap.tip(item.name, command: item.command, in: keymap)
            switch item.mode {
            case .workspaces:
                // The worst status of the whole project and the ring of an event not seen, as on the project
                // tab: from Sessions, Review or Files the agents' news shows here too. In Workspaces the rows
                // below ring it, as the shown project's tab leaves it to them.
                let status = project.status
                item.show(
                    dot: project.tabs.isEmpty ? .hidden : status.dotStyle,
                    unseen: project.tabs.isEmpty || item.isSelected ? nil : project.unseenEvent?.dotStyle,
                    count: countText(project.workspaces.count)
                )
            case .sessions:
                item.show(dot: .hidden, unseen: nil, count: countText(project.sessionCount))
            case .files, .review:
                item.show(dot: .hidden, unseen: nil, count: "")
            case .backlog:
                // The tasks in Todo; the backlog has no agent of its own, so no dot.
                item.show(dot: .hidden, unseen: nil, count: countText(project.rootBacklog?.todoCount ?? 0))
            }
        }
        modeItems.first { $0.mode == .review }?.isHidden = !project.repository.hasRepositories
        let content = sidebarContent(for: project.mode, project: project)
        if scroll.documentView !== content { scroll.documentView = content }
        scroll.isHidden = content == nil
        divider.isHidden = content == nil
        needsLayout = true
    }

    private func countText(_ count: Int) -> String {
        count == 0 ? "" : "\(count)"
    }

    private func sidebarContent(for mode: WorkMode, project: ProjectStore) -> NSView? {
        switch mode {
        case .workspaces:
            return workspaces
        case .sessions, .files, .review, .backlog:
            if let view = providedSidebars[mode] { return view }
            let view = hooks.provider(for: mode)?.makeSidebar(for: project)
            providedSidebars[mode] = view
            return view
        }
    }

    override package func layout() {
        super.layout()
        let padding = Metrics.sidebarPadding
        let width = bounds.width - padding * 2
        var y = padding
        for item in modeItems where !item.isHidden {
            item.frame = NSRect(x: padding, y: y, width: width, height: Metrics.modeRowHeight)
            y += Metrics.modeRowHeight + DesignTokens.Space.s2
        }
        typealias Dims = SidebarMetrics
        y += Dims.dividerMargin - DesignTokens.Space.s2
        divider.frame = NSRect(x: padding + Dims.dividerInset, y: y, width: width - Dims.dividerInset * 2, height: 1)
        y += 1 + Dims.dividerMargin
        scroll.frame = NSRect(x: padding, y: y, width: width, height: max(0, bounds.height - y - padding))
        if let document = scroll.documentView {
            let documentWidth = scroll.contentSize.width
            // The new width first: wrapping cards and links measure their height at it.
            if let document = document as? ClipWidthDocument {
                document.resize(width: documentWidth)
            }
            let height = (document as? WorkspacesSidebar)?.contentHeight ?? scroll.frame.height
            document.frame = NSRect(
                origin: .zero,
                size: NSSize(width: documentWidth, height: max(height, scroll.frame.height))
            )
        }
    }
}

/// One mode item: icon, title, worst status dot, count.
private final class ModeItem: Surface {
    let mode: WorkMode
    let name: String
    /// The Keymap command that shows the mode, whose shortcut the tooltip names.
    let command: String
    var onPick: (() -> Void)?
    var isSelected = false {
        didSet {
            background = isSelected ? Theme.Color.surfaceSelected : nil
            title.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
            count.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        }
    }
    private let icon: IconView
    private let title: TextLabel
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(_ mode: WorkMode, title: String, icon: Icon, command: String) {
        self.mode = mode
        self.name = title
        self.command = command
        self.icon = IconView(icon, size: SidebarMetrics.itemIcon, color: Theme.Color.textBody)
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        count.alignment = .right
        [self.icon, self.title, dot, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the dot of `style`, ringed by `unseen` for an event not seen yet, and the count.
    func show(dot style: DotStyle, unseen: DotStyle?, count text: String) {
        dot.style = style
        dot.unseenRing = unseen
        count.stringValue = text
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        icon.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        typealias Dims = SidebarMetrics
        let iconSize = Dims.itemIcon
        icon.frame = NSRect(x: Dims.itemPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        // Without a count the dot takes its place at the right edge instead of leaving a gap.
        let hasCount = !count.stringValue.isEmpty
        let countWidth = hasCount ? max(Dims.countMinWidth, count.fittingWidth) : 0
        place(count, x: bounds.width - Dims.itemPadding - countWidth, height: height, width: countWidth)
        let dotSize = Metrics.dotMedium
        dot.frame = NSRect(
            x: bounds.width - Dims.itemPadding - countWidth - (hasCount ? Dims.itemGap : 0) - dotSize,
            y: (height - dotSize) / 2,
            width: dotSize,
            height: dotSize
        )
        let titleX = Dims.itemPadding + iconSize + Dims.itemGap
        place(title, x: titleX, height: height, width: dot.frame.minX - titleX - Dims.itemGap)
    }

    override func mouseDown(with event: NSEvent) {
        onPick?()
    }
}

/// The status bar: the Git log toggle, where the active tab runs, its branch when it is not the title bar's, agents by status,
/// panes with the focused one's grid, and the shell.
package final class StatusBarView: Surface {
    private weak var project: ProjectStore?
    private let location = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Working, needs you and errors: one label each, so the bar's gap stands between them.
    private let counts = (0..<3).map { _ in
        TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    }
    /// Where the copy is, `drakkar/.worktrees/ws-3` or `~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3`;
    /// layout cuts it in the middle when the bar is short.
    private var locationPath = ""
    private let panesLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let gridLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let shellLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Review: the file shown in the diff, relative to the copy, after the counts as in Files.
    private let fileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var filePath = ""
    private var loop: ObservationLoop?
    /// The pane and grid last rendered: a change of the same pane's grid is a resize.
    private var lastGrid: (pane: ObjectIdentifier, grid: TerminalGrid)?
    private var gridHider: Timer?
    private var showsGrid = false

    /// Creates the bar for `project`.
    package init(project: ProjectStore) {
        self.project = project
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        ([location, branch] + counts + [panesLabel, gridLabel, shellLabel, fileLabel]).forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let tab = project.activeTab
        // In Review the bar tells the copy under review, as the tab's copy elsewhere.
        let reviewed =
            project.mode == .review ? project.reviewPosition.flatMap { project.workspace(at: $0.target) } : nil
        let workspace = reviewed ?? tab.map(project.workspace(of:)) ?? project.main
        // A tab whose workspace was deleted keeps its path; its branch is gone.
        let retired = reviewed == nil ? tab.flatMap { $0.retirement == nil ? nil : $0 } : nil
        locationPath = Self.locationPath(
            of: retired?.workspacePath ?? workspace.path,
            root: project.project.root,
            name: project.project.name
        )
        // The title bar shows the main checkout's branch; the bar adds only a different one.
        branch.attributedStringValue =
            project.repository.hasRepositories && workspace.isMain || retired != nil
            ? NSAttributedString() : branchText(project, workspace: workspace)
        let items = countItems(project.counts)
        for (index, label) in counts.enumerated() {
            label.attributedStringValue = index < items.count ? items[index] : NSAttributedString()
        }
        let panes = tab?.orderedPanes.count ?? 0
        let paneText = panes == 0 ? "no pane" : (panes == 1 ? "1 pane" : "\(panes) panes")
        trackResize(of: tab?.focusedPane)
        // Panes and the shell belong to terminal tabs, which Review does not show.
        let inReview = project.mode == .review
        panesLabel.stringValue = inReview ? "" : paneText
        shellLabel.stringValue = inReview ? "" : PaneView.shellName(project.app?.settings.shell)
        if let grid = tab?.focusedPane?.terminalGrid, showsGrid, !inReview {
            gridLabel.stringValue = "\(grid.columns)×\(grid.rows)"
        } else {
            gridLabel.stringValue = ""
        }
        // An untracked nested repository is listed as `folder/`.
        var shown = inReview ? (project.reviewPosition?.file ?? "") : ""
        if shown.hasSuffix("/") { shown.removeLast() }
        filePath = shown
        fileLabel.toolTip = shown.isEmpty ? nil : workspace.path.appending(path: shown).path(percentEncoded: false)
        needsLayout = true
    }

    /// The size shows while a window or split resize changes the focused pane's grid, and
    /// hides a second after it stops.
    private func trackResize(of pane: PaneModel?) {
        guard let pane, let grid = pane.terminalGrid else {
            lastGrid = nil
            return
        }
        let id = ObjectIdentifier(pane)
        defer { lastGrid = (id, grid) }
        guard let last = lastGrid, last.pane == id, last.grid != grid else { return }
        showsGrid = true
        gridHider?.invalidate()
        gridHider = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.showsGrid = false
                self?.render()
            }
        }
    }

    private func branchText(_ project: ProjectStore, workspace: WorkspaceModel) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        guard project.repository.hasRepositories else {
            return NSAttributedString(
                string: "no git",
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        }
        let text = NSMutableAttributedString(
            string: "⎇ ",
            attributes: [.font: font, .foregroundColor: Theme.Color.statusRemote.nsColor]
        )
        // Only a workspace has a Merge to name; an agent's copy or an external worktree has none. A
        // workspace of several repositories merges each project into its own branch: the bar names its
        // branch and projects instead.
        let name =
            if workspace.isMain {
                project.mainName
            } else if let group = project.workspaceGroup(of: workspace), let row = project.groupRow(of: workspace) {
                Self.groupBranch(group.branch, projects: row.names)
            } else if workspace.isWorkspace {
                "\(workspace.name) → \(project.mergeTarget(of: workspace).name)"
            } else {
                workspace.name
            }
        text.append(
            NSAttributedString(
                string: name,
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        return text
    }

    /// Returns what the bar says of a workspace of several repositories on `branch`:
    /// `feature/payments · api, web, docs`.
    static func groupBranch(_ branch: String, projects: [String]) -> String {
        projects.isEmpty ? branch : "\(branch) · \(projects.joined(separator: ", "))"
    }

    /// Returns where a copy at `path` is: `<name>/<path inside the project>` inside the project's
    /// folder, as the pane header says it, else the path from the home folder.
    static func locationPath(of path: URL, root: URL, name: String) -> String {
        let rootParts = root.standardizedFileURL.pathComponents
        let parts = path.standardizedFileURL.pathComponents
        guard parts.starts(with: rootParts) else {
            return (path.standardizedFileURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        }
        return ([name] + parts.dropFirst(rootParts.count)).joined(separator: "/")
    }

    private func countItems(_ counts: AgentCounts) -> [NSAttributedString] {
        let font = DesignTokens.Text.monoSmall.nsFont
        var items: [NSAttributedString] = []
        func add(_ color: RGBA, _ words: String, glyph: String = "●") {
            let text = NSMutableAttributedString(
                string: glyph + " ",
                attributes: [.font: font, .foregroundColor: color.nsColor]
            )
            text.append(
                NSAttributedString(
                    string: words,
                    attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
            items.append(text)
        }
        if counts.working > 0 { add(Theme.Color.statusWorking, "\(counts.working) working") }
        // The ring of the dot: the agents' turns are over, their background subagents work.
        if counts.waiting > 0 { add(Theme.Color.statusWorking, "\(counts.waiting) waiting", glyph: "○") }
        if counts.needsYou > 0 { add(Theme.Color.statusWaiting, "\(counts.needsYou) needs you") }
        if counts.failures.count == 1, let word = counts.failures.first {
            add(Theme.Color.statusError, "1 \(word)")
        } else if counts.failures.count > 1 {
            add(Theme.Color.statusError, "\(counts.failures.count) errors")
        }
        return items
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        typealias Dims = SidebarMetrics
        var right = bounds.width - Dims.statusPadding
        for label in [shellLabel, gridLabel, panesLabel] where !label.stringValue.isEmpty {
            let width = label.fittingWidth
            place(label, x: right - width, height: height, width: width)
            right -= width + Dims.statusGap - Dims.labelSlack
        }
        let font = DesignTokens.Text.monoSmall.nsFont
        func measure(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + Dims.labelSlack
        }
        let after = ([branch] + counts).filter { !$0.attributedStringValue.string.isEmpty }
        let afterWidth = after.reduce(0) { $0 + $1.fittingWidth + Dims.statusGap - Dims.labelSlack }
        let prefix = "This Mac · "
        // The prefix and the path share one label, so one slack is counted twice.
        let locationRoom = right - Dims.statusPadding - afterWidth - measure(prefix) + Dims.labelSlack
        let shownLocation = prefix + StatusBarFit.shown(locationPath, width: locationRoom, measure: measure)
        if location.stringValue != shownLocation { location.stringValue = shownLocation }
        var x = Dims.statusPadding
        for label in [location] + after {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + Dims.statusGap - Dims.labelSlack
        }
        fileLabel.isHidden = filePath.isEmpty
        guard !filePath.isEmpty else { return }
        let room = max(0, right - x + Dims.statusGap - Dims.labelSlack)
        let text = StatusBarFit.shown(filePath, width: room, measure: measure)
        if fileLabel.stringValue != text { fileLabel.stringValue = text }
        place(fileLabel, x: x, height: height, width: min(fileLabel.fittingWidth, room))
    }
}
