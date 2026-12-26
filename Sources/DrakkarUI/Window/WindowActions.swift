import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What Review does for the window: the Changes panel on a copy, a branch, a file or a commit, and a workspace row's
/// Rollback, Merge, Push and Delete.
package enum ReviewAction {
    /// The changes of a workspace, or of the main checkout, in the Changes panel.
    case review(ProjectStore, WorkspaceModel)
    /// A copy's own changes in the Changes panel, as its row's counts and the Review of its menu ask: a commit open
    /// there gives way to them.
    case reviewChanges(ProjectStore, WorkspaceModel)
    /// Your branch compared with a branch in the Changes panel, as picking it in the base list: Diff with of a
    /// branch's menu; the project is the branch's repository, a project of a folder of several for its own branch.
    case reviewAgainst(ProjectStore, branch: String)
    /// The diff of one file of a workspace's or main checkout's changes, with the Changes panel.
    case reviewFile(ProjectStore, WorkspaceModel, path: String)
    /// Open in Review of the Git log: a commit in the Changes panel of the copy in front, at a file of it, a path in
    /// the commit's repository, when given; a merge commit against the parent given, its first when `nil`.
    case reviewCommit(ProjectStore, Commit, file: String?, parent: String?)
    /// Rollback Changes on a copy's uncommitted changes, the files of a scope checked: Rollback… in the Files tree.
    case rollback(ProjectStore, WorkspaceModel, ReviewScope)
    /// After a commit in a copy, so what shows that copy reads it again.
    case committed(ProjectStore, WorkspaceModel)
    /// Merge into main… from a workspace row.
    case merge(ProjectStore, WorkspaceModel)
    /// Push branch from a workspace row.
    case pushWorkspace(ProjectStore, WorkspaceModel)
    /// Delete workspace… from a workspace row.
    case deleteWorkspace(ProjectStore, WorkspaceModel)
}

/// Performs every ``ReviewAction`` of the window.
package protocol ReviewPerformer: AnyObject {
    func perform(_ action: ReviewAction)
    /// The Changes panel of the right column.
    func changesPanel(for project: ProjectStore) -> NSView
    /// Shows a place in code in the diff of a changed file, the cursor on its one-based line when given.
    ///
    /// - Returns: False when the tab in front is no diff of `copy`, or the file is not among its changes.
    func showLine(_ line: Int?, of path: String, in copy: URL, of project: ProjectStore) -> Bool
}

/// What the Git screens do for the window: Commit, Push, Update, the branch dialogs and the Git log.
package enum GitAction {
    /// Commit… ⌘K in the request's copy; also the first commit of a new repository.
    case commit(ProjectStore, CommitRequest)
    /// Push… ⇧⌘K.
    case push(ProjectStore)
    /// Update project ⌥⌘T.
    case updateProject(ProjectStore)
    /// New branch… ⌥⌘N.
    case newBranch(ProjectStore)
    /// Checkout tag or revision….
    case checkoutRevision(ProjectStore)
    /// Update all projects ⌥⌘T of a folder of several repositories.
    case updateAllProjects(ProjectStore)
    /// Push… ⇧⌘K of a folder of several repositories: Push in turn in each project with commits to push.
    case pushAllProjects(ProjectStore)
    /// New branch in all projects… ⌥⌘N of a folder of several repositories.
    case newBranchInAllProjects(ProjectStore)
    /// Opens the Git log panel, filtered to a branch or on a commit when one is given.
    case showGitLog(ProjectStore, GitLogFocus?)
    /// Undo on the notice of deleted branches: brings the local ones back, then closes the notice.
    case undoBranchDeletion(ProjectStore, BranchDeletionUndo, notice: UUID)
}

/// Performs every ``GitAction`` of the window and makes the Git views it shows.
package protocol GitPerformer: AnyObject {
    func perform(_ action: GitAction)
    /// The submenu of a branch row of the branch menu: its `›` actions.
    func branchMenu(_ project: ProjectStore, ref: BranchRef) -> PopupMenu
    /// The Git log panel at the bottom of the work area (⌘9), in every mode.
    func gitLogPanel(for project: ProjectStore) -> NSView
    /// Retry on origin on the notice of a renamed branch: does again what origin refused, then tells how it went.
    ///
    /// - Returns: True once it told the outcome of the rename; false when the Retry did nothing.
    func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) async -> Bool
}

/// What the files do for the window: Open file, Find in files and a file opened or shown in the tree.
package enum FilesAction {
    /// Open file ⇧⌘O.
    case openFile(ProjectStore)
    /// Find in files ⇧⌘F.
    case findInFiles(ProjectStore)
    /// Shows a file or folder in the Files tree of the place, on its main checkout: Show on <machine> of a send.
    case revealInFiles(ProjectStore, FileSendItem)
    /// Opens an absolute file URL in a file tab, at a one-based line when given.
    case openFileInEditor(ProjectStore, URL, line: Int?)
}

/// The files of the window: performs every ``FilesAction`` and answers for the projects' files.
package protocol FilesPerformer: WorkAreaProvider {
    func perform(_ action: FilesAction)
    func makeSidebar(for project: ProjectStore) -> NSView
    /// The files of a project, made the first time they are asked for: Review asks their language servers.
    func store(for project: ProjectStore) -> FilesStore
    /// Opens the file a file-line link names, at its line, in the first of the copies (their roots) that has it.
    ///
    /// - Returns: False when none has it, for the caller to say "File not found".
    func open(_ reference: FileReference, in project: ProjectStore, inFirstOf copies: [URL]) async -> Bool
    /// Runs before a window closes with its projects, such as to save editor tabs.
    ///
    /// - Returns: False to keep the window open.
    func beforeClose(_ projects: [ProjectStore]) async -> Bool
}

/// What the coordinator of the windows does for a window: an agent's prompt, Workspace settings over a project's
/// window.
package enum WindowAction {
    /// Types text at the prompt of an agent pane without Return: the user reads it and sends it.
    case typeInAgent(ProjectStore, PaneModel, text: String)
    /// Workspace settings of a project (setup, teardown, files to copy) over its window, which comes
    /// forward: from Settings › Workspaces & Git, New workspace ▾, New workspace and the setup strips.
    case openWorkspaceSettings(ProjectStore)
    /// The same with the question of which version of a shared line (`docs/`) every machine keeps over it: Choose… of
    /// the notice of a line changed on several machines.
    case chooseSharedVersion(ProjectStore, line: String)
}

/// Performs every ``WindowAction`` and opens the windows of servers no open project has a place on.
package protocol WindowPerformer: AnyObject {
    func perform(_ action: WindowAction)
    /// Logs of a server no open project has a place on: the host's log in a window of its own, that one brought
    /// forward when it is open.
    ///
    /// - Returns: False while the server does not answer.
    func openHostLog(on server: String) -> Bool
    /// Open terminal on <server> of a move, for a server no open project has a place on: a shell in its home in a
    /// window of its own.
    ///
    /// - Returns: False while the server does not answer.
    func openHostShell(on server: String) -> Bool
}

/// What the app does for a window: Settings, and Install in terminal.
package enum AppAction {
    /// Settings ⌘, on a page such as `agents`; `nil` for the last one.
    case openSettings(page: String?)
    /// Settings › Flows on a flow (slug) with a line (id) open: Show on a flow notice.
    case showFlow(String, line: String?)
    /// Install in terminal: types an install command, not run, in a new shell pane of the project.
    case installInTerminal(ProjectStore, command: String)
    /// Runs the agent's own command that makes it ready in a new shell tab.
    case remedy(AgentRemedy, AgentKind)
}

/// Performs every ``AppAction``.
package protocol AppPerformer: AnyObject {
    func perform(_ action: AppAction)
}
