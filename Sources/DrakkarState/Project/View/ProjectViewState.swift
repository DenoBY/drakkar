import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the view of a project needs from its project.
@MainActor
protocol ProjectViewDelegate: AnyObject {
    /// True when the project has a repository: a folder without one has no Review and no Git log.
    var hasRepositories: Bool { get }
}

/// What the view of a project needs from the app: the window it is in, and telling what is on screen and saved.
@MainActor
protocol ProjectViewApp: AnyObject {
    /// The windows of the projects.
    var windowsApp: any ProjectWindowsApp { get }
    func visibilityChanged()
    func scheduleSave()
}

extension AppStore: ProjectViewApp {}

extension ProjectStore: ProjectViewDelegate {
    var hasRepositories: Bool {
        repository.hasRepositories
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
    /// The copy the Changes panel shows, saved for the next launch; Review keeps it current.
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
    /// The tab that came forward from a list the keyboard stays in, such as CHANGED FILES; `nil` once another does.
    @ObservationIgnored package internal(set) var tabWithoutKeyboard: UUID?
    package internal(set) var renaming: RenameTarget?
    /// The panels of the project's tab when this is the view of its store; the view of a server's place reads its
    /// tab's (``panels``).
    private var tabPanels = TabPanels()
    /// The view of the project's tab, which shows this view of a server's place; `nil` for that view itself.
    @ObservationIgnored private weak var home: ProjectViewState?
    @ObservationIgnored private weak let app: (any ProjectViewApp)?
    @ObservationIgnored weak var delegate: (any ProjectViewDelegate)?

    init(home: ProjectViewState?, app: (any ProjectViewApp)?) {
        self.home = home
        self.app = app
    }

    /// The view of the project's tab: this one, or the one whose tab shows this server's place.
    var tabView: ProjectViewState {
        home ?? self
    }

    // MARK: - Mode

    /// True while the Inbox covers the side panel and the work area of this project; no mode, so the mode stays.
    package var isInboxOpen: Bool {
        guard let window = app?.windowsApp.window(of: self) else { return false }
        return window.isInboxOpen && window.selectedProject?.shownStore.viewState === self
    }

    package var showsTabs: Bool {
        mode == .workspaces && !isInboxOpen
    }

    /// Switches the work area and shows the new mode's panel.
    package func show(_ mode: WorkMode) {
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
            panels.isSidebarHiddenForColumn = false
            self.panels = panels
        }
    }

    /// Hides the side panel to make room for Changes or Ask beside the work area; closing them shows it again, unless
    /// the side panel was shown or hidden meanwhile.
    package func hideSidebarForColumn() {
        guard panels.right.changes || panels.right.ask, mode.hasPanel, !isSidebarHidden else { return }
        var panels = panels
        panels.isSidebarHidden = true
        panels.isSidebarHiddenForColumn = true
        self.panels = panels
    }

    /// The Files panel in the right column (⇧⌘E); hidden at launch.
    ///
    /// Shown, it takes the column from Changes and Ask.
    package var isFilesPanelShown: Bool {
        get { panels.right.files }
        set { changeRight { $0.showFiles(newValue) } }
    }

    /// The Changes panel in the right column, above Ask when both are open; kept for the next launch.
    ///
    /// True also while a low window gives the whole column to Ask (``isChangesPanelCovered``).
    package var isChangesPanelShown: Bool {
        get { panels.right.changes && delegate?.hasRepositories != false }
        set {
            guard !newValue || delegate?.hasRepositories == true else { return }
            changeRight { $0.showChanges(newValue) }
        }
    }

    /// The Ask panel in the right column, under Changes when both are open; kept for the next launch.
    package var isAskPanelShown: Bool {
        get { panels.right.ask }
        set { changeRight { $0.showAsk(newValue) } }
    }

    /// True while Ask has the whole column of a window too low for both panels: closing it brings Changes back.
    package var isChangesPanelCovered: Bool {
        isChangesPanelShown && isAskPanelShown && !fitsBothPanels
    }

    /// Whether the right column is tall enough for Changes and Ask together; the window tells it as it is resized.
    package var fitsBothPanels: Bool {
        get { panels.fitsBothPanels }
        set { if panels.fitsBothPanels != newValue { panels.fitsBothPanels = newValue } }
    }

    private func changeRight(_ change: (inout RightColumn) -> Void) {
        var panels = panels
        change(&panels.right)
        if !panels.right.ask, !panels.right.changes, panels.isSidebarHiddenForColumn {
            panels.isSidebarHidden = false
            panels.isSidebarHiddenForColumn = false
        }
        guard panels != self.panels else { return }
        self.panels = panels
        app?.scheduleSave()
    }

    /// The panels of the right column as they are saved; `nil` for none.
    var savedRightPanels: [String]? {
        let shown = [(RightColumn.changesName, panels.right.changes), (RightColumn.askName, panels.right.ask)]
        let names = shown.filter(\.1).map(\.0)
        return names.isEmpty ? nil : names
    }

    /// Opens the panels of the right column saved as `names`.
    func restoreRightPanels(_ names: [String]?) {
        var panels = panels
        panels.right.showChanges(names?.contains(RightColumn.changesName) == true)
        panels.right.showAsk(names?.contains(RightColumn.askName) == true)
        self.panels = panels
    }

    /// The Git log panel at the bottom of the work area (⌘9).
    package var isGitLogOpen: Bool {
        get { panels.isGitLogOpen }
        set { panels.isGitLogOpen = newValue }
    }

    /// Shows or hides the Files panel (⇧⌘E) of the Workspaces mode; from another mode, goes to Workspaces with it
    /// shown.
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

    /// Shows or hides the Changes panel; covered by Ask in a low window, it takes the column back from Ask.
    ///
    /// From another mode, goes to Workspaces with it shown.
    package func toggleChangesPanel() {
        if isChangesPanelOnScreen { isChangesPanelShown = false } else { showChangesPanel() }
    }

    package var isChangesPanelOnScreen: Bool {
        mode == .workspaces && !isInboxOpen && isChangesPanelShown && !isChangesPanelCovered
    }

    /// Shows the Changes panel on screen: from another mode in Workspaces, in a low window in place of Ask.
    package func showChangesPanel() {
        guard delegate?.hasRepositories == true else { return }
        if mode != .workspaces || isInboxOpen { show(.workspaces) }
        isChangesPanelShown = true
        if isChangesPanelCovered { isAskPanelShown = false }
    }

    /// Shows or hides the Ask panel; from another mode, goes to Workspaces with it shown, and from under the Inbox
    /// shows it.
    package func toggleAskPanel() {
        if mode == .workspaces, !isInboxOpen {
            isAskPanelShown.toggle()
        } else {
            showAskPanel()
        }
    }

    /// Shows the Ask panel; from another mode, in Workspaces.
    package func showAskPanel() {
        if mode == .workspaces { closeInbox() } else { show(.workspaces) }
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
        guard !isInboxOpen, let window = app?.windowsApp.window(of: self) else { return }
        window.isInboxOpen = true
        app?.visibilityChanged()
    }

    /// Closes the Inbox: the project shows what it showed; a session in it goes on.
    package func closeInbox() {
        guard isInboxOpen, let window = app?.windowsApp.window(of: self) else { return }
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
/// The tree in Files, the changes and the log in the Git log are those of the place in front. Changes and Ask are kept
/// for the next launch; it shows the side panel and hides Files and the Git log.
struct TabPanels: Equatable {
    var isSidebarHidden = false
    /// The side panel went to make room for Changes or Ask: their closing brings it back.
    var isSidebarHiddenForColumn = false
    var right = RightColumn()
    var fitsBothPanels = true
    var isGitLogOpen = false
}

/// The panels of the column right of the work area: Files alone, or Changes and Ask, each open by itself.
struct RightColumn: Equatable {
    static let changesName = "changes"
    static let askName = "ask"

    private(set) var files = false
    private(set) var changes = false
    private(set) var ask = false

    mutating func showFiles(_ isShown: Bool) {
        files = isShown
        if isShown { (changes, ask) = (false, false) }
    }

    mutating func showChanges(_ isShown: Bool) {
        changes = isShown
        if isShown { files = false }
    }

    mutating func showAsk(_ isShown: Bool) {
        ask = isShown
        if isShown { files = false }
    }
}
