import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the status bar, the same in every window.
private enum SidebarMetrics {
    /// Status bar: `gap: 18px; padding: 0 14px`.
    static let statusGap = Scale.length(18)
    static let statusPadding = Metrics.statusBarPadding
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}

/// The side panel right of the mode rail, with the mode's content from its top padding.
///
/// It names no mode, the rail shows it; Review heads its content with its own row (the target).
///
/// Only Workspaces and Review have a panel (`WorkMode.hasPanel`); the window hides it in the others. The Files panel
/// is another one, on the right (``FilesPanelView``).
package final class SidebarView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    private let scroll = ChromeScrollView()
    private let workspaces: WorkspacesSidebar
    private var providedSidebars: [WorkMode: NSView] = [:]
    private var loop: ObservationLoop?

    /// Creates the panel of `project`; `onNewWorkspaceWithOptions` opens the New workspace form.
    package init(
        project: ProjectStore,
        hooks: WindowHooks,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        self.project = project
        self.hooks = hooks
        workspaces = WorkspacesSidebar(project: project, hooks: hooks)
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        workspaces.onNewWorkspaceWithOptions = onNewWorkspaceWithOptions
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.tracksContentWidth = true
        scroll.clipInsets = NSEdgeInsets(
            top: 0,
            left: Metrics.sidebarPadding,
            bottom: 0,
            right: Metrics.sidebarTrailingPadding
        )
        scroll.documentView = workspaces
        addSubview(scroll)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let content = sidebarContent(for: project.mode, project: project)
        if scroll.documentView !== content {
            scroll.documentView = content
            scroll.clipInsets =
                content is SidebarPaddedContent
                ? NSEdgeInsets()
                : NSEdgeInsets(
                    top: 0,
                    left: Metrics.sidebarPadding,
                    bottom: 0,
                    right: Metrics.sidebarTrailingPadding
                )
        }
        scroll.isHidden = content == nil
        needsLayout = true
    }

    private func sidebarContent(for mode: WorkMode, project: ProjectStore) -> NSView? {
        switch mode {
        case .workspaces:
            return workspaces
        case .sessions, .review, .backlog:
            if let view = providedSidebars[mode] { return view }
            let view = hooks.provider(for: mode)?.makeSidebar(for: project)
            providedSidebars[mode] = view
            return view
        }
    }

    override package func layout() {
        super.layout()
        let padding = Metrics.sidebarPadding
        // The scrollers lie at the divider; only the content keeps the padding. Content with scrollers of its
        // own pads itself, so those reach the divider too.
        scroll.frame = NSRect(x: 0, y: padding, width: bounds.width - 1, height: max(0, bounds.height - padding * 2))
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

/// Sidebar content that keeps the sidebar's side padding itself, for the scrollers of its own to reach the divider.
protocol SidebarPaddedContent: NSView {}

/// The status bar: where the active tab runs (not for this Mac's main checkout), its branch when it is not the title
/// bar's, agents that need the user, panes with the focused one's grid, and the shell.
package final class StatusBarView: Surface {
    private weak var project: ProjectStore?
    private let location = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Needs you and errors: one label each, so the bar's gap stands between them.
    private let counts = (0..<2).map { _ in
        TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    }
    /// Where the copy is, `drakkar/.worktrees/ws-3` or `~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3`;
    /// layout cuts it in the middle when the bar is short.
    private var locationPath = ""
    private let panesLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let gridLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let shellLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Review: the file shown in the diff, relative to the copy, after the counts as a file tab's bar has its path.
    private let fileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var filePath = ""
    private var loop: ObservationLoop?
    /// The pane and grid last rendered: a change of the same pane's grid is a resize.
    private var lastGrid: (pane: ObjectIdentifier, grid: TerminalGrid)?
    private var gridHider: Timer?
    private var showsGrid = false

    /// The machines of the copies, for the link of a server's copy after its path; `nil` for none.
    private weak var machines: MachineMarks?
    /// ` · reconnecting`, ` · offline since 14:20` after the path of a server's copy.
    private var linkSuffix = ""

    /// Creates the bar for `project`.
    package init(project: ProjectStore, machines: MachineMarks? = nil) {
        self.project = project
        self.machines = machines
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
        let shows = Self.showsLocation(
            isMain: workspace.isMain,
            isRetired: retired != nil,
            onServer: project.isServerPlace
        )
        locationPath =
            shows
            ? Self.locationPath(
                of: retired?.workspacePath ?? workspace.path,
                root: project.project.root,
                name: project.project.name
            ) : ""
        linkSuffix = shows ? machines?.link(ofWorkspace: workspace.path.path)?.statusBarSuffix ?? "" : ""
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

    /// Returns whether the bar names where the copy is: not for this Mac's main checkout, whose folder the project's tab
    /// names already; a workspace, a retired tab's folder and any copy on a server have a path worth telling.
    static func showsLocation(isMain: Bool, isRetired: Bool, onServer: Bool) -> Bool {
        !isMain || isRetired || onServer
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
        func add(_ color: RGBA, _ words: String) {
            let text = NSMutableAttributedString(
                string: "● ",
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
        // Only the path: the branch button names the machine of the copy, and the link of a server's copy follows.
        let suffix = linkSuffix
        let locationRoom = right - Dims.statusPadding - afterWidth - (suffix.isEmpty ? 0 : measure(suffix))
        let shownLocation = StatusBarFit.shown(locationPath, width: locationRoom, measure: measure) + suffix
        if location.stringValue != shownLocation { location.stringValue = shownLocation }
        location.isHidden = shownLocation.isEmpty
        var x = Dims.statusPadding
        // Without a location the next item starts at the bar's padding, with no gap left before it.
        for label in (location.isHidden ? [] : [location]) + after {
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
