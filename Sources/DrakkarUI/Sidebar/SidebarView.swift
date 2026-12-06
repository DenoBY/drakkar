import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the status bar, the same in every window.
private enum SidebarMetrics {
    /// Status bar: `gap: 18px; padding: 0 14px`.
    static let statusGap = Scale.length(18)
    static let statusPadding = Metrics.statusBarPadding
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}

/// The side panel right of the mode rail, with the mode's first row on the inner tab strip's line.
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

    /// Creates the panel of `project`; `copyGroups` is the window's, `onNewWorkspaceWithOptions` opens the New
    /// workspace form.
    package init(
        project: ProjectStore,
        hooks: WindowHooks,
        copyGroups: CopyGroupStates,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        self.project = project
        self.hooks = hooks
        workspaces = WorkspacesSidebar(project: project, hooks: hooks, copyGroups: copyGroups)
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
        // The first row on the tab strip's line. The scrollers lie at the divider; only the content keeps the
        // padding. Content with scrollers of its own pads itself, so those reach the divider too.
        let top = Metrics.panelContentTop
        let height = max(0, bounds.height - top - Metrics.sidebarPadding)
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width - 1, height: height)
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
/// bar's, the focused agent's model and limits, the focused pane's grid while it resizes, the shell, and the corner of
/// background activities.
///
/// In a narrow window the items give way in the order of ``UsageBarFit``; the corner never does.
package final class StatusBarView: Surface {
    private weak var project: ProjectStore?
    private let location = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Where the copy is, `drakkar/.worktrees/ws-3` or `~/.drakkar/worktrees/drakkar-1a2b3c4d/ws-3`;
    /// layout cuts it in the middle when the bar is short.
    private var locationPath = ""
    private let gridLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let shellLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// The tab of a commit's file: the file's path left of the commit's hash, where a terminal tab has its shell.
    private let commitFileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// Review: the file shown in the diff, relative to the copy, after the branch as a file tab's bar has its path.
    private let fileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var filePath = ""
    /// The focused agent's usage, `Opus 5.5 (Concise) · high · 51% of 1M · week 29% → Sat 04:00`; layout folds it.
    private let usageLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// What the focused agent reported and the parts the user ticked; `nil` for a shell, no agent or Review.
    private var usage: (report: AgentUsage, parts: StatusBarParts)?
    private var loop: ObservationLoop?
    /// The pane and grid last rendered: a change of the same pane's grid is a resize.
    private var lastGrid: (pane: ObjectIdentifier, grid: TerminalGrid)?
    private var gridHider: Timer?
    private var showsGrid = false
    /// The background activities, last on the right.
    private let tasks: ActivityCorner?

    /// Creates the bar for `project`.
    package init(project: ProjectStore) {
        self.project = project
        tasks = project.app.map { ActivityCorner(center: $0.activities) }
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        [location, branch, usageLabel, gridLabel, shellLabel, commitFileLabel, fileLabel].forEach(addSubview)
        if let tasks { addSubview(tasks) }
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
        // The title bar shows the main checkout's branch; the bar adds only a different one.
        branch.attributedStringValue =
            project.repository.hasRepositories && workspace.isMain || retired != nil
            ? NSAttributedString() : branchText(project, workspace: workspace)
        trackResize(of: tab?.focusedPane)
        // The grid and the shell belong to terminal tabs, which Review does not show.
        let inReview = project.mode == .review
        let commitFile = project.mode == .workspaces ? tab?.commitFile : nil
        shellLabel.stringValue =
            inReview ? "" : commitFile?.shortHash ?? PaneView.shellName(project.app?.settings.shell)
        commitFileLabel.stringValue = commitFile?.path ?? ""
        if let grid = tab?.focusedPane?.terminalGrid, showsGrid, !inReview {
            gridLabel.stringValue = "\(grid.columns)×\(grid.rows)"
        } else {
            gridLabel.stringValue = ""
        }
        // Only the agent in focus of the tab in front; Review shows a copy, not a pane.
        let agent = project.mode == .workspaces ? tab?.focusedPane.flatMap { $0.kind.isAgent ? $0 : nil } : nil
        let parts = project.app?.settings.statusBarParts ?? StatusBarParts()
        usage = agent?.usage.map { ($0, parts) }
        usageLabel.toolTip = agent?.usage.flatMap(UsageText.toolTip)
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

    override package func layout() {
        super.layout()
        let height = bounds.height
        typealias Dims = SidebarMetrics
        let gap = Dims.statusGap - Dims.labelSlack
        let font = DesignTokens.Text.monoSmall.nsFont
        func measure(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + Dims.labelSlack
        }
        // The corner keeps its place in the narrowest bar; the rest share what is left of it.
        let barRight = bounds.width - Dims.statusPadding
        let tasksStart = tasks?.place(atRight: barRight, height: height) ?? barRight
        let tasksRoom = tasksStart < barRight ? barRight - tasksStart + Dims.statusGap : 0
        let after = [branch].filter { !$0.attributedStringValue.string.isEmpty }
        let afterWidth = after.reduce(0) { $0 + $1.fittingWidth + gap }
        let shell = [shellLabel, commitFileLabel, gridLabel].filter { !$0.stringValue.isEmpty }
        // A usage with nothing ticked or reported takes no place; without one nothing gives way to it.
        let usage = self.usage.flatMap { usage in
            UsageText.pieces(usage.report, parts: usage.parts).isEmpty ? nil : usage
        }
        let fit =
            usage.map { usage in
                UsageBarFit.fit(
                    available: bounds.width - 2 * Dims.statusPadding - tasksRoom,
                    left: (locationPath.isEmpty
                        ? 0 : measure(StatusBarFit.shortenings(of: locationPath).last ?? locationPath))
                        + afterWidth,
                    shell: shell.reduce(0) { $0 + $1.fittingWidth + gap }
                ) { fold in
                    measure(UsageText.pieces(usage.report, parts: usage.parts, fold: fold).map(\.text).joined()) + gap
                }
            } ?? UsageBarFit()
        // A label's frame reaches half its slack past its text.
        var right = tasksRoom > 0 ? tasksStart - Dims.statusGap + Dims.labelSlack / 2 : barRight
        for label in shell {
            label.isHidden = !fit.showsShell
            guard fit.showsShell else { continue }
            let width = label.fittingWidth
            place(label, x: right - width, height: height, width: width)
            right -= width + gap
        }
        usageLabel.isHidden = usage == nil
        if let usage {
            let text = UsageText.attributed(
                UsageText.pieces(usage.report, parts: usage.parts, fold: fit.fold),
                font: font
            )
            if usageLabel.attributedStringValue != text { usageLabel.attributedStringValue = text }
            let width = usageLabel.fittingWidth
            place(usageLabel, x: right - width, height: height, width: width)
            right -= width + gap
        }
        // Only the path: the branch button names the machine of the copy, and the pane's strip its link.
        let locationRoom = right - Dims.statusPadding - afterWidth
        let shownLocation = StatusBarFit.shown(locationPath, width: locationRoom, measure: measure)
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
