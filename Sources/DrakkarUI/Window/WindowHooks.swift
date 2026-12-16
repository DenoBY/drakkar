import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// A work area another part of the app draws: the Sessions, Review and Backlog modes, and the files of the Files panel
/// and the file tabs.
@MainActor
package protocol WorkAreaProvider: AnyObject {
    /// Content of the side panel, its first row on the panel's top padding; `nil` for a mode without a panel
    /// (Sessions, Backlog).
    func makeSidebar(for project: ProjectStore) -> NSView?
    /// The whole work area right of the rail and the side panel.
    func makeWorkArea(for project: ProjectStore) -> NSView
    /// Status bar content for this mode, drawn instead of the project's; `nil` keeps the project's.
    ///
    /// The view fills the whole bar, background included.
    func makeStatusBar(for project: ProjectStore) -> NSView?
    /// The working copy this mode shows, which Commit ⌘K works on; `nil` when it shows none.
    func shownCopy(of project: ProjectStore) -> WorkspaceModel?
}

extension WorkAreaProvider {
    /// Keeps the project's status bar.
    package func makeStatusBar(for project: ProjectStore) -> NSView? { nil }
    /// Shows no particular copy.
    package func shownCopy(of project: ProjectStore) -> WorkspaceModel? { nil }
}

/// The places of projects on the machines, which the connection to servers keeps.
@MainActor
package protocol ProjectPlaces: AnyObject {
    /// The machines New workspace offers for `project`; `nil` keeps this Mac alone.
    func newWorkspaceMachines(for project: ProjectStore) -> NewWorkspaceMachines?
}

/// What the Commit window is asked to do.
package struct CommitRequest {
    /// The copy whose changes are committed: the main checkout or a workspace.
    package var copy: WorkspaceModel
    /// Every changed file checked, as for the first commit of a new repository.
    package var allFiles: Bool
    /// Message to prefill, such as `Initial commit`.
    package var message: String?
    /// Runs after the commit was made (`true`) or the window was closed (`false`).
    package var completion: (Bool) -> Void

    package init(copy: WorkspaceModel, allFiles: Bool, message: String?, completion: @escaping (Bool) -> Void) {
        self.copy = copy
        self.allFiles = allFiles
        self.message = message
        self.completion = completion
    }
}

/// Places where later parts of the app plug into the project window.
///
/// A window action is a case of ``ReviewAction``, ``GitAction``, ``FilesAction``, ``WindowAction`` or ``AppAction``,
/// handled in one `perform(_:)` of the part of the app installed for it; while none is, as in a harness or test that
/// leaves the part out, the action does nothing. The composition root installs the parts when it builds the window.
@MainActor
package final class WindowHooks {
    // MARK: - Review and workspace actions (U4)

    /// Review, which performs the ``ReviewAction``s; `nil` in a harness or test that leaves Review out.
    package var review: (any ReviewPerformer)?

    // MARK: - Git (U5)

    /// The Git screens, which perform the ``GitAction``s; `nil` in a harness or test that leaves them out.
    package var git: (any GitPerformer)?

    // MARK: - Modes and tabs (U6, U7)

    /// The Sessions mode (⌘2).
    package var sessions: (any WorkAreaProvider)?
    /// The Files panel (⇧⌘E) and the file tabs of the Workspaces mode: the tree, the editor and its status bar; it
    /// performs the ``FilesAction``s. `nil` in a harness or test that leaves the files out.
    package var files: (any FilesPerformer)?
    /// The Review mode (View › Review).
    package var reviewMode: (any WorkAreaProvider)?
    /// The Backlog mode (⌘3).
    package var backlog: (any WorkAreaProvider)?
    /// Views of custom tabs by ``CustomTabContent/kind``, for a part of the app that draws a tab of its own.
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView] = [:]
    /// Icons of custom tabs by ``CustomTabContent/kind``; a kind without one shows its text glyph.
    package var tabIcons: [String: Icon] = [:]

    // MARK: - Windows

    /// The coordinator of the windows, which performs the ``WindowAction``s; weak, as it holds these hooks.
    package weak var windows: (any WindowPerformer)?

    // MARK: - App (U8)

    /// The app, which performs the ``AppAction``s; weak, as it holds these hooks. `nil` in a harness or test.
    package weak var app: (any AppPerformer)?
    /// False while the app stays behind the user's other apps: in a scenario's launch, and in a launch for a task
    /// until the user comes to it.
    package var activatesApp = true

    // MARK: - Machines

    /// What lives on which machine, for the labels, machine filters and link states of the window; `nil` shows
    /// nothing of servers.
    package var machines: MachineMarks?
    /// The sheets of a project's machines: Add to, Remove from, Open folder on a server, Move to; `nil` hides
    /// their menu items.
    package var machineSheets: MachineSheets?
    /// The machines' problems in the bell and what happened without this Mac; `nil` shows none.
    package var machineBell: MachineBell?
    /// The places of projects, for the Machine row of New workspace; weak, as the connection to servers holds them.
    /// `nil` keeps this Mac alone.
    package weak var places: (any ProjectPlaces)?

    /// Creates hooks with no part installed: every action does nothing.
    package init() {}

    /// Has Review perform `action`; nothing without it.
    package func perform(_ action: ReviewAction) {
        review?.perform(action)
    }

    /// Has the Git screens perform `action`; nothing without them.
    package func perform(_ action: GitAction) {
        git?.perform(action)
    }

    /// Has the files perform `action`; nothing without them.
    package func perform(_ action: FilesAction) {
        files?.perform(action)
    }

    /// Has the coordinator of the windows perform `action`; nothing without it.
    package func perform(_ action: WindowAction) {
        windows?.perform(action)
    }

    /// Has the app perform `action`; nothing without it.
    package func perform(_ action: AppAction) {
        app?.perform(action)
    }

    /// Asks macOS to bring the app in front of the user's other apps, unless ``activatesApp`` is off.
    package func activateApp() {
        if activatesApp { NSApp.activate() }
    }

    /// The provider of a mode another part of the app draws; `nil` for Workspaces, which the window
    /// draws itself.
    package func provider(for mode: WorkMode) -> (any WorkAreaProvider)? {
        switch mode {
        case .workspaces: nil
        case .sessions: sessions
        case .review: reviewMode
        case .backlog: backlog
        }
    }

    /// The copy of the current context, for Commit ⌘K: the active tab's in Workspaces, a file tab's too, the shown
    /// one in Review, else the main checkout.
    package func currentCopy(of project: ProjectStore) -> WorkspaceModel {
        switch project.mode {
        case .workspaces: project.activeTab.map(project.workspace(of:)) ?? project.main
        case .sessions, .backlog: project.main
        case .review: provider(for: project.mode)?.shownCopy(of: project) ?? project.main
        }
    }
}
