import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the view of a project needs from its project.
@MainActor
protocol ProjectViewDelegate: AnyObject {
    /// True when the project has a repository: a folder without one has no Review and no Git log.
    var hasRepositories: Bool { get }
    /// The app the project is open in.
    var viewApp: (any ProjectViewApp)? { get }
}

/// What the view of a project needs from the app: the window it is in, and telling what is on screen and saved.
@MainActor
protocol ProjectViewApp: AnyObject {
    func window(of view: ProjectViewState) -> WindowModel?
    func visibilityChanged()
    func scheduleSave()
}

extension AppStore: ProjectViewApp {
    /// The window whose project tab shows `view`, that of the tab's store or of one of its places.
    func window(of view: ProjectViewState) -> WindowModel? {
        let tab = view.tabView
        return windows.first { $0.projects.contains { $0.viewState === tab } }
    }
}

extension ProjectStore: ProjectViewDelegate {
    var hasRepositories: Bool {
        repository.hasRepositories
    }

    var viewApp: (any ProjectViewApp)? {
        app
    }
}

/// How the window shows a project: its mode and panels, what a mode is asked to show, which name is being renamed,
/// and the positions saved with the project.
@MainActor
@Observable
package final class ProjectViewState {
    package internal(set) var mode: WorkMode = .workspaces
    /// The session ``showSession(_:)`` asked for; the Sessions mode takes it once its list holds it.
    var sessionToShow: String?
    /// The copy and file the Review mode shows, saved for the next launch; Review keeps it current.
    package internal(set) var reviewPosition: ReviewPosition?
    /// Width the user dragged the Backlog's task card to, saved with the project; `nil` for the default.
    package internal(set) var backlogCardWidth: Double?
    /// The backlog task Show on an agent's notice asked for; the Backlog selects it when it comes on screen.
    package internal(set) var backlogTaskToShow: Int?
    /// The UNVERSIONED group of the Commit window, per copy; the window comes and goes, the fold stays
    /// while Drakkar runs.
    var commitUnversionedFolds = CopyFolds()
    /// Grows each time a menu or ⇧⌘A asks for the keyboard in the Ask panel's field; the window gives it.
    package internal(set) var askFieldRequests = 0
    package internal(set) var renaming: RenameTarget?
    /// The panels of the project's tab when this is the view of its store; the view of a server's place reads its
    /// tab's (``panels``).
    private var tabPanels = TabPanels()
    /// The view of the project's tab, which shows this view of a server's place; `nil` for that view itself.
    @ObservationIgnored private weak var home: ProjectViewState?
    @ObservationIgnored weak var delegate: (any ProjectViewDelegate)?

    init(home: ProjectViewState?) {
        self.home = home
    }

    /// The view of the project's tab: this one, or the one whose tab shows this server's place.
    var tabView: ProjectViewState {
        home ?? self
    }

    private var app: (any ProjectViewApp)? {
        delegate?.viewApp
    }

    // MARK: - Mode

    /// True while the Inbox covers the side panel and the work area of this project; no mode, so the mode stays.
    package var isInboxOpen: Bool {
        guard let window = app?.window(of: self) else { return false }
        return window.isInboxOpen && window.selectedProject?.shownStore.viewState === self
    }

    /// Switches the work area and shows the new mode's panel; a folder without repositories has no Review.
    package func show(_ mode: WorkMode) {
        guard mode != .review || delegate?.hasRepositories == true else { return }
        closeInbox()
        if mode != self.mode { isSidebarHidden = false }
        self.mode = mode
        app?.visibilityChanged()
        app?.scheduleSave()
    }

    /// Switches to the mode a rail button or its shortcut picked; picking the current mode shows or
    /// hides its panel.
    package func pick(_ mode: WorkMode) {
        if mode == self.mode, isInboxOpen {
            // Back to where the Inbox was opened from, with the panel as it was.
            closeInbox()
        } else if mode == self.mode {
            toggleSidebar()
        } else {
            show(mode)
        }
    }

    /// Shows the Sessions mode with session `id` selected and in view, whatever the filters left.
    func showSession(_ id: String) {
        sessionToShow = id
        show(.sessions)
    }

    /// Shows the Backlog with task `number` selected, its card beside the list.
    package func showBacklogTask(_ number: Int) {
        show(.backlog)
        backlogTaskToShow = number
    }

    /// Forgets the task ``showBacklogTask(_:)`` asked for, once the Backlog selected it.
    package func backlogTaskShown() {
        backlogTaskToShow = nil
    }

    /// Keeps the width the user dragged the Backlog's task card to, with the project for the next launch.
    ///
    /// - Parameter width: Width in points, already within limits; `nil` goes back to the default.
    package func resizeBacklogCard(to width: Double?) {
        guard backlogCardWidth != width else { return }
        backlogCardWidth = width
        app?.scheduleSave()
    }

    // MARK: - Panels

    /// The panels the project's tab shows: one value for all its places, so picking another place's row or tab
    /// leaves them as they were.
    var panels: TabPanels {
        get { tabView.tabPanels }
        set { tabView.tabPanels = newValue }
    }

    /// The side panel hidden with ⌘B; a switch of mode shows it again.
    package var isSidebarHidden: Bool {
        get { panels.isSidebarHidden }
        set {
            var panels = panels
            panels.isSidebarHidden = newValue
            panels.isSidebarHiddenForAsk = false
            self.panels = panels
        }
    }

    /// Hides the side panel to make room for the Ask panel beside the work area; closing Ask shows it again, unless
    /// the side panel was shown or hidden meanwhile.
    package func hideSidebarForAsk() {
        guard isAskPanelShown, mode.hasPanel, !isSidebarHidden else { return }
        var panels = panels
        panels.isSidebarHidden = true
        panels.isSidebarHiddenForAsk = true
        self.panels = panels
    }

    /// The Files panel right of the Workspaces work area (⇧⌘E); hidden at launch, and only ⇧⌘E and its button change it.
    ///
    /// Shown, it takes the slot from Ask.
    package var isFilesPanelShown: Bool {
        get { panels.rightPanel == .files }
        set { show(.files, newValue) }
    }

    /// The Ask panel right of the Workspaces or Review work area; hidden at launch.
    ///
    /// Shown, it takes the slot from Files.
    package var isAskPanelShown: Bool {
        get { panels.rightPanel == .ask }
        set { show(.ask, newValue) }
    }

    private func show(_ panel: RightPanel, _ isShown: Bool) {
        var panels = panels
        if isShown {
            panels.rightPanel = panel
        } else if panels.rightPanel == panel {
            panels.rightPanel = nil
        }
        if panels.rightPanel != .ask, panels.isSidebarHiddenForAsk {
            panels.isSidebarHidden = false
            panels.isSidebarHiddenForAsk = false
        }
        if panels != self.panels { self.panels = panels }
    }

    /// The Git log panel at the bottom of the work area (⌘9).
    package var isGitLogOpen: Bool {
        get { panels.isGitLogOpen }
        set { panels.isGitLogOpen = newValue }
    }

    /// Shows or hides the Files panel (⇧⌘E) of the Workspaces mode; from another mode, goes to Workspaces with it shown.
    package func toggleFilesPanel() {
        if mode != .workspaces || isInboxOpen {
            show(.workspaces)
            isFilesPanelShown = true
        } else {
            isFilesPanelShown.toggle()
        }
    }

    /// Shows the Files panel (⇧⌘E), from another mode in Workspaces.
    package func showFilesPanel() {
        if mode != .workspaces || isInboxOpen { show(.workspaces) }
        isFilesPanelShown = true
    }

    /// Shows or hides the Ask panel of the Workspaces and Review modes; from another mode, goes to Workspaces with it
    /// shown, and from under the Inbox shows it.
    package func toggleAskPanel() {
        if mode == .workspaces || mode == .review, !isInboxOpen {
            isAskPanelShown.toggle()
        } else {
            showAskPanel()
        }
    }

    /// Shows the Ask panel of the Workspaces and Review modes; from another mode, in Workspaces.
    package func showAskPanel() {
        if mode == .workspaces || mode == .review { closeInbox() } else { show(.workspaces) }
        isAskPanelShown = true
    }

    /// Shows or hides the side panel (⌘B); Sessions and Backlog have none.
    package func toggleSidebar() {
        guard mode.hasPanel else { return }
        isSidebarHidden.toggle()
    }

    /// Opens or closes the Inbox over whatever the project shows (⌘8).
    package func toggleInbox() {
        if isInboxOpen { closeInbox() } else { openInbox() }
    }

    /// Opens the Inbox over whatever the project shows.
    package func openInbox() {
        guard !isInboxOpen, let window = app?.window(of: self) else { return }
        window.isInboxOpen = true
        app?.visibilityChanged()
    }

    /// Closes the Inbox: the project shows what it showed; a session in it goes on.
    package func closeInbox() {
        guard isInboxOpen, let window = app?.window(of: self) else { return }
        window.isInboxOpen = false
        app?.visibilityChanged()
    }

    /// Shows or hides the Git log; a folder without repositories has none.
    package func toggleGitLog() {
        guard delegate?.hasRepositories == true else { return }
        isGitLogOpen.toggle()
    }

    // MARK: - Rename

    /// Turns a name into a field in place.
    package func beginRename(_ target: RenameTarget) {
        renaming = target
    }

    /// Closes the rename field without changing the name.
    package func cancelRename() {
        renaming = nil
    }
}

/// The panels of a project's tab, the same whichever of its places is in front.
///
/// The tree in Files and the log in the Git log are those of the place in front. None is saved: a launch shows the
/// side panel, Files, Ask and the Git log hidden.
struct TabPanels: Equatable {
    var isSidebarHidden = false
    /// The side panel went to make room for Ask: Ask's closing brings it back.
    var isSidebarHiddenForAsk = false
    /// The panel in the slot right of the work area: Files or Ask, one at a time.
    var rightPanel: RightPanel?
    var isGitLogOpen = false
    /// `Project | Changes` of Files.
    var filesFilter: TreeFilter = .project
}

/// A panel of the slot right of the work area.
enum RightPanel: Equatable {
    /// The tree of the copy in front, in Workspaces only.
    case files
    /// The conversation about the copy's code, in Workspaces and Review.
    case ask
}
