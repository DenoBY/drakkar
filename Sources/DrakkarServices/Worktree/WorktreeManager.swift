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

/// A workspace that was just created.
package struct CreatedWorkspace: Sendable, Hashable {
    package var workspace: Workspace
    /// Copied paths that were missing in the project and skipped.
    package var missingPaths: [String]
    /// Output of the setup command, `nil` when there was none; a failed setup does not undo the workspace.
    package var setup: ProcessResult?

    package init(workspace: Workspace, missingPaths: [String] = [], setup: ProcessResult? = nil) {
        self.workspace = workspace
        self.missingPaths = missingPaths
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
