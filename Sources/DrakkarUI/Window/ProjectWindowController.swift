import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the project window: 1440×900 by default; below 760×420 the sidebar and a pane no
/// longer fit side by side.
private enum WindowMetrics {
    static let defaultSize = NSSize(width: 1440, height: 900)
    static let minimumSize = NSSize(width: 760, height: 420)
}

/// A project window: title bar with project tabs over the selected project's view.
///
/// It is in the responder chain, so the app menu's commands (⌘T, ⌘N, ⌘W, ⌘B, ⌘1…) land here
/// and act on the selected project.
package final class ProjectWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    package let model: WindowModel
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let root = RootView()
    private let titleBar: TitleBarView
    private var projectViews: [URL: ProjectView] = [:]
    private var presentedDialog: (ProjectDialog, DialogView)?
    /// "Run this setup?" on screen and the question it answers.
    private var presentedSetup: RunSetupSheet?
    /// "Run this setup?" of a new workspace of several repositories, with the question it answers.
    private var presentedGroupSetup: (approval: GroupSetupApproval, dialog: DialogView)?
    private lazy var agentNotices = AgentNoticeStack(window: window, store: store)
    private lazy var flowNotices = FlowNoticeStack(window: window, flows: store.flows, hooks: hooks)
    private lazy var hookNotice = HookNoticeStack(window: window, store: store)
    private lazy var workspaceNotices = WorkspaceSetupNoticeStack(window: window, store: store) { [weak self] project in
        guard let self else { return }
        // The coordinator also brings the project forward in its window.
        if let open = hooks.openWorkspaceSettings { open(project) } else { showWorkspaceSettings(for: project) }
    }
    private lazy var teardownNotices = TeardownNoticeStack(window: window, store: store)
    private var loop: ObservationLoop?
    /// Set once `beforeClose` agreed, so the close it starts goes through.
    private var closeConfirmed = false
    /// Opens a folder in a project tab of this window.
    package var onOpenFolder: (() -> Void)?

    /// Creates the window for `model`.
    ///
    /// - Parameters:
    ///   - model: The window's projects.
    ///   - store: The app state.
    ///   - pool: Terminals of the panes.
    ///   - hooks: Actions other parts of the app provide.
    ///   - projectList: The Welcome list, for the project picker under "+".
    package init(
        model: WindowModel,
        store: AppStore,
        pool: TerminalPool,
        hooks: WindowHooks,
        projectList: WelcomeStore? = nil
    ) {
        self.model = model
        self.store = store
        self.pool = pool
        self.hooks = hooks
        titleBar = TitleBarView(window: model, store: store, hooks: hooks, projectList: projectList)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WindowMetrics.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.Color.surfaceChrome.nsColor
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = WindowMetrics.minimumSize
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        root.titleBar = titleBar
        root.addSubview(titleBar)
        window.contentView = root
        OverlayHost.of(window)?.dialogSizes = store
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
            let view = ProjectView(project: project, pool: pool, hooks: hooks) { [weak self, weak project] request in
                guard let project else { return }
                self?.showNewWorkspaceDialog(for: project, filledWith: request)
            }
            root.addSubview(view, positioned: .below, relativeTo: titleBar)
            projectViews[project.id] = view
        }
        for (id, view) in projectViews { view.isHidden = id != selected?.id }
        root.projectViews = Array(projectViews.values)
        root.needsLayout = true
        window?.title = selected?.project.name ?? "Drakkar"
        updateDialog(selected)
        updateSetupApproval(selected)
        showNotice(selected)
        showAgentFilesCarry(selected)
        agentNotices.update(store.notices(in: model))
        flowNotices.update(store.flows.notices(in: model))
        hookNotice.update(store.hookNotice(in: model))
        workspaceNotices.update(store.workspaceNotices(in: model))
        teardownNotices.update(store.teardownNotices(in: model))
        if store.windowToFocus == model.id {
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            hooks.activateApp()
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
            case .closePane(let request): ProjectDialogs.closePane(request, project: project, hooks: hooks)
            case .closeTabs(let request): ProjectDialogs.closeTabs(request, project: project, hooks: hooks)
            case .firstCommit: ProjectDialogs.firstCommit(project: project, hooks: hooks)
            case .setUpWorkspaces(let question):
                ProjectDialogs.setUpWorkspaces(question, project: project) { [weak self, weak project] onDone in
                    guard let self, let project else { return }
                    self.showWorkspaceSettings(for: project, onDone: onDone)
                }
            }
        guard let dialog else {
            // None of its tabs is left to draw: answering Cancel clears it, so ⌘W does not wait on
            // it, and asks the busy-agent question that follows it.
            if case .closeTabs = wanted { project.answerCloseTabs(close: false) }
            return
        }
        dialog.show(in: window)
        presentedDialog = (wanted, dialog)
    }

    private func updateSetupApproval(_ project: ProjectStore?) {
        let wanted = project?.setupApproval
        // One question at a time: a workspace's of this project first, then one of its folder's workspaces.
        updateGroupSetupApproval(wanted == nil ? project : nil)
        // The same question by its commands: a workspace joining it updates the sheet instead of
        // closing and opening it again.
        if let presentedSetup, let wanted, presentedSetup.approval.hash == wanted.hash {
            presentedSetup.update(wanted)
            return
        }
        presentedSetup?.dialog.close()
        presentedSetup = nil
        guard let project, let wanted, let window else { return }
        let sheet = RunSetupDialog.make(wanted, project: project)
        sheet.dialog.show(in: window)
        presentedSetup = sheet
    }

    private func updateGroupSetupApproval(_ project: ProjectStore?) {
        let wanted = project?.groupSetupApproval
        if presentedGroupSetup?.approval == wanted { return }
        presentedGroupSetup?.dialog.close()
        presentedGroupSetup = nil
        guard let project, let wanted, let window else { return }
        let dialog = RunSetupDialog.make(group: wanted, project: project)
        dialog.show(in: window)
        presentedGroupSetup = (wanted, dialog)
    }

    /// Shows the Workspace settings of `project` over this window.
    ///
    /// - Parameters:
    ///   - project: The project whose settings it shows: this window's, or a repository of its folder of
    ///     several, picked in the folder's list.
    ///   - onDone: Runs once Done closed the sheet, such as making a workspace held back until the
    ///     project was set up; Cancel and Esc do not run it.
    ///   - opensList: Opens the project list of a folder of several repositories, as the window harness
    ///     shows it.
    package func showWorkspaceSettings(
        for project: ProjectStore,
        onDone: (() -> Void)? = nil,
        opensList: Bool = false
    ) {
        guard let window else { return }
        let sheet = WorkspaceSettingsSheet(
            project: project,
            askAgent: { project in SetupAssistant.ask(in: project) },
            onDone: onDone
        )
        sheet.show(in: window)
        if opensList { sheet.openProjectList() }
    }

    private func showNotice(_ project: ProjectStore?) {
        guard let project, let notice = project.notice, let window else { return }
        project.noticeShown()
        let titled = { [model] (title: String) in Self.noticeTitle(title, of: project, in: model) }
        let view: NoticeView
        var lifetime = Metrics.noticeLifetime
        switch notice {
        case .gitInitialized(let branch):
            view = NoticeView(
                dot: .done,
                title: "Initialized git in \(project.project.name)",
                detail: "Branch \(branch) · nothing committed yet",
                actionTitle: hooks.commit == nil ? nil : "Commit…"
            ) { [weak self, weak project] in
                guard let self, let project else { return }
                self.commit(project, allFiles: true)
            }
        case .failure(let title, let detail):
            view = NoticeView(dot: .error, title: titled(title), detail: detail)
        case .done(let title, let detail):
            view = NoticeView(dot: .done, title: titled(title), detail: detail)
        case .removedMerged(let title, let undo):
            view = Self.undoNotice(title: titled(title), detail: nil, undo: undo, project: project)
            lifetime = ReviewMetrics.undoNoticeLifetime
        case .removedCopies(let title, let detail, let undo):
            view = Self.undoNotice(title: titled(title), detail: detail, undo: undo, project: project)
            lifetime = ReviewMetrics.undoNoticeLifetime
        }
        Self.showsProjectOnClick(view, project: project, store: store)
        view.show(in: window, lifetime: lifetime)
    }

    /// The title of a notice of `project`: led by the project's name while `window` holds other projects
    /// too, whose tab may be in front by the time the notice is read.
    static func noticeTitle(_ title: String, of project: ProjectStore, in window: WindowModel) -> String {
        window.projects.count > 1 ? "\(project.project.name) · \(title)" : title
    }

    /// Makes a click on `view` show `project` in its window again, once another project is in front.
    static func showsProjectOnClick(_ view: NoticeView, project: ProjectStore, store: AppStore) {
        view.onClick = { [weak store, weak project] in
            guard let store, let project, store.window(of: project)?.selectedProject !== project else { return }
            store.select(project)
        }
    }

    /// Shows what a carry of a copy's agent files did: `Synced files updated: N` with the way and the
    /// files; a file not carried makes the dot yellow, a red line names
    /// it and Show in Review opens the copy's Review on it.
    private func showAgentFilesCarry(_ project: ProjectStore?) {
        guard let project, let shown = project.agentFilesCarry, let window else { return }
        project.agentFilesCarryShown()
        // The notices are a workspace's: an agent's copy carries its files with its merge, unannounced.
        guard shown.isWorkspace else { return }
        let conflicts = shown.carry.conflicts
        let reviewFile = hooks.reviewFile
        let review = conflicts.first.map { conflict in
            NoticeLink("Show in Review") { [weak project] in
                guard let project, let copy = project.workspace(at: shown.copy) else { return }
                reviewFile?(project, copy, conflict.path)
            }
        }
        let alert = conflicts.map { AgentFileWording.notCarriedLine($0, base: shown.baseName) }
        let view = NoticeView(
            mark: .dot(conflicts.isEmpty ? .done : .waiting),
            title: "Synced files updated: \(shown.carry.carried.count)",
            detail: AgentFileWording.carried(shown),
            links: review.map { [$0] } ?? [],
            alert: alert.isEmpty ? nil : alert.joined(separator: "\n")
        )
        view.pausesOnHover = !conflicts.isEmpty
        view.show(in: window)
    }

    /// A notice of worktrees Drakkar moved to the trash, with Undo; it is shown for as long as Undo
    /// lasts, as a Delete's notice.
    private static func undoNotice(
        title: String,
        detail: String?,
        undo: DeleteUndo,
        project: ProjectStore
    ) -> NoticeView {
        let undoLink = NoticeLink("Undo") { [weak project] in
            Task { await project?.undoMergedRemoval(undo) }
        }
        let view = NoticeView(dot: .done, title: title, detail: detail, links: [undoLink])
        view.pausesOnHover = true
        return view
    }

    /// Opens Commit: a first commit in the main checkout, else in the copy of the current context.
    private func commit(_ project: ProjectStore, allFiles: Bool) {
        let copy = allFiles ? project.main : hooks.currentCopy(of: project)
        hooks.commit?(
            project,
            CommitRequest(copy: copy, allFiles: allFiles, message: allFiles ? "Initial commit" : nil) { _ in }
        )
    }

    private func showNewWorkspaceDialog(for project: ProjectStore, filledWith request: NewWorkspaceRequest? = nil) {
        if project.repository.isMultiRepo {
            showNewGroupWorkspaceDialog(for: project, filledWith: request)
            return
        }
        guard case .git = project.repository else { return }
        if case .git(hasCommits: false) = project.repository {
            Task { await project.newWorkspace(agent: .defaultAgent) }
            return
        }
        Task { [weak self] in
            let name = await project.suggestedWorkspaceName()
            let refs = await project.branchRefs()
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard let self, let window = self.window, self.model.selectedProject === project else { return }
            let dialog = NewWorkspaceDialog(project: project, suggestedName: name, refs: refs, filledWith: request)
            dialog.onOpenWorkspaceSettings = { [weak self, weak project] in
                guard let self, let project else { return }
                self.showWorkspaceSettings(for: project)
            }
            dialog.onEditBranchTypes = { [weak self] in self?.hooks.openSettings?("git") }
            dialog.onAskAgent = { [weak project] in
                guard let project else { return }
                SetupAssistant.ask(in: project)
            }
            dialog.show(in: window)
        }
    }

    /// The New workspace form of a folder of several repositories: its projects to check, each with a base.
    private func showNewGroupWorkspaceDialog(for project: ProjectStore, filledWith request: NewWorkspaceRequest?) {
        Task { [weak self] in
            guard var form = await project.groupWorkspaceForm() else { return }
            if let request { form.fill(from: request) }
            let name = await project.suggestedGroupWorkspaceName(
                for: NewWorkspaceRequest(projects: form.requestProjects)
            )
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard let self, let window = self.window, self.model.selectedProject === project else { return }
            let dialog = NewGroupWorkspaceDialog(project: project, form: form, suggestedName: name, filledWith: request)
            dialog.onOpenWorkspaceSettings = { [weak self, weak project] folder in
                guard let self, let member = project?.rootRepositories.first(where: { $0.project.path == folder })
                else { return }
                self.showWorkspaceSettings(for: member.store)
            }
            dialog.onEditBranchTypes = { [weak self] in self?.hooks.openSettings?("git") }
            dialog.show(in: window)
        }
    }

    // MARK: - Window delegate

    package func windowDidBecomeKey(_ notification: Notification) {
        store.keyWindowID = model.id
        store.fetchOnActivation(of: model)
    }

    // Settings in front or the window in the Dock: the user no longer looks at its tabs.
    package func windowDidResignKey(_ notification: Notification) {
        forgetKey()
    }

    package func windowDidMiniaturize(_ notification: Notification) {
        forgetKey()
    }

    private func forgetKey() {
        if store.keyWindowID == model.id { store.keyWindowID = nil }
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

    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let beforeClose = hooks.beforeClose, !closeConfirmed else { return true }
        let projects = model.projects
        Task { [weak self] in
            // One answer for the whole window: a Cancel keeps every project of it open.
            guard await beforeClose(projects) else { return }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let window = self.window, window.isVisible else { return }
            self.closeConfirmed = true
            window.performClose(nil)
        }
        return false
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

    /// Opens the "+" menu of the tab strip (⌘T).
    @objc package func newTab(_ sender: Any?) {
        guard project?.mode == .workspaces else {
            project?.show(.workspaces)
            return
        }
        projectView?.workspacesArea.tabStrip.showNewTabMenu()
    }

    /// Opens the project picker under "+" in the title bar.
    @objc package func openProjectPicker(_ sender: Any?) {
        titleBar.showProjectPicker()
    }

    /// Opens a shell tab in the main checkout.
    @objc package func newShellTab(_ sender: Any?) {
        project?.newTab(.shell)
    }

    /// Opens a tab of the default agent in the main checkout.
    @objc package func newAgentTab(_ sender: Any?) {
        project?.newTab(.defaultAgent)
    }

    /// Creates a workspace with the default agent (⌘N); in a folder of several repositories, opens the form to check
    /// its projects.
    @objc package func newWorkspace(_ sender: Any?) {
        guard let project else { return }
        guard !project.repository.isMultiRepo else {
            showNewWorkspaceDialog(for: project)
            return
        }
        Task { await project.newWorkspace(agent: .defaultAgent) }
    }

    /// Opens the New workspace form (⇧⌘N).
    @objc package func newWorkspaceWithOptions(_ sender: Any?) {
        guard let project else { return }
        showNewWorkspaceDialog(for: project)
    }

    /// Opens the New workspace form with the fields of `request`, as Try again… on a rolled back card does.
    package func newWorkspace(filledWith request: NewWorkspaceRequest) {
        guard let project else { return }
        showNewWorkspaceDialog(for: project, filledWith: request)
    }

    /// Closes the focused pane, or its tab when it is the last (⌘W).
    @objc package func closePane(_ sender: Any?) {
        guard let project, project.mode == .workspaces else { return }
        project.requestCloseFocusedPane(pool.foregroundOfFocusedPane(in: project))
    }

    /// Opens the last closed tab again (⇧⌘T).
    @objc package func reopenClosedTab(_ sender: Any?) {
        project?.reopenClosedTab()
    }

    /// Shows or hides the side panel (⌘B); Sessions and Backlog have none.
    @objc package func toggleProjectSidebar(_ sender: Any?) {
        project?.toggleSidebar()
    }

    /// Switches to the Workspaces mode (⌘1); in it, shows or hides its panel.
    @objc package func showWorkspaces(_ sender: Any?) {
        project?.pick(.workspaces)
    }

    /// Switches to the Sessions mode (⌘2); in it, shows or hides its panel.
    @objc package func showSessions(_ sender: Any?) {
        project?.pick(.sessions)
    }

    /// Switches to the Files mode (⌘5); in it, shows or hides its panel.
    @objc package func showFiles(_ sender: Any?) {
        project?.pick(.files)
    }

    /// Switches to the Backlog mode (⌘3); in it, shows or hides its panel.
    @objc package func showBacklog(_ sender: Any?) {
        project?.pick(.backlog)
    }

    /// Opens Add to Backlog over the window, in any mode (⇧⌘B).
    @objc package func addToBacklog(_ sender: Any?) {
        guard let project, let window else { return }
        let screen = (hooks.backlog as? BacklogMode)?.screen(of: project.owner ?? project)
        BacklogAddDialog.show(for: project, in: window, screen: screen)
    }

    /// Switches to the Review mode (⌘4) on the current copy: the active tab's in Workspaces, the shown one in Files.
    ///
    /// In the Review mode it shows or hides the panel: the review stays on its copy, file and line.
    @objc package func showReview(_ sender: Any?) {
        guard let project, project.repository.hasRepositories else { return }
        if project.mode == .review {
            project.pick(.review)
        } else {
            hooks.review?(project, hooks.currentCopy(of: project))
        }
    }

    /// Shows or hides the Git log (⌘9).
    @objc package func toggleGitLog(_ sender: Any?) {
        project?.toggleGitLog()
    }

    /// Opens the Split right menu (⌘D).
    @objc package func splitRight(_ sender: Any?) {
        projectView?.workspacesArea.tabStrip.showSplitMenu(.sideBySide)
    }

    /// Opens the Split down menu (⇧⌘D).
    @objc package func splitDown(_ sender: Any?) {
        projectView?.workspacesArea.tabStrip.showSplitMenu(.stacked)
    }

    /// Moves the focused pane into a new tab right after its own (⌃⌘T).
    @objc package func movePaneToNewTab(_ sender: Any?) {
        guard let project, project.mode == .workspaces, let tab = project.activeTab, let pane = tab.focusedPane else {
            return
        }
        project.move(pane, to: .newTabAfter(tab.id))
    }

    /// Opens the Move to tab list under the focused pane's header (⇧⌃⌘T).
    @objc package func movePaneToTab(_ sender: Any?) {
        guard let project, project.mode == .workspaces, let pane = project.activeTab?.focusedPane else { return }
        projectView?.workspacesArea.showMoveList(for: pane)
    }

    /// Focuses the next pane (⌘]).
    @objc package func nextPane(_ sender: Any?) {
        projectView?.workspacesArea.moveFocus(by: 1)
    }

    /// Focuses the previous pane (⌘[).
    @objc package func previousPane(_ sender: Any?) {
        projectView?.workspacesArea.moveFocus(by: -1)
    }

    /// Focuses the pane to the left (⇧⌘←).
    @objc package func focusPaneLeft(_ sender: Any?) {
        projectView?.workspacesArea.focusNeighbour(on: .left)
    }

    /// Focuses the pane to the right (⇧⌘→).
    @objc package func focusPaneRight(_ sender: Any?) {
        projectView?.workspacesArea.focusNeighbour(on: .right)
    }

    /// Focuses the pane above (⇧⌘↑).
    @objc package func focusPaneUp(_ sender: Any?) {
        projectView?.workspacesArea.focusNeighbour(on: .up)
    }

    /// Focuses the pane below (⇧⌘↓).
    @objc package func focusPaneDown(_ sender: Any?) {
        projectView?.workspacesArea.focusNeighbour(on: .down)
    }

    /// Swaps the focused pane with its neighbour on the left (⌃⇧⌘←).
    @objc package func swapPaneLeft(_ sender: Any?) {
        projectView?.workspacesArea.swapNeighbour(on: .left)
    }

    /// Swaps the focused pane with its neighbour on the right (⌃⇧⌘→).
    @objc package func swapPaneRight(_ sender: Any?) {
        projectView?.workspacesArea.swapNeighbour(on: .right)
    }

    /// Swaps the focused pane with its neighbour above (⌃⇧⌘↑).
    @objc package func swapPaneUp(_ sender: Any?) {
        projectView?.workspacesArea.swapNeighbour(on: .up)
    }

    /// Swaps the focused pane with its neighbour below (⌃⇧⌘↓).
    @objc package func swapPaneDown(_ sender: Any?) {
        projectView?.workspacesArea.swapNeighbour(on: .down)
    }

    /// Shows the next tab (⇧⌘]).
    @objc package func nextTab(_ sender: Any?) {
        selectTab(by: 1)
    }

    /// Shows the previous tab (⇧⌘[).
    @objc package func previousTab(_ sender: Any?) {
        selectTab(by: -1)
    }

    /// Opens Commit for the copy of the current context (⌘K); in a folder of several repositories, one commit
    /// across its projects.
    @objc package func commitChanges(_ sender: Any?) {
        guard let project, project.repository.hasRepositories else { return }
        commit(project, allFiles: false)
    }

    /// Opens Push (⇧⌘K); in a folder of several repositories, Push of each project in turn.
    @objc package func pushBranch(_ sender: Any?) {
        guard let project else { return }
        if project.repository.isMultiRepo {
            hooks.pushAllProjects?(project)
        } else if project.repository.isGit {
            hooks.push?(project)
        }
    }

    /// Runs Update project (⌥⌘T); in a folder of several repositories, Update all projects.
    @objc package func updateProject(_ sender: Any?) {
        guard let project else { return }
        if project.repository.isMultiRepo {
            hooks.updateAllProjects?(project)
        } else if project.repository.isGit {
            hooks.updateProject?(project)
        }
    }

    /// Opens New branch (⌥⌘N); in a folder of several repositories, New branch in all projects.
    @objc package func newBranch(_ sender: Any?) {
        guard let project else { return }
        if project.repository.isMultiRepo {
            hooks.newBranchInAllProjects?(project)
        } else if project.repository.isGit {
            hooks.newBranch?(project)
        }
    }

    /// Opens a file by name or path (⇧⌘O).
    @objc package func openFileQuickly(_ sender: Any?) {
        guard let project else { return }
        hooks.openFile?(project)
    }

    /// Searches all files (⇧⌘F).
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
        if let enabled = gitAction(menuItem.action, isEnabledIn: project.repository) { return enabled }
        switch menuItem.action {
        case #selector(closePane(_:)):
            // Files closes its own tabs with ⌘W; a hidden terminal pane must not close instead.
            return project.mode == .workspaces
        case #selector(movePaneToNewTab(_:)):
            guard project.mode == .workspaces, let pane = project.activeTab?.focusedPane else { return false }
            return project.canMoveToNewTab(pane)
        case #selector(movePaneToTab(_:)):
            guard project.mode == .workspaces, let pane = project.activeTab?.focusedPane else { return false }
            return !project.moveTargets(for: pane).isEmpty
        case #selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)),
            #selector(focusPaneUp(_:)), #selector(focusPaneDown(_:)),
            #selector(swapPaneLeft(_:)), #selector(swapPaneRight(_:)),
            #selector(swapPaneUp(_:)), #selector(swapPaneDown(_:)):
            // Disabled elsewhere, so ⇧⌘←/→ stay text selection in the editor and fields.
            return project.mode == .workspaces && projectView?.workspacesArea.hasTerminalFocus == true
        case #selector(toggleProjectSidebar(_:)):
            let hasPanel = project.mode.hasPanel
            menuItem.title = hasPanel && project.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar"
            return hasPanel
        default:
            return true
        }
    }

    /// Whether a git item of the menu is on for a project in `repository`; `nil` for other items.
    private func gitAction(_ action: Selector?, isEnabledIn repository: RepositoryState) -> Bool? {
        switch action {
        case #selector(newWorkspace(_:)), #selector(newWorkspaceWithOptions(_:)),
            #selector(toggleGitLog(_:)), #selector(showReview(_:)), #selector(commitChanges(_:)),
            #selector(pushBranch(_:)), #selector(updateProject(_:)), #selector(newBranch(_:)):
            // A folder of several runs them in each of its repositories.
            return repository.hasRepositories
        default:
            return nil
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
