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

/// Where the project window reaches the other parts of the app.
///
/// A window action is a case of ``ReviewAction``, ``GitAction``, ``FilesAction``, ``WindowAction`` or ``AppAction``,
/// handled in one `perform(_:)` of the part of the app installed for it; while none is, as in a harness or test that
/// leaves the part out, the action does nothing. The parts hold these hooks from their own init, so the composition
/// root installs them once all are made, before any window shows.
@MainActor
package final class WindowHooks {
    private var parts = WindowParts.none
    /// False while the app stays behind the user's other apps: in a scenario's launch, and in a launch for a task
    /// until the user comes to it.
    package var activatesApp = true

    /// Creates hooks with no part installed: every action does nothing.
    package init() {}

    /// Connects the window to `parts`, in place of those installed before.
    package func install(_ parts: WindowParts) {
        self.parts = parts
    }

    package var git: (any GitPerformer)? { parts.git }
    package var files: (any FilesPerformer)? { parts.files }
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView] { parts.tabContent }
    package var backlog: (any WorkAreaProvider)? { parts.backlog }
    package var windows: (any WindowPerformer)? { parts.windows }
    package var app: (any AppPerformer)? { parts.app }
    package var machines: MachineMarks? { parts.machines }
    package var machineSheets: MachineSheets? { parts.machineSheets }
    package var machineBell: MachineBell? { parts.machineBell }
    package var places: (any ProjectPlaces)? { parts.places }

    /// Has Review perform `action`; nothing without it.
    package func perform(_ action: ReviewAction) {
        parts.review?.perform(action)
    }

    /// Has the Git screens perform `action`; nothing without them.
    package func perform(_ action: GitAction) {
        parts.git?.perform(action)
    }

    /// Has the files perform `action`; nothing without them.
    package func perform(_ action: FilesAction) {
        parts.files?.perform(action)
    }

    /// Has the coordinator of the windows perform `action`; nothing without it.
    package func perform(_ action: WindowAction) {
        parts.windows?.perform(action)
    }

    /// Has the app perform `action`; nothing without it.
    package func perform(_ action: AppAction) {
        parts.app?.perform(action)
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
        case .sessions: parts.sessions
        case .review: parts.reviewMode
        case .backlog: parts.backlog
        }
    }

    /// The copy of the current context, for Commit ⌘K: the active tab's in Workspaces, a file tab's too, the shown
    /// one in Review, else the main checkout.
    package func currentCopy(of project: ProjectStore) -> WorkspaceModel {
        switch project.viewState.mode {
        case .workspaces: project.activeTab.map(project.workspace(of:)) ?? project.main
        case .sessions, .backlog: project.main
        case .review: provider(for: project.viewState.mode)?.shownCopy(of: project) ?? project.main
        }
    }
}
