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
/// Every hook is optional: a menu item or button whose hook is `nil` does nothing. The composition
/// root fills them when it builds the window.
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

    /// Settings ⌘,; the argument names a page such as `agents`, `nil` for the last one.
    package var openSettings: ((String?) -> Void)?
    /// Settings › Flows on a flow (slug) with a line (id) open: Show on a flow notice.
    package var showFlow: ((String, String?) -> Void)?
    /// Install in terminal: types an install command, not run, in a new shell pane of the project.
    package var installInTerminal: ((ProjectStore, String) -> Void)?
    /// Asks macOS to bring the app in front of the user's other apps; a scenario's launch never asks.
    package var activateApp: () -> Void = { NSApp.activate() }

    // MARK: - Machines

    /// What lives on which machine, for the labels, machine filters and link states of the window; `nil` shows
    /// nothing of servers.
    package var machines: MachineMarks?
    /// The sheets of a project's machines: Add to, Remove from, Open folder on a server, Move to; `nil` hides
    /// their menu items.
    package var machineSheets: MachineSheets?
    /// The machines' problems in the bell and what happened without this Mac; `nil` shows none.
    package var machineBell: MachineBell?
    /// The machines where a project lives, for the Machine row of New workspace; `nil` keeps this Mac alone.
    package var newWorkspaceMachines: ((ProjectStore) -> NewWorkspaceMachines?)?

    /// Creates hooks that do nothing until they are set.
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
