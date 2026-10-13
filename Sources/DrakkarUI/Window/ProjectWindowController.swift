import AppKit
import DrakkarCore
import DrakkarState

/// A project window: title bar with project tabs over the selected project's view.
///
/// It is in the responder chain, so the app menu's commands (⌘T, ⌘N, ⌘W, ⌘B, ⌘1…) land here
/// and act on the selected project.
package final class ProjectWindowController: NSWindowController, NSWindowDelegate {
    package let model: WindowModel
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let root = RootView()
    private let titleBar: TitleBarView
    private var projectViews: [URL: ProjectView] = [:]
    private var presentedDialog: (ProjectDialog, DialogView)?
    private var loop: ObservationLoop?
    /// Opens a folder in a project tab of this window.
    package var onOpenFolder: (() -> Void)?

    /// Creates the window for `model`.
    package init(model: WindowModel, store: AppStore, pool: TerminalPool, hooks: WindowHooks) {
        self.model = model
        self.store = store
        self.pool = pool
        self.hooks = hooks
        titleBar = TitleBarView(window: model, store: store, hooks: hooks)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.Color.surfaceChrome.nsColor
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 760, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        root.titleBar = titleBar
        root.addSubview(titleBar)
        window.contentView = root
        if let frame = model.frame {
            window.setFrame(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: false)
        } else {
            window.center()
        }
        titleBar.onOpenFolder = { [weak self] in self?.onOpenFolder?() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The project shown in the window.
    package var project: ProjectStore? { model.selectedProject }

    private var projectView: ProjectView? {
        project.flatMap { projectViews[$0.id] }
    }

    // MARK: - Render

    private func render() {
        let projects = model.projects
        let alive = Set(projects.map(\.id))
        for (id, view) in projectViews where !alive.contains(id) {
            view.removeFromSuperview()
            projectViews[id] = nil
        }
        let selected = model.selectedProject
        for project in projects where projectViews[project.id] == nil {
            let view = ProjectView(project: project, pool: pool, hooks: hooks) { [weak self, weak project] in
                guard let project else { return }
                self?.showNewWorkspaceDialog(for: project)
            }
            root.addSubview(view, positioned: .below, relativeTo: titleBar)
            projectViews[project.id] = view
        }
        for (id, view) in projectViews { view.isHidden = id != selected?.id }
        root.projectViews = Array(projectViews.values)
        root.needsLayout = true
        window?.title = selected?.project.name ?? "Drakkar"
        updateDialog(selected)
        showNotice(selected)
        if store.windowToFocus == model.id {
            window?.makeKeyAndOrderFront(nil)
            store.focusHandled()
        }
    }

    private func updateDialog(_ project: ProjectStore?) {
        let wanted = project?.dialog
        if presentedDialog?.0 == wanted { return }
        presentedDialog?.1.close()
        presentedDialog = nil
        guard let project, let wanted, let window else { return }
        let dialog: DialogView? =
            switch wanted {
            case .close(let request): ProjectDialogs.close(request, project: project, hooks: hooks)
            case .firstCommit: ProjectDialogs.firstCommit(project: project, hooks: hooks)
            }
        guard let dialog else { return }
        dialog.show(in: window)
        presentedDialog = (wanted, dialog)
    }

    private func showNotice(_ project: ProjectStore?) {
        guard let project, let notice = project.notice, let window else { return }
        project.noticeShown()
        let view: NoticeView
        switch notice {
        case .gitInitialized(let branch):
            view = NoticeView(
                dot: .done,
                title: "Initialized git in \(project.project.name)",
                detail: "Branch \(branch) · nothing committed yet",
                actionTitle: "Commit…"
            ) { [weak self, weak project] in
                guard let self, let project else { return }
                self.commit(project, allFiles: true)
            }
        case .failure(let title, let detail):
            view = NoticeView(dot: .error, title: title, detail: detail)
        case .done(let title, let detail):
            view = NoticeView(dot: .done, title: title, detail: detail)
        }
        view.show(in: window)
    }

    private func commit(_ project: ProjectStore, allFiles: Bool) {
        if let commitHook = hooks.commit {
            commitHook(project, CommitRequest(allFiles: allFiles, message: allFiles ? "Initial commit" : nil) { _ in })
        } else if allFiles {
            Task { _ = await project.commitAllFiles(message: "Initial commit") }
        }
    }

    private func showNewWorkspaceDialog(for project: ProjectStore) {
        guard project.repository.isGit else { return }
        if case .git(hasCommits: false) = project.repository {
            Task { await project.newWorkspace(agent: .claude) }
            return
        }
        Task { [weak self] in
            let name = await project.suggestedWorkspaceName()
            let refs = await project.branchRefs()
            guard let self, let window = self.window else { return }
            NewWorkspaceDialog(project: project, suggestedName: name, refs: refs).show(in: window)
        }
    }

    // MARK: - Window delegate

    package func windowDidBecomeKey(_ notification: Notification) {
        store.keyWindowID = model.id
    }

    package func windowDidResize(_ notification: Notification) {
        rememberFrame()
        titleBar.positionTrafficLights()
    }

    package func windowDidMove(_ notification: Notification) {
        rememberFrame()
    }

    package func windowDidExitFullScreen(_ notification: Notification) {
        titleBar.positionTrafficLights()
    }

    package func windowWillClose(_ notification: Notification) {
        store.closeWindow(model)
    }

    private func rememberFrame() {
        guard let frame = window?.frame else { return }
        store.windowMoved(
            model,
            to: WindowGeometry(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        )
    }

    // MARK: - Commands from the app menu

    @objc package func newTab(_ sender: Any?) {
        guard project?.mode == .workspaces else {
            project?.show(.workspaces)
            return
        }
        projectView?.workspacesArea.tabStrip.showNewTabMenu()
    }

    @objc package func newShellTab(_ sender: Any?) {
        project?.newTab(.shell)
    }

    @objc package func newClaudeTab(_ sender: Any?) {
        project?.newTab(.claude)
    }

    @objc package func newWorkspace(_ sender: Any?) {
        guard let project else { return }
        Task { await project.newWorkspace(agent: .claude) }
    }

    @objc package func newWorkspaceWithOptions(_ sender: Any?) {
        guard let project else { return }
        showNewWorkspaceDialog(for: project)
    }

    @objc package func closePane(_ sender: Any?) {
        project?.requestCloseFocusedPane()
    }

    @objc package func reopenClosedTab(_ sender: Any?) {
        project?.reopenClosedTab()
    }

    @objc package func toggleProjectSidebar(_ sender: Any?) {
        project?.toggleSidebar()
    }

    @objc package func showWorkspaces(_ sender: Any?) {
        project?.show(.workspaces)
    }

    @objc package func showSessions(_ sender: Any?) {
        project?.show(.sessions)
    }

    @objc package func showFiles(_ sender: Any?) {
        project?.show(.files)
    }

    @objc package func toggleGitLog(_ sender: Any?) {
        project?.toggleGitLog()
    }

    @objc package func splitRight(_ sender: Any?) {
        projectView?.workspacesArea.tabStrip.showSplitMenu(.sideBySide)
    }

    @objc package func splitDown(_ sender: Any?) {
        projectView?.workspacesArea.tabStrip.showSplitMenu(.stacked)
    }

    @objc package func nextPane(_ sender: Any?) {
        projectView?.workspacesArea.moveFocus(by: 1)
    }

    @objc package func previousPane(_ sender: Any?) {
        projectView?.workspacesArea.moveFocus(by: -1)
    }

    @objc package func nextTab(_ sender: Any?) {
        selectTab(by: 1)
    }

    @objc package func previousTab(_ sender: Any?) {
        selectTab(by: -1)
    }

    @objc package func reviewChanges(_ sender: Any?) {
        guard let project, project.repository.isGit else { return }
        let workspace = project.activeTab.map(project.workspace(of:)) ?? project.main
        hooks.review?(project, workspace)
    }

    @objc package func commitChanges(_ sender: Any?) {
        guard let project, project.repository.isGit else { return }
        commit(project, allFiles: false)
    }

    @objc package func pushBranch(_ sender: Any?) {
        guard let project, project.repository.isGit else { return }
        hooks.push?(project)
    }

    @objc package func updateProject(_ sender: Any?) {
        guard let project, project.repository.isGit else { return }
        hooks.updateProject?(project)
    }

    @objc package func newBranch(_ sender: Any?) {
        guard let project, project.repository.isGit else { return }
        hooks.newBranch?(project)
    }

    @objc package func openFileQuickly(_ sender: Any?) {
        guard let project else { return }
        hooks.openFile?(project)
    }

    @objc package func findInFiles(_ sender: Any?) {
        guard let project else { return }
        hooks.findInFiles?(project)
    }

    private func selectTab(by offset: Int) {
        guard let project else { return }
        let open = project.openTabs
        guard !open.isEmpty else { return }
        let index = open.firstIndex { $0.id == project.activeTabID } ?? 0
        project.activate(open[(index + offset + open.count) % open.count])
    }

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let project else { return false }
        let git = project.repository.isGit
        switch menuItem.action {
        case #selector(newWorkspace(_:)), #selector(newWorkspaceWithOptions(_:)), #selector(toggleGitLog(_:)),
            #selector(reviewChanges(_:)), #selector(commitChanges(_:)), #selector(pushBranch(_:)),
            #selector(updateProject(_:)), #selector(newBranch(_:)):
            return git
        case #selector(toggleProjectSidebar(_:)):
            menuItem.title = project.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar"
            return true
        case #selector(toggleGitLog(_:)):
            return git
        default:
            return true
        }
    }
}

/// The window's content: title bar on top, project views below it.
private final class RootView: FlippedView {
    weak var titleBar: TitleBarView?
    var projectViews: [ProjectView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceChrome.nsColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = DesignTokens.Size.titlebar
        titleBar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        for view in projectViews {
            view.frame = NSRect(x: 0, y: height, width: bounds.width, height: bounds.height - height)
        }
        for overlay in subviews where overlay is OverlayHost {
            overlay.frame = bounds
        }
    }
}
