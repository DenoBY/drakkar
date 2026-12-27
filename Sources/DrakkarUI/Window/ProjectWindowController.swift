import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the project window: 1440×900 by default; below 860×420 the sidebar and a pane no
/// longer fit side by side.
private enum WindowMetrics {
    static let defaultSize = NSSize(width: 1440, height: 900)
    static let minimumSize = NSSize(width: 860, height: 420)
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
    /// The view of every store of the window's projects, their servers' places included.
    private var projectViews: [ObjectIdentifier: ProjectView] = [:]
    /// Which `⑂ agent worktrees` rows of the sidebars are open: one for the views of every place.
    private let copyGroups = CopyGroupStates()
    private var shownProjectID: ObjectIdentifier?
    private var presentedDialog: (ProjectDialog, DialogView)?
    /// "Run this setup?" on screen and the question it answers.
    private var presentedSetup: RunSetupSheet?
    /// The last Workspace settings card asked for: a second click before it appears opens no second one.
    private weak var workspaceSettingsSheet: WorkspaceSettingsSheet?
    /// "Run this setup?" of a new workspace of several repositories, with the question it answers.
    private var presentedGroupSetup: (approval: GroupSetupApproval, dialog: DialogView)?
    /// The notices of the window's stack.
    private var notices: NoticeStack?
    private var loop: ObservationLoop?
    /// Set once Workspace settings and `beforeClose` agreed, so the close it starts goes through.
    private var closeConfirmed = false
    /// Set while a close asks Workspace settings and `beforeClose`: another click on the close button waits for it.
    private var isAskingToClose = false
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
        OverlayHost.of(window)?.dialogSizes = store.panels
        if let frame = model.frame {
            window.setFrame(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: false)
        } else {
            window.center()
        }
        titleBar.onOpenFolder = { [weak self] in self?.onOpenFolder?() }
        let presenter = NoticePresenter(store: store, hooks: hooks, window: window)
        presenter.openWorkspaceSettings = { [weak self] project in
            guard let self else { return }
            // The coordinator also brings the project forward in its window.
            if let windows = self.hooks.windows {
                windows.perform(.openWorkspaceSettings(project))
            } else {
                self.showWorkspaceSettings(for: project)
            }
        }
        presenter.chooseSharedVersion = { [weak self] project, line in
            guard let self else { return }
            if let windows = self.hooks.windows {
                windows.perform(.chooseSharedVersion(project, line: line))
            } else {
                self.showWorkspaceSettings(for: project, choosing: line)
            }
        }
        notices = NoticeStack(store: store, window: window, place: .project(model.id), presenter: presenter)
        notices?.source = { [weak model] in model?.selectedProject?.noticeSource ?? .app }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The project shown in the window: the store of its tab, or of the server's place the tab shows.
    package var project: ProjectStore? { model.selectedProject?.shownStore }

    /// The controller of the window that holds the tab `project` shows in (``WindowModel/holding(_:among:)``).
    ///
    /// - Parameters:
    ///   - project: Any store: a tab's, a server's place's, or a hidden repository of a folder of several.
    ///   - controllers: The windows to look in; `nil` looks in all of the app's.
    /// - Returns: The controller, or `nil` when none of the windows holds the tab.
    package static func holding(
        _ project: ProjectStore,
        among controllers: [ProjectWindowController]? = nil
    ) -> ProjectWindowController? {
        let controllers = controllers ?? NSApp.windows.compactMap { $0.windowController as? ProjectWindowController }
        let window = WindowModel.holding(project, among: controllers.map(\.model))
        return controllers.first { $0.model === window }
    }

    /// Closes the tab of `project` in this window, asking first when its agents work unless `asking` is false; `then`
    /// runs once it is closed.
    package func close(_ project: ProjectStore, asking: Bool = true, then: (() -> Void)? = nil) {
        ProjectClosing.close(project, store: store, hooks: hooks, in: window, asking: asking, then: then)
    }

    /// Returns the command lines of the programs running in front of the shells in the tabs of `project`.
    ///
    /// Such as `npm run dev`; a program whose command line is unknown is left out.
    package func runningPrograms(of project: ProjectStore) -> [String] {
        let tabs = project.tabs
        let foregrounds = pool.foregrounds.known(in: tabs)
        return tabs.compactMap { project.tabState.runningPrograms(in: $0, foregrounds: foregrounds) }.flatMap(\.names)
    }

    /// Puts `project` in front in this window: its tab selected, showing its place; a hidden repository of a folder of
    /// several shows the folder.
    package func bringToFront(_ project: ProjectStore) {
        let shown = project.owner ?? project
        let tab = shown.tabStore
        store.appWindows.select(tab)
        tab.showPlace(shown)
    }

    private var projectView: ProjectView? {
        project.flatMap { projectViews[ObjectIdentifier($0)] }
    }

    // MARK: - Render

    private func render() {
        let stores = model.projects.flatMap(\.placeGroup)
        let alive = Set(stores.map(ObjectIdentifier.init))
        for (id, view) in projectViews where !alive.contains(id) {
            view.removeFromSuperview()
            projectViews[id] = nil
        }
        let tab = model.selectedProject
        let selected = tab?.shownStore
        for project in stores where projectViews[ObjectIdentifier(project)] == nil {
            let newWorkspace: (NewWorkspaceRequest?) -> Void = { [weak self, weak project] request in
                guard let project else { return }
                self?.showNewWorkspaceDialog(for: project, filledWith: request)
            }
            let view = ProjectView(
                project: project,
                app: store,
                pool: pool,
                hooks: hooks,
                copyGroups: copyGroups,
                onNewWorkspaceWithOptions: newWorkspace
            )
            root.addSubview(view, positioned: .below, relativeTo: titleBar)
            projectViews[ObjectIdentifier(project)] = view
        }
        let shownID = selected.map(ObjectIdentifier.init)
        for (id, view) in projectViews { view.isHidden = id != shownID }
        root.projectViews = Array(projectViews.values)
        root.needsLayout = true
        window?.title = tab?.project.name ?? "Drakkar"
        // Before the dialogs: a dialog of the project shown takes the keyboard from the terminal.
        if shownProjectID != shownID {
            shownProjectID = shownID
            projectView?.takeKeyboard()
        }
        updateDialog(selected)
        updateSetupApproval(selected)
        if store.appWindows.historyToOpen == model.id {
            // A click on a macOS banner of a notice asked for the window's history.
            store.appWindows.historyRequestHandled()
            bringForward()
            titleBar.showNotifications()
        }
        if store.appWindows.windowToFocus == model.id {
            bringForward()
            store.appWindows.focusHandled()
        }
    }

    private func bringForward() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        hooks.activateApp()
        window?.makeKeyAndOrderFront(nil)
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
            if case .closeTabs = wanted { project.tabState.answerCloseTabs(close: false) }
            return
        }
        dialog.show(in: window)
        presentedDialog = (wanted, dialog)
    }

    private func updateSetupApproval(_ project: ProjectStore?) {
        let wanted = project?.setups.approval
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
        let wanted = project?.setups.groupApproval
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
    ///   - machines: The machines the card offers in place of the project's places, as the window harness shows
    ///     them.
    ///   - opensMachineList: Opens the machine list, as the window harness shows it.
    ///   - line: The shared line (`docs/`) whose question of which version every machine keeps shows over the card;
    ///     a card of the project already open asks it.
    package func showWorkspaceSettings(
        for project: ProjectStore,
        onDone: (() -> Void)? = nil,
        opensList: Bool = false,
        machines: [WorkspaceSettingsMachine]? = nil,
        opensMachineList: Bool = false,
        choosing line: String? = nil
    ) {
        if let line, let open = workspaceSettingsSheet, open.shows(project) {
            open.choose(line)
            return
        }
        guard let window, workspaceSettingsSheet?.isAboutToAppear != true else { return }
        let marks = hooks.machines
        let sheet = WorkspaceSettingsSheet(
            project: project,
            machines: machines ?? workspaceSettingsMachines(of: project),
            isReachable: { [weak marks] name in marks?.machines.machine(named: name)?.health.isReachable ?? true },
            askAgent: { project in SetupAssistant.ask(in: project) },
            onDone: onDone
        )
        workspaceSettingsSheet = sheet
        if let line { sheet.choose(line) }
        sheet.show(in: window)
        if opensList { sheet.openProjectList() }
        if opensMachineList { sheet.openMachineList() }
    }

    /// The machines `project` lives on, this Mac first, each with the store of its place: of the folder for a
    /// repository of a folder of several.
    private func workspaceSettingsMachines(of project: ProjectStore) -> [WorkspaceSettingsMachine] {
        let thisMac = hooks.machines?.machines.thisMac.name ?? "This Mac"
        return (project.owner ?? project).placeGroup.compactMap { place in
            guard place.isServerPlace else {
                return WorkspaceSettingsMachine(name: thisMac, isThisMac: true, store: place)
            }
            return store.machines.serverName(of: place.place.hostId).map { name in
                WorkspaceSettingsMachine(name: name, isThisMac: false, store: place)
            }
        }
    }

    /// Opens Commit: a first commit in the main checkout, else in the copy of the current context.
    private func commit(_ project: ProjectStore, allFiles: Bool) {
        let copy = allFiles ? project.main : hooks.currentCopy(of: project)
        hooks.perform(
            .commit(
                project,
                CommitRequest(copy: copy, allFiles: allFiles, message: allFiles ? "Initial commit" : nil) { _ in }
            )
        )
    }

    private func showNewWorkspaceDialog(for project: ProjectStore, filledWith request: NewWorkspaceRequest? = nil) {
        if project.repository.isMultiRepo {
            showNewGroupWorkspaceDialog(for: project, filledWith: request)
            return
        }
        guard case .git = project.repository else { return }
        if case .git(hasCommits: false) = project.repository {
            Task { await project.creations.newWorkspace(agent: project.mainAgent) }
            return
        }
        // `project` is held for the work, while the dialog's actions hold it weakly.
        Task { [weak self, project] in
            let name = await project.creations.suggestedWorkspaceName()
            let refs = await project.gitState.branchRefs()
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard let self, let window = self.window, self.project === project else { return }
            let dialog = NewWorkspaceDialog(
                project: project,
                suggestedName: name,
                refs: refs,
                filledWith: request,
                machines: self.hooks.places?.newWorkspaceMachines(for: project)
            )
            dialog.onOpenWorkspaceSettings = { [weak self, weak project] in
                guard let self, let project else { return }
                self.showWorkspaceSettings(for: project)
            }
            dialog.onEditBranchTypes = { [weak self] in self?.hooks.perform(.openSettings(page: "git")) }
            dialog.onAskAgent = { [weak project] in
                guard let project else { return }
                SetupAssistant.ask(in: project)
            }
            dialog.show(in: window)
        }
    }

    /// The New workspace form of a folder of several repositories: its projects to check, each with a base.
    private func showNewGroupWorkspaceDialog(for project: ProjectStore, filledWith request: NewWorkspaceRequest?) {
        // `project` is held for the work, while the dialog's actions hold it weakly.
        Task { [weak self, project] in
            guard var form = await project.groupWorkspaceForm() else { return }
            if let request { form.fill(from: request) }
            let name = await project.creations.suggestedGroupWorkspaceName(
                for: NewWorkspaceRequest(agent: project.mainAgent, projects: form.requestProjects)
            )
            // Re-check after await: the project may have closed or another one been selected meanwhile.
            guard let self, let window = self.window, self.project === project else { return }
            let dialog = NewGroupWorkspaceDialog(project: project, form: form, suggestedName: name, filledWith: request)
            dialog.onOpenWorkspaceSettings = { [weak self, weak project] folder in
                guard let self, let member = project?.rootRepositories.first(where: { $0.project.path == folder })
                else { return }
                self.showWorkspaceSettings(for: member.store)
            }
            dialog.onEditBranchTypes = { [weak self] in self?.hooks.perform(.openSettings(page: "git")) }
            dialog.show(in: window)
        }
    }

    // MARK: - Window delegate

    package func windowDidBecomeKey(_ notification: Notification) {
        store.appWindows.keyWindowID = model.id
        store.appSettings.fetchOnActivation(of: model)
    }

    // Settings in front or the window in the Dock: the user no longer looks at its tabs.
    package func windowDidResignKey(_ notification: Notification) {
        forgetKey()
    }

    package func windowDidMiniaturize(_ notification: Notification) {
        forgetKey()
    }

    private func forgetKey() {
        if store.appWindows.keyWindowID == model.id { store.appWindows.keyWindowID = nil }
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
        let settings = workspaceSettingsSheet
        let files = hooks.files
        let working = model.projects.flatMap(store.busyPlaces(in:))
        guard !closeConfirmed, settings != nil || files != nil || !working.isEmpty else { return true }
        guard !isAskingToClose else { return false }
        isAskingToClose = true
        let projects = model.projects
        Task { [weak self] in
            defer { self?.isAskingToClose = false }
            guard await ProjectClosing.mayCloseWindow(sender, stopping: working) else { return }
            // Edits in Workspace settings first: Keep editing keeps the window and the card.
            if let settings, !(await settings.mayCloseWindow()) { return }
            // One answer for the whole window: a Cancel keeps every project of it open.
            if let files, !(await files.beforeClose(projects)) { return }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let window = self.window, window.isVisible else { return }
            self.closeConfirmed = true
            window.performClose(nil)
        }
        return false
    }

    /// The question a quit asks of the window's Workspace settings card with edits: "Discard changes?" with the
    /// window in front, true for Discard; `nil` while no card has edits.
    var quitQuestion: (() async -> Bool)? {
        guard let settings = workspaceSettingsSheet, settings.hasEdits else { return nil }
        return { [weak self, weak settings] in
            guard let settings else { return true }
            self?.window?.makeKeyAndOrderFront(nil)
            return await settings.mayCloseWindow()
        }
    }

    package func windowWillClose(_ notification: Notification) {
        store.appWindows.closeWindow(model)
    }

    private func rememberFrame() {
        guard let frame = window?.frame else { return }
        store.appWindows.windowMoved(
            model,
            to: WindowGeometry(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        )
    }

    // MARK: - Commands from the app menu

    /// Opens the "+" menu of the tab strip (⌘T).
    @objc package func newTab(_ sender: Any?) {
        guard project?.viewState.mode == .workspaces else {
            project?.viewState.show(.workspaces)
            return
        }
        projectView?.workspacesArea.tabStrip.showNewTabMenu()
    }

    /// Opens the project picker under "+" in the title bar.
    @objc package func openProjectPicker(_ sender: Any?) {
        titleBar.showProjectPicker()
    }

    /// Opens the history of notices under the bell in the title bar.
    @objc package func showNotifications(_ sender: Any?) {
        titleBar.showNotifications()
    }

    @objc package func newShellTab(_ sender: Any?) {
        guard let tabs = project?.tabState else { return }
        tabs.newTab(.shell, in: tabs.copyForNewTab)
    }

    @objc package func newAgentTab(_ sender: Any?) {
        guard let project else { return }
        project.tabState.newTab(project.mainAgent, in: project.tabState.copyForNewTab)
    }

    /// Creates a workspace with the main agent (⌘N); in a folder of several repositories, opens the form to check
    /// its projects.
    @objc package func newWorkspace(_ sender: Any?) {
        guard let project else { return }
        guard !project.repository.isMultiRepo else {
            showNewWorkspaceDialog(for: project)
            return
        }
        Task { await project.creations.newWorkspace(agent: project.mainAgent) }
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

    private func tabsTakeCommands(in project: ProjectStore) -> Bool {
        project.viewState.showsTabs && window.map(OverlayHost.covers) != true
    }

    /// Closes the focused pane, or its tab when it is the last, or the file tab in front (⌘W).
    @objc package func closePane(_ sender: Any?) {
        guard let project, tabsTakeCommands(in: project), !NSApp.isRepeatingKey else { return }
        pool.foregrounds.closeFocusedPane(in: project)
    }

    /// Opens the last closed tab again (⇧⌘T).
    @objc package func reopenClosedTab(_ sender: Any?) {
        project?.tabState.reopenClosedTab()
    }

    /// Shows or hides the side panel (⌘B); Sessions and Backlog have none.
    @objc package func toggleProjectSidebar(_ sender: Any?) {
        project?.viewState.toggleSidebar()
    }

    /// Switches to the Workspaces mode (⌘1); in it, shows or hides its panel.
    @objc package func showWorkspaces(_ sender: Any?) {
        project?.viewState.pick(.workspaces)
    }

    /// Switches to the Sessions mode (⌘2); in it, shows or hides its panel.
    @objc package func showSessions(_ sender: Any?) {
        project?.viewState.pick(.sessions)
    }

    /// Shows or hides the Files panel (⇧⌘E); from another mode, goes to Workspaces with it shown.
    @objc package func showFiles(_ sender: Any?) {
        project?.viewState.toggleFilesPanel()
    }

    /// Moves the keyboard between the code and the Ask panel's field (⇧⌘A).
    ///
    /// From the code, the field, with the code selected or the file shown; from the field, the panel closes. From
    /// another mode, goes to Workspaces with the panel shown.
    @objc package func showAsk(_ sender: Any?) {
        projectView?.askFromKeyboard()
    }

    /// Switches to the Backlog mode (⌘3); in it, shows or hides its panel.
    @objc package func showBacklog(_ sender: Any?) {
        project?.viewState.pick(.backlog)
    }

    /// Opens Add to Backlog over the window, in any mode (⇧⌘B).
    @objc package func addToBacklog(_ sender: Any?) {
        guard let project, let window else { return }
        let screen = (hooks.backlog as? BacklogMode)?.screen(of: project.owner ?? project)
        BacklogAddDialog.show(for: project, in: window, screen: screen)
    }

    /// Shows the Changes panel (View › Review, ⇧⌘R) on the current copy: the active tab's in Workspaces, a file tab's
    /// too; on screen already, hides it.
    @objc package func showReview(_ sender: Any?) {
        guard let project, project.repository.hasRepositories else { return }
        guard !project.viewState.isChangesPanelOnScreen else {
            project.viewState.isChangesPanelShown = false
            return
        }
        hooks.perform(.review(project, hooks.currentCopy(of: project)))
    }

    /// Gives the keyboard to the tab in front when the window shows `project`.
    func focusTab(of project: ProjectStore) {
        if self.project === project { projectView?.focusWorkspaces() }
    }

    /// Opens or closes the Inbox (⌘8).
    @objc package func toggleInbox(_ sender: Any?) {
        project?.viewState.toggleInbox()
    }

    /// Shows or hides the Git log (⌘9).
    @objc package func toggleGitLog(_ sender: Any?) {
        project?.viewState.toggleGitLog()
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
        guard let project, tabsTakeCommands(in: project), let tab = project.activeTab,
            let pane = tab.focusedPane
        else {
            return
        }
        project.tabState.move(pane, to: .newTabAfter(tab.id))
    }

    /// Opens the Move to tab list under the focused pane's header (⇧⌃⌘T).
    @objc package func movePaneToTab(_ sender: Any?) {
        guard let project, tabsTakeCommands(in: project), let pane = project.activeTab?.focusedPane else {
            return
        }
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
            hooks.perform(.pushAllProjects(project))
        } else if project.repository.isGit {
            hooks.perform(.push(project))
        }
    }

    /// Runs Update project (⌥⌘T); in a folder of several repositories, Update all projects.
    @objc package func updateProject(_ sender: Any?) {
        guard let project else { return }
        if project.repository.isMultiRepo {
            hooks.perform(.updateAllProjects(project))
        } else if project.repository.isGit {
            hooks.perform(.updateProject(project))
        }
    }

    /// Opens New branch (⌥⌘N); in a folder of several repositories, New branch in all projects.
    @objc package func newBranch(_ sender: Any?) {
        guard let project else { return }
        if project.repository.isMultiRepo {
            hooks.perform(.newBranchInAllProjects(project))
        } else if project.repository.isGit {
            hooks.perform(.newBranch(project))
        }
    }

    /// Opens a file by name or path (⇧⌘O).
    @objc package func openFileQuickly(_ sender: Any?) {
        guard let project else { return }
        hooks.perform(.openFile(project))
    }

    /// Searches all files (⇧⌘F).
    @objc package func findInFiles(_ sender: Any?) {
        guard let project else { return }
        hooks.perform(.findInFiles(project))
    }

    /// Shows the tab `offset` places from the active one along the strip, which holds the tabs of every place of the
    /// project's tab: one of another place shows that place.
    private func selectTab(by offset: Int) {
        guard let project else { return }
        let tabs = project.strip.tabs
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex { $0.store === project && $0.tab.id == project.activeTabID } ?? 0
        project.activate(tabs[(index + offset + tabs.count) % tabs.count])
    }

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let project else { return false }
        if let enabled = gitAction(menuItem.action, isEnabledIn: project.repository) {
            return enabled && !(changesGit(menuItem.action) && isOffline(project))
        }
        switch menuItem.action {
        case #selector(closePane(_:)):
            return tabsTakeCommands(in: project)
        case #selector(movePaneToNewTab(_:)):
            guard tabsTakeCommands(in: project), let pane = project.activeTab?.focusedPane else { return false }
            return project.tabState.canMoveToNewTab(pane)
        case #selector(movePaneToTab(_:)):
            guard tabsTakeCommands(in: project), let pane = project.activeTab?.focusedPane else { return false }
            return !project.tabState.moveTargets(for: pane).isEmpty
        case #selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)),
            #selector(focusPaneUp(_:)), #selector(focusPaneDown(_:)),
            #selector(swapPaneLeft(_:)), #selector(swapPaneRight(_:)),
            #selector(swapPaneUp(_:)), #selector(swapPaneDown(_:)):
            // Disabled elsewhere, so ⇧⌘←/→ stay text selection in the editor and fields.
            return project.viewState.mode == .workspaces && projectView?.workspacesArea.hasTerminalFocus == true
        case #selector(toggleProjectSidebar(_:)):
            let hasPanel = project.viewState.mode.hasPanel
            menuItem.title = hasPanel && project.viewState.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar"
            return hasPanel
        default:
            return true
        }
    }

    /// True for a git item that changes the checkout or its repository: it runs on the place's machine.
    private func changesGit(_ action: Selector?) -> Bool {
        switch action {
        case #selector(commitChanges(_:)), #selector(pushBranch(_:)), #selector(updateProject(_:)),
            #selector(newBranch(_:)):
            true
        default:
            false
        }
    }

    /// True when the place the window shows is on a machine that does not answer: its branch menu says why.
    private func isOffline(_ project: ProjectStore) -> Bool {
        hooks.machines?.isOffline(.branch(project.project.root.path)) == true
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
