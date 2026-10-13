import AppKit
import DrakkarCore
import DrakkarState

/// The sidebar: mode items (Workspaces ⌘1, Sessions ⌘2, Files ⌘3), the mode's content, and the
/// Git log button at the bottom.
package final class SidebarView: Surface {
    private weak var project: ProjectStore?
    private let hooks: WindowHooks
    private let modeItems: [ModeItem]
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let scroll = NSScrollView()
    private let workspaces: WorkspacesSidebar
    private var providedSidebars: [WorkMode: NSView] = [:]
    private let gitLogButton = ChromeButton("Git log", icon: .commit, style: .row)
    private var loop: ObservationLoop?

    /// Creates the sidebar of `project`; `onNewWorkspaceWithOptions` opens the New workspace form.
    package init(project: ProjectStore, hooks: WindowHooks, onNewWorkspaceWithOptions: @escaping () -> Void) {
        self.project = project
        self.hooks = hooks
        modeItems = [
            ModeItem(.workspaces, title: "Workspaces", icon: .workspaces, key: "⌘1"),
            ModeItem(.sessions, title: "Sessions", icon: .sessions, key: "⌘2"),
            ModeItem(.files, title: "Files", icon: .folder, key: "⌘3"),
        ]
        workspaces = WorkspacesSidebar(project: project, hooks: hooks)
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        workspaces.onNewWorkspaceWithOptions = onNewWorkspaceWithOptions
        for item in modeItems {
            item.onPick = { [weak project] in project?.show(item.mode) }
            addSubview(item)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = workspaces
        addSubview(divider)
        addSubview(scroll)
        gitLogButton.keyHint = "⌘9"
        gitLogButton.toolTip = "Show or hide the Git log (⌘9)"
        gitLogButton.textColor = Theme.Color.textBody
        gitLogButton.onPress = { [weak project] in project?.toggleGitLog() }
        addSubview(gitLogButton)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        for item in modeItems {
            item.isSelected = project.mode == item.mode
            switch item.mode {
            case .workspaces:
                // The worst status of the whole project, as on the project tab.
                let status = project.status
                item.show(
                    dot: project.tabs.isEmpty ? .hidden : status.dotStyle,
                    count: countText(project.workspaces.count)
                )
            case .sessions:
                item.show(dot: .hidden, count: countText(project.sessionCount))
            case .files:
                item.show(dot: .hidden, count: "")
            }
        }
        let content = sidebarContent(for: project.mode, project: project)
        if scroll.documentView !== content { scroll.documentView = content }
        scroll.isHidden = content == nil
        gitLogButton.isHidden = project.mode != .workspaces || !project.repository.isGit
        gitLogButton.isOn = project.isGitLogOpen
        needsLayout = true
    }

    private func countText(_ count: Int) -> String {
        count == 0 ? "" : "\(count)"
    }

    private func sidebarContent(for mode: WorkMode, project: ProjectStore) -> NSView? {
        switch mode {
        case .workspaces:
            return workspaces
        case .sessions, .files:
            if let view = providedSidebars[mode] { return view }
            let provider = mode == .sessions ? hooks.sessions : hooks.files
            let view = provider?.makeSidebar(for: project)
            providedSidebars[mode] = view
            return view
        }
    }

    override package func layout() {
        super.layout()
        let padding = Metrics.sidebarPadding
        let width = bounds.width - padding * 2
        var y = padding
        for item in modeItems {
            item.frame = NSRect(x: padding, y: y, width: width, height: Metrics.modeRowHeight)
            y += Metrics.modeRowHeight + DesignTokens.Space.s2
        }
        y += 8 - DesignTokens.Space.s2
        divider.frame = NSRect(x: padding + 4, y: y, width: width - 8, height: 1)
        y += 1 + 8
        let bottom: CGFloat = gitLogButton.isHidden ? padding : padding + Metrics.modeRowHeight + 16
        gitLogButton.frame = NSRect(
            x: padding,
            y: bounds.height - padding - Metrics.modeRowHeight,
            width: width,
            height: Metrics.modeRowHeight
        )
        scroll.frame = NSRect(x: padding, y: y, width: width, height: max(0, bounds.height - y - bottom))
        if let document = scroll.documentView {
            let height = (document as? WorkspacesSidebar)?.contentHeight ?? scroll.frame.height
            document.frame = NSRect(x: 0, y: 0, width: width, height: max(height, scroll.frame.height))
        }
    }
}

/// One mode item: icon, title, worst status dot, count.
private final class ModeItem: Surface {
    let mode: WorkMode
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

    init(_ mode: WorkMode, title: String, icon: Icon, key: String) {
        self.mode = mode
        self.icon = IconView(icon, size: 15, color: Theme.Color.textBody)
        self.title = TextLabel(title, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        toolTip = "\(title) (\(key))"
        count.alignment = .right
        [self.icon, self.title, dot, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(dot style: DotStyle, count text: String) {
        dot.style = style
        count.stringValue = text
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        icon.color = isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        icon.frame = NSRect(x: 10, y: (height - 15) / 2, width: 15, height: 15)
        let countWidth = max(16, count.fittingWidth)
        place(count, x: bounds.width - 10 - countWidth, height: height, width: countWidth)
        dot.frame = NSRect(x: bounds.width - 10 - countWidth - 10 - 7, y: (height - 7) / 2, width: 7, height: 7)
        place(title, x: 35, height: height, width: dot.frame.minX - 45)
    }

    override func mouseDown(with event: NSEvent) {
        onPick?()
    }
}

/// The status bar: where the active tab runs, its branch, agents by status, panes and shell.
package final class StatusBarView: Surface {
    private weak var project: ProjectStore?
    private let location = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let right = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var loop: ObservationLoop?

    /// Creates the bar for `project`.
    package init(project: ProjectStore) {
        self.project = project
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        right.alignment = .right
        [location, branch, counts, right].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let project else { return }
        let tab = project.activeTab
        let workspace = tab.map(project.workspace(of:)) ?? project.main
        let root = project.project.root.standardizedFileURL.pathComponents
        let path = workspace.path.standardizedFileURL.pathComponents
        let relative = path.starts(with: root) ? path.dropFirst(root.count) : []
        location.stringValue = "This Mac · " + ([project.project.name] + relative).joined(separator: "/")
        branch.attributedStringValue = branchText(project, workspace: workspace)
        counts.attributedStringValue = countsText(project.counts)
        let panes = tab?.orderedPanes.count ?? 0
        let paneText = panes == 0 ? "no pane" : (panes == 1 ? "1 pane" : "\(panes) panes")
        right.stringValue = paneText + "      " + PaneView.shellName(project.app?.settings.shell)
        needsLayout = true
    }

    private func branchText(_ project: ProjectStore, workspace: WorkspaceModel) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        guard project.repository.isGit else {
            return NSAttributedString(
                string: "no git",
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        }
        let text = NSMutableAttributedString(
            string: "⎇ ",
            attributes: [.font: font, .foregroundColor: Theme.Color.statusRemote.nsColor]
        )
        let name = workspace.isMain ? project.mainName : "\(workspace.folderName) → \(project.mainName)"
        text.append(
            NSAttributedString(
                string: name,
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        return text
    }

    private func countsText(_ counts: AgentCounts) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString()
        func add(_ color: RGBA, _ words: String) {
            if text.length > 0 {
                text.append(NSAttributedString(string: "      ", attributes: [.font: font]))
            }
            text.append(NSAttributedString(string: "● ", attributes: [.font: font, .foregroundColor: color.nsColor]))
            text.append(
                NSAttributedString(
                    string: words,
                    attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
        }
        if counts.working > 0 { add(Theme.Color.statusWorking, "\(counts.working) working") }
        if counts.needsYou > 0 { add(Theme.Color.statusWaiting, "\(counts.needsYou) needs you") }
        if counts.failures.count == 1, let word = counts.failures.first {
            add(Theme.Color.statusError, "1 \(word)")
        } else if counts.failures.count > 1 {
            add(Theme.Color.statusError, "\(counts.failures.count) errors")
        }
        return text
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let gap: CGFloat = 18
        var x = DesignTokens.Space.s12 + 2
        for label in [location, branch, counts] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - 4
        }
        let width = right.fittingWidth
        place(right, x: bounds.width - DesignTokens.Space.s12 - 2 - width, height: height, width: width)
    }
}
