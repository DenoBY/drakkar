import DrakkarCore
import Foundation

/// Where workspaces live and how their branches are named (Settings → Workspaces & Git).
package struct WorktreeLayout: Sendable, Hashable {
    /// Folder for worktrees, relative to the project root.
    package var folder: String
    /// Prefix of a workspace branch: `worktree-` gives `worktree-ws-3`.
    package var branchPrefix: String

    package init(folder: String = ".worktrees", branchPrefix: String = "worktree-") {
        self.folder = folder
        self.branchPrefix = branchPrefix
    }

    /// Creates the layout chosen in `settings`.
    package init(_ settings: Settings) {
        self.init(folder: settings.worktreesFolder, branchPrefix: settings.branchPrefix)
    }
}

/// What a new workspace starts from.
package struct WorkspaceOptions: Sendable, Hashable {
    /// Workspace name, `nil` for the next free `ws-N`.
    package var name: String?
    /// Commit or branch the workspace branch starts at.
    package var base: String
    /// Untracked files and folders copied from the project root, such as `.env` or `.venv/`.
    package var copiedPaths: [String]
    /// Shell command run in the new workspace, such as `uv sync`.
    package var setupCommand: String?

    package init(name: String? = nil, base: String = "HEAD", copiedPaths: [String] = [], setupCommand: String? = nil) {
        self.name = name
        self.base = base
        self.copiedPaths = copiedPaths
        self.setupCommand = setupCommand
    }
}

/// A file or folder that could not be copied into a new workspace.
package struct FailedCopy: Sendable, Hashable {
    package var path: String
    package var reason: String

    package init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

/// How the setup command of a new workspace ended.
package enum SetupOutcome: Sendable, Hashable {
    /// The command ran; its status may still be non-zero.
    case finished(ProcessResult)
    /// The creating task was cancelled and the command was stopped.
    case cancelled
    /// The shell could not be started.
    case couldNotStart(reason: String)
}

/// A workspace that was just created.
///
/// Copy and setup problems are reported here: the worktree already exists by then,
/// and the caller has to know about it.
package struct CreatedWorkspace: Sendable, Hashable {
    package var workspace: Workspace
    /// Copied paths that were missing in the project and skipped.
    package var missingPaths: [String]
    /// Copied paths that exist but could not be copied.
    package var failedCopies: [FailedCopy]
    /// How the setup command ended, `nil` when there was none.
    package var setup: SetupOutcome?

    package init(
        workspace: Workspace,
        missingPaths: [String] = [],
        failedCopies: [FailedCopy] = [],
        setup: SetupOutcome? = nil
    ) {
        self.workspace = workspace
        self.missingPaths = missingPaths
        self.failedCopies = failedCopies
        self.setup = setup
    }
}

/// What happens to a workspace branch when its workspace is removed.
package enum BranchDeletion: Sendable, Hashable {
    case keep
    /// Deletes the branch only when it is merged (`branch -d`).
    case ifMerged
    /// Deletes the branch even with unmerged commits (`branch -D`).
    case force
}

/// Why a workspace operation failed.
package enum WorktreeError: Error, Sendable, Hashable {
    /// The project has no commits, so a worktree has nothing to check out.
    case needsFirstCommit
    case nameTaken(String)
    /// The folder is not a worktree of this project.
    case notAWorkspace(URL)
    case fileOperationFailed(path: String, reason: String)
    case git(GitError)
}

/// Creates, lists and removes workspaces: git worktrees inside the project folder.
package protocol WorktreeManager: Sendable {
    /// Returns the smallest `ws-N` not used by a folder, a branch or a worktree.
    func nextFreeName(in project: URL, layout: WorktreeLayout) async throws -> String

    /// Creates a worktree on a new branch, copies the chosen files and runs the setup command.
    ///
    /// The worktree folder is added to `.git/info/exclude` so it never shows up as untracked.
    /// Cancelling the task during setup stops the setup command and still returns the workspace.
    /// - Throws: `WorktreeError` when no worktree was created.
    func create(_ options: WorkspaceOptions, in project: URL, layout: WorktreeLayout) async throws -> CreatedWorkspace

    /// Returns the main checkout first, then every worktree.
    func workspaces(in project: URL) async throws -> [Workspace]

    /// Removes a workspace folder and, if asked, its branch.
    /// - Parameters:
    ///   - workspace: Folder of the worktree.
    ///   - branch: What to do with the workspace branch.
    ///   - force: Also removes a folder with uncommitted changes.
    ///   - project: Root of the main checkout.
    /// - Throws: `WorktreeError`; `.notAWorkspace` for the main checkout.
    func remove(_ workspace: URL, branch: BranchDeletion, force: Bool, in project: URL) async throws
}
