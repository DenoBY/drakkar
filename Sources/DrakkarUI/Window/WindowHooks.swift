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

    /// The Review mode on the changes of a workspace, or of the main checkout.
    package var review: ((ProjectStore, WorkspaceModel) -> Void)?
    /// The Review mode on a copy's own changes, as its row's counts and the Review of its menu ask: a commit open
    /// there gives way to them.
    package var reviewChanges: ((ProjectStore, WorkspaceModel) -> Void)?
    /// The Review mode on your branch compared with a branch, as picking it in the base list: Diff with of a
    /// branch's menu; the project is the branch's repository, a project of a folder of several for its own branch.
    package var reviewAgainst: ((ProjectStore, String) -> Void)?
    /// The Review mode on one file of a workspace's or main checkout's changes.
    package var reviewFile: ((ProjectStore, WorkspaceModel, String) -> Void)?
    /// Open in Review of the Git log: a commit in the Review of the copy in front, at a file of it, a path in the
    /// commit's repository, when given; a merge commit against the parent given, its first when `nil`.
    package var reviewCommit: ((ProjectStore, Commit, String?, String?) -> Void)?
    /// Rollback Changes on a copy's uncommitted changes, the files of a scope checked: Rollback… in the Files tree.
    package var rollback: ((ProjectStore, WorkspaceModel, ReviewScope) -> Void)?
    /// Merge into main… from a workspace row.
    package var merge: ((ProjectStore, WorkspaceModel) -> Void)?
    /// Push branch from a workspace row.
    package var pushWorkspace: ((ProjectStore, WorkspaceModel) -> Void)?
    /// Delete workspace… from a workspace row.
    package var deleteWorkspace: ((ProjectStore, WorkspaceModel) -> Void)?

    // MARK: - Git (U5)

    /// Commit… ⌘K in the request's copy; also the first commit of a new repository.
    package var commit: ((ProjectStore, CommitRequest) -> Void)?
    /// After a commit in a copy, so what shows that copy reads it again.
    package var committed: ((ProjectStore, WorkspaceModel) -> Void)?
    /// Push… ⇧⌘K.
    package var push: ((ProjectStore) -> Void)?
    /// Update project ⌥⌘T.
    package var updateProject: ((ProjectStore) -> Void)?
    /// New branch… ⌥⌘N.
    package var newBranch: ((ProjectStore) -> Void)?
    /// Checkout tag or revision….
    package var checkoutRevision: ((ProjectStore) -> Void)?
    /// Update all projects ⌥⌘T of a folder of several repositories.
    package var updateAllProjects: ((ProjectStore) -> Void)?
    /// Push… ⇧⌘K of a folder of several repositories: Push in turn in each project with commits to push.
    package var pushAllProjects: ((ProjectStore) -> Void)?
    /// New branch in all projects… ⌥⌘N of a folder of several repositories.
    package var newBranchInAllProjects: ((ProjectStore) -> Void)?
    /// Makes the submenu of a branch row of the branch menu: its `›` actions.
    package var branchActions: ((ProjectStore, BranchRef) -> PopupMenu)?
    /// The Git log panel at the bottom of the work area (⌘9), in every mode; `nil` leaves the slot empty.
    package var gitLogPanel: ((ProjectStore) -> NSView)?
    /// Opens the Git log panel, filtered to a branch or on a commit when one is given.
    package var showGitLog: ((ProjectStore, GitLogFocus?) -> Void)?
    /// Undo on the notice of deleted branches: brings the local ones back, then closes the notice, by id.
    package var undoBranchDeletion: ((ProjectStore, BranchDeletionUndo, UUID) -> Void)?
    /// Retry on origin on the notice of a renamed branch: does again what origin refused, then tells how it went;
    /// true once it told the outcome of the rename, false when the Retry did nothing.
    package var retryBranchRename: ((ProjectStore, BranchRenameRetry) async -> Bool)?

    // MARK: - Modes and tabs (U6, U7)

    /// The Sessions mode (⌘2).
    package var sessions: (any WorkAreaProvider)?
    /// The Files panel (⇧⌘E) and the file tabs of the Workspaces mode: the tree, the editor and its status bar.
    package var files: (any WorkAreaProvider)?
    /// The Review mode (View › Review).
    package var reviewMode: (any WorkAreaProvider)?
    /// The Backlog mode (⌘3).
    package var backlog: (any WorkAreaProvider)?
    /// Views of custom tabs by ``CustomTabContent/kind``, for a part of the app that draws a tab of its own.
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView] = [:]
    /// Icons of custom tabs by ``CustomTabContent/kind``; a kind without one shows its text glyph.
    package var tabIcons: [String: Icon] = [:]
    /// Open file ⇧⌘O.
    package var openFile: ((ProjectStore) -> Void)?
    /// Opens an absolute file URL in a file tab, at a one-based line when given.
    package var openFileInEditor: ((ProjectStore, URL, Int?) -> Void)?
    /// The files of a project, made the first time they are asked for: Review asks their language servers.
    package var filesStore: ((ProjectStore) -> FilesStore?)?
    /// Opens the file a file-line link names, at its line, in the first of the copies (their roots) that has
    /// it; false when none has it, for the caller to say "File not found".
    package var openFileReference: ((ProjectStore, FileReference, [URL]) async -> Bool)?
    /// Runs before a window closes with its projects, such as to save editor tabs; `false` keeps it open.
    package var beforeClose: (([ProjectStore]) async -> Bool)?
    /// Find in files ⇧⌘F.
    package var findInFiles: ((ProjectStore) -> Void)?
    /// Shows a file or folder in the Files tree of the place, on its main checkout: Show on <machine> of a send.
    package var revealInFiles: ((ProjectStore, FileSendItem) -> Void)?

    // MARK: - App (U8)

    /// Settings ⌘,; the argument names a page such as `agents`, `nil` for the last one.
    package var openSettings: ((String?) -> Void)?
    /// Settings › Flows on a flow (slug) with a line (id) open: Show on a flow notice.
    package var showFlow: ((String, String?) -> Void)?
    /// Install in terminal: types an install command, not run, in a new shell pane of the project.
    package var installInTerminal: ((ProjectStore, String) -> Void)?
    /// Types text at the prompt of an agent pane without Return: the user reads it and sends it.
    package var typeInAgent: ((ProjectStore, PaneModel, String) -> Void)?
    /// Workspace settings of a project (setup, teardown, files to copy) over its window, which comes
    /// forward: from Settings › Workspaces & Git, New workspace ▾, New workspace and the setup strips.
    package var openWorkspaceSettings: ((ProjectStore) -> Void)?
    /// The same with the question of which version of a shared line (`docs/`) every machine keeps over it: Choose… of
    /// the notice of a line changed on several machines.
    package var chooseSharedVersion: ((ProjectStore, String) -> Void)?
    /// Logs of a server no open project has a place on: the host's log in a window of its own, that one brought
    /// forward when it is open; false while the server does not answer.
    package var openHostLog: ((_ server: String) -> Bool)?
    /// Open terminal on <server> of a move, for a server no open project has a place on: a shell in its home in a
    /// window of its own; false while the server does not answer.
    package var openHostShell: ((_ server: String) -> Bool)?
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
