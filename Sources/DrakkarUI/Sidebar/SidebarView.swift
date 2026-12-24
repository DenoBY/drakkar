import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the status bar, the same in every window.
private enum SidebarMetrics {
    /// Status bar: `gap: 18px; padding: 0 14px`.
    static let statusGap: CGFloat = DesignTokens.Space.s18
    static let statusPadding = Metrics.statusBarPadding
    /// Labels carry a little slack on the right; the gap takes it back.
    static let labelSlack: CGFloat = 4
}

/// The side panel right of the mode rail, with the mode's first row on the inner tab strip's line.
///
/// The subscription limits stay at its bottom, the list scrolls above them. Only Workspaces has a panel
/// (`WorkMode.hasPanel`); the window hides it in the other modes. Files, Changes and Ask
/// are others, on the right (``PanelRail``).
package final class SidebarView: Surface {
    private let scroll = ChromeScrollView()
    private let workspaces: WorkspacesSidebar
    private let limits: SidebarLimitsView

    /// Creates the panel of `project`; `copyGroups` is the window's, `onNewWorkspaceWithOptions` opens the New
    /// workspace form.
    package init(
        project: ProjectStore,
        hooks: WindowHooks,
        copyGroups: CopyGroupStates,
        onNewWorkspaceWithOptions: @escaping (NewWorkspaceRequest?) -> Void
    ) {
        workspaces = WorkspacesSidebar(project: project, hooks: hooks, copyGroups: copyGroups)
        limits = SidebarLimitsView(app: project.windowApp)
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
        addSubview(limits)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func layout() {
        super.layout()
        // The first row on the tab strip's line. The scroller lies at the divider; only the content keeps the padding.
        let top = Metrics.panelContentTop
        let limitsHeight = limits.contentHeight
        limits.frame = NSRect(
            x: 0,
            y: bounds.height - limitsHeight,
            width: bounds.width - 1,
            height: limitsHeight
        )
        let bottom = limitsHeight > 0 ? limitsHeight : Metrics.sidebarPadding
        let height = max(0, bounds.height - top - bottom)
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width - 1, height: height)
        let width = scroll.contentSize.width
        // The new width first: wrapping cards and links measure their height at it.
        workspaces.resize(width: width)
        workspaces.frame = NSRect(
            origin: .zero,
            size: NSSize(width: width, height: max(workspaces.contentHeight, scroll.frame.height))
        )
        limits.isListCutAbove = workspaces.contentHeight > scroll.frame.height
    }
}

/// The status bar: where the active tab runs (not for this Mac's main checkout), its branch when it is not the title
/// bar's, the focused agent's model and context, the focused pane's grid while it resizes, a commit file's path and
/// hash, and the corner every bar of the window has (``StatusBarCorner``).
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
    private let commitLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// The tab of a commit's file: the file's path left of the commit's hash.
    private let commitFileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// The tab of a diff: its file, relative to the copy, after the branch as a file tab's bar has its path.
    private let fileLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var filePath = ""
    /// The focused agent's usage, `Opus 5.5 (Concise) · high · 51% of 1M`; layout folds it.
    private let usageLabel = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// What the focused agent reported and the parts the user ticked; `nil` for a shell or no agent.
    private var usage: (report: AgentUsage, parts: StatusBarParts)?
    private var loop: ObservationLoop?
    /// The pane and grid last rendered: a change of the same pane's grid is a resize.
    private var lastGrid: (pane: ObjectIdentifier, grid: TerminalGrid)?
    private var gridHider: Timer?
    private var showsGrid = false
    private let corner: StatusBarCorner?

    /// Creates the bar for `project`.
    package init(project: ProjectStore) {
        self.project = project
        corner = project.windowApp.map(StatusBarCorner.init(app:))
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        [location, branch, usageLabel, gridLabel, commitLabel, commitFileLabel, fileLabel].forEach(addSubview)
        corner?.add(to: self)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let tab = project.activeTab
        // A diff's copy may be another than the one selected in the sidebar.
        let diff = project.viewState.mode == .workspaces ? tab?.reviewDiff : nil
        let reviewed = diff.flatMap { project.workspace(at: $0.copy) }
        let workspace = reviewed ?? tab.map(project.workspace(of:)) ?? project.main
        locationPath =
            Self.showsLocation(isMain: workspace.isMain, onServer: project.isServerPlace)
            ? Self.locationPath(
                of: workspace.path,
                root: project.project.root,
                name: project.project.name,
                home: project.machineHome
            ) : ""
        // The branch is in the title bar and a workspace's projects are on its row: the bar names only a folder
        // without git.
        branch.attributedStringValue = project.repository.hasRepositories ? NSAttributedString() : Self.noGit
        trackResize(of: tab?.focusedPane)
        let commitFile = project.viewState.mode == .workspaces ? tab?.commitFile : nil
        commitLabel.stringValue = (diff?.commit).map { GitText.short($0.hash) } ?? commitFile?.shortHash ?? ""
        commitFileLabel.stringValue = commitFile?.path ?? ""
        if let grid = tab?.focusedPane?.terminalGrid, showsGrid {
            gridLabel.stringValue = "\(grid.columns)×\(grid.rows)"
        } else {
            gridLabel.stringValue = ""
        }
        // Only the agent in focus of the tab in front.
        let agent =
            project.viewState.mode == .workspaces ? tab?.focusedPane.flatMap { $0.kind.isAgent ? $0 : nil } : nil
        let parts = project.windowApp?.settings.statusBarParts ?? StatusBarParts()
        usage = agent?.usage.map { ($0, parts) }
        usageLabel.toolTip = agent?.usage.flatMap(UsageText.toolTip)
        // An untracked nested repository is listed as `folder/`.
        var shown = diff?.path ?? ""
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

    private static var noGit: NSAttributedString {
        NSAttributedString(
            string: "no git",
            attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
    }

    /// Returns whether the bar names where the copy is: not for this Mac's main checkout, whose folder the project's
    /// tab names already; a workspace and any copy on a server have a path worth telling.
    static func showsLocation(isMain: Bool, onServer: Bool) -> Bool {
        !isMain || onServer
    }

    /// Returns where a copy at `path` is: `<name>/<path inside the project>` inside the project's
    /// folder, as the pane header says it, else the path from `home`, the home folder of its machine.
    static func locationPath(of path: URL, root: URL, name: String, home: URL?) -> String {
        let standard = PathKey.standard(path)
        guard let inner = PathKey.relative(standard, to: PathKey.standard(root)) else {
            return PathKey.tilde(standard, home: home)
        }
        return inner.isEmpty ? name : name + "/" + inner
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
        let itemsEnd = corner?.place(in: self) ?? bounds.width - Dims.statusPadding
        let after = [branch].filter { !$0.attributedStringValue.string.isEmpty }
        let afterWidth = after.reduce(0) { $0 + $1.fittingWidth + gap }
        let details = [commitLabel, commitFileLabel, gridLabel].filter { !$0.stringValue.isEmpty }
        // A usage with nothing ticked or reported takes no place; without one nothing gives way to it.
        let usage = self.usage.flatMap { usage in
            UsageText.pieces(usage.report, parts: usage.parts).isEmpty ? nil : usage
        }
        let fit =
            usage.map { usage in
                UsageBarFit.fit(
                    available: itemsEnd - Dims.statusPadding,
                    left: (locationPath.isEmpty
                        ? 0 : measure(StatusBarFit.shortenings(of: locationPath).last ?? locationPath))
                        + afterWidth,
                    details: details.reduce(0) { $0 + $1.fittingWidth + gap }
                ) { fold in
                    let pieces = UsageText.pieces(usage.report, parts: usage.parts, fold: fold)
                    return measure(pieces.map(\.text).joined()) + gap
                }
            } ?? UsageBarFit()
        // A label's frame reaches half its slack past its text.
        var right = itemsEnd + Dims.labelSlack / 2
        for label in details {
            label.isHidden = !fit.showsDetails
            guard fit.showsDetails else { continue }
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
