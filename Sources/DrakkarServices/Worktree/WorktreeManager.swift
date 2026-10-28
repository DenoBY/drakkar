import DrakkarCore
import Foundation

/// Where one repository's workspaces live (Settings → Workspaces & Git → Location).
package struct WorktreeLayout: Sendable, Hashable {
    /// The workspace root, such as `~/.drakkar/worktrees`; `nil` keeps workspaces inside the repository.
    package var root: URL?
    /// The repository's folder under the root (`WorktreeLocation.repoKey`).
    package var repoKey: String
    /// The folder inside the repository with in-repository workspaces: new ones when `root` is `nil`,
    /// the ones older versions made otherwise.
    package var legacyFolder: String

    package init(root: URL?, repoKey: String, legacyFolder: String = Settings.oldDefaultWorktreesFolder) {
        self.root = root
        self.repoKey = repoKey
        self.legacyFolder = legacyFolder
    }

    /// Creates the layout `settings` choose for a repository.
    ///
    /// - Parameters:
    ///   - settings: The Location setting.
    ///   - repoName: The folder name of the main checkout.
    ///   - commonDir: The repository's common git directory, with symlinks resolved.
    ///   - home: The user's home folder, for a setting starting with `~/`.
    package init(settings: Settings, repoName: String, commonDir: URL, home: URL) {
        self.init(
            root: settings.worktreesRoot(home: home),
            repoKey: WorktreeLocation.repoKey(name: repoName, commonDir: commonDir),
            legacyFolder: settings.inRepositoryWorktreesFolder
        )
    }

    /// Returns the folder that holds the repository's new workspaces.
    package func workspacesFolder(project: URL) -> URL {
        guard let root else {
            return project.appending(path: legacyFolder, directoryHint: .isDirectory)
        }
        return root.appending(path: repoKey, directoryHint: .isDirectory)
    }

    /// Returns the folder of `project` that the root is, or lies in, when the Location points inside
    /// the repository; `nil` when the root is elsewhere or `nil`.
    ///
    /// - Parameter project: The main checkout's root.
    /// - Returns: The root relative to `project`, such as `wt`.
    package func rootFolder(inside project: URL) -> String? {
        guard let root else { return nil }
        let projectPath = Self.resolvedPath(project)
        let rootPath = Self.resolvedPath(root)
        guard rootPath.count > projectPath.count, rootPath.hasPrefix(projectPath) else { return nil }
        return String(rootPath.dropFirst(projectPath.count).dropLast())
    }

    /// The path of `url` with symlinks resolved and a trailing slash, for a folder that may not exist yet.
    private static func resolvedPath(_ url: URL) -> String {
        // Foundation resolves only paths that exist: the nearest existing folder is resolved and the
        // rest appended, and `/private` is dropped the same way whether the folder exists or not.
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path(percentEncoded: false)),
            existing.path(percentEncoded: false) != "/"
        {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var path = existing.resolvingSymlinksInPath().path(percentEncoded: false)
        for link in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(link) {
            path.removeFirst("/private".count)
        }
        if !path.hasSuffix("/") { path += "/" }
        return path + missing.map { $0 + "/" }.joined()
    }
}

/// What a new workspace starts from.
package struct WorkspaceOptions: Sendable, Hashable {
    /// Workspace folder name, `nil` for the next free `ws-N`.
    package var name: String?
    /// Commit or branch the workspace branch starts at.
    package var base: String
    /// The new branch, such as `feature/login` from `BranchName.compose`; `nil` names it after the folder.
    package var branch: String?
    /// The workspace this one is made from, `nil` for the main checkout; the marker keeps it.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?
    /// What the workspace is made to do, kept in the marker.
    package var task: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The pane (`DRAKKAR_AGENT_ID`) of the agent that asked, kept in the marker.
    package var paneID: String?
    /// The Claude Code session of the agent that asked, kept in the marker.
    package var sessionID: String?
    /// True for a trial workspace of `try_workspace_setup`, kept in the marker.
    package var setupTrial = false

    package init(
        name: String? = nil,
        base: String = "HEAD",
        branch: String? = nil,
        parent: URL? = nil,
        parentBranch: String? = nil,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        paneID: String? = nil,
        sessionID: String? = nil
    ) {
        self.name = name
        self.base = base
        self.branch = branch
        self.parent = parent
        self.parentBranch = parentBranch
        self.task = task
        self.createdBy = createdBy
        self.paneID = paneID
        self.sessionID = sessionID
    }
}

/// What a creation reports while it runs, off the main actor.
package struct CreationReports: Sendable {
    /// Called now and then while files are copied.
    package var progress: (@Sendable (CopyProgress) -> Void)?
    /// Called once with the workspace as soon as its worktree and marker are there, before anything
    /// is copied or run; not called when the creation fails before that.
    package var added: (@Sendable (Workspace) -> Void)?
    /// Called with the setup command right before it starts, after the files are copied; not called
    /// when there is none or it may not run.
    package var setupStarted: (@Sendable (String) -> Void)?

    package init(
        progress: (@Sendable (CopyProgress) -> Void)? = nil,
        added: (@Sendable (Workspace) -> Void)? = nil,
        setupStarted: (@Sendable (String) -> Void)? = nil
    ) {
        self.progress = progress
        self.added = added
        self.setupStarted = setupStarted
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

/// How far copying files into a new workspace has got.
package struct CopyProgress: Sendable, Hashable {
    /// Files copied so far, the ones inside copied folders included.
    package var files: Int
    /// Their size in bytes; clones on APFS take no space but count their size here.
    package var bytes: Int64

    package init(files: Int = 0, bytes: Int64 = 0) {
        self.files = files
        self.bytes = bytes
    }
}

/// Who wrote the commands "Run this setup?" asks about.
package enum SetupOrigin: Sendable, Hashable {
    /// The repository's `.drakkar/workspace.json`.
    case repository
    /// An agent saved them in Drakkar.
    case agent(AgentKind)
    /// They were moved from `.drakkar/workspace.json` to this Mac before the user approved them.
    case projectFile
    /// The user allowed them on this Mac, and the scripts in `.drakkar/` changed since.
    case thisMac
}

/// How a setup or teardown command ended.
package enum SetupOutcome: Sendable, Hashable {
    /// The command ran; its status may still be non-zero.
    case finished(ProcessResult)
    /// The task was cancelled and the command was stopped with its process group.
    ///
    /// `output` is what it printed until then, stdout then stderr.
    case cancelled(output: String = "")
    /// The command ran longer than it may and was stopped with its process group.
    case timedOut
    /// The shell could not be started.
    case couldNotStart(reason: String)
    /// A file of the workspace's `.drakkar/` was changed there and is not committed: the command would
    /// need the main checkout's over it, so it did not run and the file stays.
    case keptChanges(path: String)
    /// The command runs only once approved, such as one from the repository's `.drakkar/workspace.json`,
    /// and the user has not approved it; it did not run.
    ///
    /// Approving means adding `commands` to `ProjectPreferences.approvedCommands`.
    case needsApproval(command: String, commands: WorkspaceCommands, origin: SetupOrigin = .repository)

    /// True when the command ran and succeeded.
    package var succeeded: Bool {
        if case .finished(let result) = self {
            return result.succeeded
        }
        return false
    }
}

/// A workspace that was just created.
///
/// Copy and setup problems are reported here: the worktree already exists by then,
/// and the caller has to know about it.
package struct CreatedWorkspace: Sendable, Hashable {
    package var workspace: Workspace
    /// Copied paths that exist but could not be copied.
    package var failedCopies: [FailedCopy]
    /// What the copy did in the end.
    package var copied: CopyProgress
    /// How the setup command ended, `nil` when there was none.
    package var setup: SetupOutcome?
    /// The setup's run as the workspace run log keeps it, `nil` when there was none.
    package var setupRun: WorkspaceCommandRun?
    /// The workspace's block of ports, as its marker keeps it; `nil` when none was free.
    package var ports: PortBlock?

    package init(
        workspace: Workspace,
        failedCopies: [FailedCopy] = [],
        copied: CopyProgress = CopyProgress(),
        setup: SetupOutcome? = nil,
        setupRun: WorkspaceCommandRun? = nil,
        ports: PortBlock? = nil
    ) {
        self.workspace = workspace
        self.failedCopies = failedCopies
        self.copied = copied
        self.setup = setup
        self.setupRun = setupRun
        self.ports = ports
    }
}

/// A workspace's own `.drakkar/` that a teardown moved aside so the main checkout's scripts could run.
package struct SetAsideScripts: Sendable, Hashable {
    /// The first changed file, by path from the workspace root, such as `.drakkar/teardown.sh`.
    package var file: String
    /// Where the folder went, such as `.drakkar.kept`.
    package var folder: String
}

/// What happened to one step of a removal.
package struct RemovalStepResult: Sendable, Hashable {
    /// What the step came to.
    package enum Outcome: Sendable, Hashable {
        case done
        case failed(reason: String)
        /// The teardown command's outcome; anything but success counts as a failed step.
        case teardown(SetupOutcome)
        /// The teardown is readied and waits for the purge of the trashed folder.
        case teardownAtPurge
        /// The branch stays: it has commits that are not merged.
        case keptBranch(uniqueCommits: Int)
    }

    package var step: RemovalStep
    package var outcome: Outcome
    /// For a teardown: the workspace's own `.drakkar/` it moved aside first, `nil` when it moved none.
    package var setAside: SetAsideScripts?
    /// For a teardown that was to run: its run as the workspace run log keeps it.
    package var run: WorkspaceCommandRun?

    package init(
        step: RemovalStep,
        outcome: Outcome,
        setAside: SetAsideScripts? = nil,
        run: WorkspaceCommandRun? = nil
    ) {
        self.step = step
        self.outcome = outcome
        self.setAside = setAside
        self.run = run
    }

    /// True when the step did not do what it should have.
    package var failed: Bool {
        switch outcome {
        case .done, .keptBranch, .teardownAtPurge:
            false
        case .failed:
            true
        case .teardown(let setup):
            !setup.succeeded
        }
    }
}

/// What a removal did, for the notices after Delete.
package struct RemovalResult: Sendable, Hashable {
    /// The steps that ran, in order.
    package var steps: [RemovalStepResult]
    /// The steps left out because an earlier one failed and the plan stopped there.
    package var skipped: [RemovalStep]
    /// The worktrees moved into the trash, in the order they went; the others were erased.
    package var trashed: [TrashedWorktree]

    package init(steps: [RemovalStepResult] = [], skipped: [RemovalStep] = [], trashed: [TrashedWorktree] = []) {
        self.steps = steps
        self.skipped = skipped
        self.trashed = trashed
    }

    /// True when every step ran and none failed.
    package var completed: Bool {
        skipped.isEmpty && !steps.contains(where: \.failed)
    }

    /// True when the plan stopped before its end.
    package var stopped: Bool {
        !skipped.isEmpty
    }
}

/// Where a removal moves worktree folders instead of erasing them.
package struct TrashRequest: Sendable, Hashable {
    /// The workspace root, `nil` while workspaces live in the repository.
    package var root: URL?
    /// Groups everything one Delete trashes, so one Undo brings it all back.
    package var batch: UUID
    /// The branch the removed worktrees were merged into, when their branches go with `-D` because their
    /// tips were verified merged (a squash, a merge into a parent, Drakkar's own removal of a merged
    /// child): the purge deletes a branch only while this one still holds its tip.
    package var mergedInto: String?
    /// The folder whose HEAD `git branch -d` checks the branches against at the purge: the parent of
    /// agents' copies, which may be a workspace on another branch than the main checkout's. `nil`
    /// checks in the main checkout.
    package var branchCheckFolder: URL?

    /// The deleted workspace's name in Drakkar's tools, kept with its teardown for the run log; `nil` names it
    /// by its folder.
    package var workspaceName: String?

    package init(root: URL?, batch: UUID, mergedInto: String? = nil, branchCheckFolder: URL? = nil) {
        self.root = root
        self.batch = batch
        self.mergedInto = mergedInto
        self.branchCheckFolder = branchCheckFolder
    }
}

/// A trashed worktree Undo could not bring back.
package struct RestoreFailure: Sendable, Hashable {
    package var record: TrashedWorktree
    package var reason: String

    package init(record: TrashedWorktree, reason: String) {
        self.record = record
        self.reason = reason
    }
}

/// A trashed worktree the purge left, wholly or partly.
package struct PurgeFailure: Sendable, Hashable {
    /// The record as it stays, with ``TrashedWorktree/failedTeardown`` when its teardown failed.
    package var record: TrashedWorktree
    package var reason: String

    package init(record: TrashedWorktree, reason: String) {
        self.record = record
        self.reason = reason
    }
}

/// A teardown a purge ran in a trashed worktree.
package struct PurgedTeardown: Sendable, Hashable {
    /// The record with the teardown that ran, and with ``TrashedWorktree/failedTeardown`` when it failed.
    package var record: TrashedWorktree
    package var run: WorkspaceCommandRun

    package init(record: TrashedWorktree, run: WorkspaceCommandRun) {
        self.record = record
        self.run = run
    }
}

/// What a purge did.
package struct PurgeResult: Sendable, Hashable {
    /// The worktrees it left, wholly or partly, with why.
    package var failures: [PurgeFailure]
    /// The teardowns it ran, failed ones too.
    package var teardowns: [PurgedTeardown]
    /// The worktrees whose folder it erased, as they were handed to it; git's entry or the branch of one
    /// may have stayed (``failures``).
    package var erased: [TrashedWorktree]

    package init(failures: [PurgeFailure] = [], teardowns: [PurgedTeardown] = [], erased: [TrashedWorktree] = []) {
        self.failures = failures
        self.teardowns = teardowns
        self.erased = erased
    }
}

/// What a purge does with the teardown Delete readied for a trashed worktree.
package enum TeardownAtPurge: Sendable, Hashable {
    /// Runs it first, stopping it with its whole process group once it runs longer than `limit`; when it
    /// fails or is stopped so, the worktree stays in the trash, marked with the run.
    case run(limit: Duration)
    /// Erases the worktree without running it.
    case skip
}

/// Why a workspace operation failed.
package enum WorktreeError: Error, Sendable, Hashable {
    /// The project has no commits, so a worktree has nothing to check out.
    case needsFirstCommit
    case nameTaken(String)
    /// Git would not accept the name as a branch.
    case invalidBranch(String)
    /// A local branch with this name exists already.
    case branchTaken(String)
    /// The folder is not a worktree of this project.
    case notAWorkspace(URL)
    /// The agent copy at the URL did not get its links to the synced files: the linking script failed.
    case syncedFilesNotLinked(URL)
    case fileOperationFailed(path: String, reason: String)
    /// The Location setting keeps workspaces inside the repository, where the projects of a folder of
    /// several repositories cannot sit side by side.
    case needsWorkspaceRoot
    case git(GitError)
}

/// Creates, lists and removes workspaces: git worktrees under the workspace root or the project folder.
package protocol WorktreeManager: Sendable {
    /// Returns where the project's workspaces go with these settings.
    ///
    /// - Throws: `WorktreeError.git` when git cannot find the repository's common dir.
    func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout

    /// Returns the smallest `ws-N` not used by a folder, a branch or a worktree, nor in `excluding`.
    ///
    /// - Parameters:
    ///   - project: Root of the main checkout.
    ///   - layout: From `layout(for:settings:)`.
    ///   - excluding: Names already promised to workspaces being created, not on disk yet.
    /// - Returns: The name, such as `ws-3`.
    /// - Throws: `WorktreeError.git` when git cannot list the worktrees or branches.
    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String

    /// Creates a worktree on a new branch, copies the chosen files and runs the setup command.
    ///
    /// The folder is `<root>/<repo key>/<name>`, or `<project>/<legacy folder>/<name>` without a root;
    /// Drakkar's marker goes into its gitdir, with a block of ports no other workspace holds. Creations
    /// may run at once: only adding the worktree (shared refs, git's records and the ports) waits for
    /// the others; copy and setup run side by side.
    /// Copy list and setup come from the repository's
    /// `.drakkar/workspace.json` (setup only once approved), else from `preferences`. Cancelling the
    /// task during copy or setup stops it and still returns the workspace.
    ///
    /// - Parameters:
    ///   - options: Name, base and branch.
    ///   - project: Root of the main checkout.
    ///   - layout: From `layout(for:settings:)`.
    ///   - preferences: The project's own setup, copy list and approvals.
    ///   - progress: Called now and then while files are copied, off the main actor.
    /// - Returns: The workspace with what the copy and the setup did.
    /// - Throws: `WorktreeError` when no worktree was created.
    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace

    /// Creates a workspace as `create(_:in:layout:preferences:progress:)` does and says when its
    /// worktree is added, before anything is copied or run.
    ///
    /// - Parameters:
    ///   - options: Name, base and branch.
    ///   - project: Root of the main checkout.
    ///   - layout: From `layout(for:settings:)`.
    ///   - preferences: The project's own setup, copy list and approvals.
    ///   - reports: Copy progress, and the workspace as soon as its worktree and marker are there.
    /// - Returns: The workspace with what the copy and the setup did.
    /// - Throws: `WorktreeError` when no worktree was created.
    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        reports: CreationReports
    ) async throws -> CreatedWorkspace

    /// Runs the project's setup command in an existing workspace, such as after the user approved it.
    ///
    /// The name and the ports come from the workspace's marker, as they were given at creation.
    ///
    /// - Parameters:
    ///   - workspace: The workspace, or a project's worktree in a workspace of several repositories.
    ///   - project: Root of the main checkout.
    ///   - preferences: The project's setup command and approvals.
    ///   - projects: `$DRAKKAR_PROJECTS` of a workspace of several repositories, as its record names them
    ///     now; `nil` for any other workspace.
    /// - Returns: How the command ended, `nil` when the project has none.
    func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome?

    /// Runs the project's full setup command in an existing workspace, as
    /// `setup(_:in:preferences:projects:)` runs the setup: the same environment, `.drakkar/` and approval.
    ///
    /// - Returns: How the command ended, `nil` when the project has none.
    func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome?

    /// Returns the main checkout first, then every worktree.
    func workspaces(in project: URL) async throws -> [Workspace]

    /// Runs the steps of a `WorktreeRemovalPlan`.
    ///
    /// A failed step whose `continuesOnFailure` is false stops the rest. Teardown uses the same
    /// command source and approval as setup.
    ///
    /// With `trash`, each removed folder is renamed into the trash on its volume and its git entry
    /// stays, marked; the teardown, readied with the workspace's command, scripts and variables, and the
    /// deletion of its branch wait for ``purge(_:teardown:)``. A folder that cannot be renamed, such as one
    /// on another volume, is erased as without `trash`: its teardown runs right before.
    ///
    /// - Parameters:
    ///   - steps: The plan's steps, in order.
    ///   - project: Root of the main checkout.
    ///   - preferences: The project's teardown command and approvals.
    ///   - trash: Where folders go instead of being erased, `nil` to erase them.
    ///   - projects: `$DRAKKAR_PROJECTS` of the teardown in a workspace of several repositories, as its
    ///     record names them now; `nil` for any other workspace.
    /// - Returns: What each step did, what was skipped and what went to the trash.
    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult

    /// Moves trashed worktrees back to their paths, parents before the copies inside them, and
    /// reconnects them with `git worktree repair`.
    ///
    /// A worktree whose path is taken again stays in the trash.
    ///
    /// - Returns: The worktrees that did not come back, with why.
    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure]

    /// Erases trashed worktrees for good: the teardown Delete readied, in the trashed folder, then the
    /// folder, git's entry, then the branch as the Delete dialog chose (`-d` or `-D`), unless it got new
    /// commits since.
    ///
    /// A worktree whose path holds a worktree again is left alone. One whose teardown fails stays in the
    /// trash, its record marked with the run (``TrashedWorktree/failedTeardown``); one whose teardown was
    /// stopped stays unmarked, for the next purge.
    ///
    /// - Parameters:
    ///   - trashed: The worktrees to erase.
    ///   - teardown: Whether their teardowns run first.
    /// - Returns: What stayed, with why, and the teardowns that ran.
    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult

    /// Returns the trashed worktrees under the workspace root `settings` name and in the given
    /// repositories' own trash.
    func trashedWorktrees(settings: Settings, projects: [URL]) async -> [TrashedWorktree]

    // MARK: - Workspaces of a folder of several repositories

    /// Returns where the workspaces of a folder of several repositories go: `<location>/<root key>/`.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - isRepository: True when the folder is a repository itself: its key is then its own.
    ///   - settings: The Location setting.
    /// - Returns: The layout; its `workspacesFolder(project:)` of the root holds the workspaces' folders.
    /// - Throws: `WorktreeError.git` when git cannot find the root repository's common dir.
    func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout

    /// Returns the smallest `ws-N` free in every project of the folder and beside the folder's workspaces,
    /// and not in `excluding`.
    ///
    /// - Throws: `WorktreeError.git` when git cannot list a project's worktrees or branches.
    func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String

    /// Gives the folder of a workspace whose root is no repository its own copies of the root's files, as its
    /// creation does before it links the rest; after Undo of its Delete, which took them.
    ///
    /// The entries on the root's first level its copy list copies are cloned, those not in the folder yet, with
    /// their fingerprints in the folder's notes; its synced files get their own copy with a snapshot, which
    /// Merge carries back; `.drakkar/` comes as the root's. A line naming a path below the first level of an
    /// entry the folder links is not taken and comes back as a failure.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - folder: The workspace's folder.
    ///   - leaving: Folders never copied: every project of the root and the workspace location.
    ///   - preferences: The root's own, for its copy list.
    /// - Returns: What could not be copied.
    func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy]

    /// Creates a workspace of a folder of several repositories: its folder and a worktree of each chosen
    /// project on one new branch, all of them or none.
    ///
    /// The folder is `<location>/<root key>/<name>/`; a root that is a repository has its worktree there,
    /// every other project at `<folder>/<project>`. Every worktree is added first, the root's own first, each
    /// with Drakkar's marker carrying `options.id`, the workspace's block of ports (ten in a row for each
    /// project of the folder, chosen or not) and the project's ten by its place in the folder. When one fails,
    /// those already added go again with their branches, newest first; one that cannot stays as an ordinary
    /// workspace of its project. Only then does the folder get its own copies of the root's files (a root
    /// without git: what its copy list takes, ``provideRootFiles(_:into:leaving:preferences:)``; a root that
    /// is a repository: its agent files), the rest of the root's files outside the projects linked, and each
    /// project copied into and set up in its own folder by its own settings. The root's setup and teardown
    /// are its window's and do not run, nor does the copy list of a root that is a repository.
    ///
    /// - Parameters:
    ///   - options: The id, name, branch and chosen projects.
    ///   - progress: Called now and then while files are copied, with the total over all projects.
    ///   - added: Called once, off the main actor, with the folder as soon as every worktree is added.
    /// Each setup gets its project's ten as `PORT`, where the block starts and `$DRAKKAR_PROJECTS`, the
    /// chosen projects in the folder's order.
    ///
    /// - Returns: The name, branch, folder and ports, and what each copy and setup did.
    /// - Throws: `GroupCreationError` naming the project that refused and what the rollback left behind.
    func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup

    /// Adds a project to a workspace of a folder of several repositories: a worktree at
    /// `<folder>/<project>` on the workspace's branch, made from `project.base`, with ten ports of its own,
    /// then the project's copy and setup.
    ///
    /// The ten is the one at the project's place in the workspace's block when no project holds it, else
    /// another free ten of the block, else a new one outside it. A workspace made before such blocks shares
    /// its one block with the new project too.
    ///
    /// - Parameters:
    ///   - project: The project, its base and its own settings.
    ///   - group: The workspace.
    ///   - place: The project's place among the folder's projects, the root's own first.
    ///   - projects: `$DRAKKAR_PROJECTS` of its setup: the workspace's projects with this one.
    /// - Returns: The new worktree with what its copy and setup did.
    /// - Throws: `WorktreeError` when no worktree was added, `.branchTaken` when the project has the branch.
    func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace

    /// Writes the workspace of several repositories a worktree is a project of into its marker; a worktree
    /// without a marker is left alone.
    ///
    /// - Parameters:
    ///   - id: The workspace's id, `nil` to make it an ordinary workspace of its project.
    ///   - worktree: The worktree folder; it must exist, since git locates the gitdir from it.
    /// - Throws: `GitError` when git cannot locate the gitdir, `WorktreeError` when the marker cannot be written.
    func setGroupID(_ id: UUID?, of worktree: URL) async throws

    /// Writes a branch's new name into the marker of the worktree it was made for, after a rename.
    ///
    /// Only a marker that names `old` changes: a worktree made on another branch, or without a
    /// marker, is left alone.
    ///
    /// - Parameters:
    ///   - old: The name the branch had.
    ///   - branch: Its new name.
    ///   - worktree: The worktree folder; it must exist, since git locates the gitdir from it.
    /// - Throws: `GitError` when git cannot locate the gitdir, `WorktreeError` when the marker cannot be written.
    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws

    /// Writes the pane and the session of the agent that asked for a child workspace into its marker, once
    /// that agent is on another session; a worktree without a marker is left alone.
    ///
    /// - Parameters:
    ///   - paneID: The agent's pane (`DRAKKAR_AGENT_ID`).
    ///   - sessionID: The agent's session now.
    ///   - worktree: The worktree folder; it must exist, since git locates the gitdir from it.
    /// - Throws: `GitError` when git cannot locate the gitdir, `WorktreeError` when the marker cannot be written.
    func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws

    // MARK: - Folders of workspaces of several repositories

    /// Returns the names of the entries of the folder of several repositories `root` that a workspace's
    /// folder links to, sorted: those no project holds; of a root that is a repository, only those git
    /// ignores there, the others are its work, which no workspace takes; of a root without git, those its copy
    /// list does not take (``provideRootFiles(_:into:leaving:preferences:)``).
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - leaving: Folders never linked: every project of the root and the workspace location.
    ///   - preferences: The root's own, for the copy list of a root without git.
    /// - Returns: The entries' names, sorted.
    /// - Throws: The error of reading `root`, `WorktreeError.git` when git cannot tell what it ignores.
    func rootFileNames(_ root: URL, leaving: [URL], preferences: ProjectPreferences) async throws -> [String]

    /// Links each entry ``rootFileNames(_:leaving:preferences:)`` names that `folder` lacks into it, by the same
    /// name; makes `folder` first when it is gone.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - folder: A workspace's folder.
    ///   - leaving: Folders never linked: every project of the root and the workspace location.
    ///   - preferences: The root's own, for the copy list of a root without git.
    /// - Returns: The names that could not be linked, with why.
    /// - Throws: When `folder` cannot be made or the names cannot be read.
    func linkRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async throws -> [FailedCopy]

    /// Removes the links to the files of `root` that ``linkRootFiles(_:into:leaving:preferences:)`` made in
    /// `folder`, and nothing else.
    ///
    /// - Throws: The error of reading `folder`, or the first of removing a link; the others go all the same.
    func unlinkRootFiles(_ root: URL, in folder: URL) async throws

    /// Returns those of `paths`, relative to `folder`, that are links to the files of `root` Drakkar made: no
    /// one's work.
    func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String>

    /// Returns the names in the folder of a workspace of several repositories, sorted, links to the files of
    /// `root` left out; none when the folder is gone.
    ///
    /// - Throws: The error of reading `folder`.
    func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String]

    /// Returns the names of the entries of its root that the folder of a workspace whose root is no repository
    /// took as copies and still holds as they were copied; an edited one is someone's work.
    func unchangedRootCopies(in folder: URL) async -> [String]

    /// Removes from the folder of a workspace whose root is no repository what Drakkar put there, before the
    /// folder goes: the synced files at `roots`, the root's entries it copied and the `.drakkar/` it copied,
    /// each when unchanged, then its notes.
    ///
    /// - Parameters:
    ///   - folder: The workspace's folder.
    ///   - roots: The synced roots its record took; empty when they hold edits not carried, which stay.
    /// - Throws: The first error of removing one; the others go all the same.
    func removeOwnRootCopies(in folder: URL, roots: [String]) async throws

    /// Removes the folder of a workspace whose root is no repository when nothing but Finder's file is left in
    /// it.
    ///
    /// - Returns: True when the folder is gone.
    /// - Throws: The error of reading or removing it.
    func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool

    /// Returns the projects' copies in the folder of a subagent's copy of a workspace of several repositories:
    /// the folder itself when it is a git work tree, then each folder on its first level that is one.
    func groupCopyProjects(in folder: URL) async -> [URL]

    /// Removes the folder of a subagent's copy of a workspace of several repositories whose projects' copies
    /// are gone, when nothing but links is left in it.
    ///
    /// - Returns: False when it holds anything else, which keeps it; true when it is gone.
    /// - Throws: The error of removing a link or the folder.
    func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool

    // MARK: - Ports

    /// Gives each workspace whose marker has no block of ports one and writes it into the marker.
    ///
    /// For workspaces made before ports; they keep the block from then on. A worktree without a marker
    /// is left alone. Runs in turn with creations, so no two workspaces get the same block.
    ///
    /// - Parameters:
    ///   - worktrees: The workspaces' folders.
    ///   - project: Root of the main checkout.
    ///   - layout: From `layout(for:settings:)`.
    /// - Returns: The blocks given, by worktree; one that already had a block is not in it.
    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock]
}

extension WorktreeManager {
    package func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy] { [] }

    /// Creates the workspace and says it was added once all of it is done: for managers that add,
    /// copy and set up in one step.
    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        reports: CreationReports
    ) async throws -> CreatedWorkspace {
        let created = try await create(
            options,
            in: project,
            layout: layout,
            preferences: preferences,
            progress: reports.progress
        )
        reports.added?(created.workspace)
        return created
    }

    /// Makes no workspace of several repositories: for managers that only make workspaces of one.
    package func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout {
        try await layout(for: root, settings: settings)
    }

    /// Names the first `ws-N`: for managers that only make workspaces of one repository.
    package func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        "\(WorkspaceEnvironment.namePrefix)1"
    }

    /// Refuses: for managers that only make workspaces of one repository.
    package func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup {
        throw GroupCreationError(project: options.root, error: .needsWorkspaceRoot)
    }

    /// Refuses: for managers that only make workspaces of one repository.
    package func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace {
        throw WorktreeError.needsWorkspaceRoot
    }

    /// Keeps no group: for managers whose workspaces have no markers.
    package func setGroupID(_ id: UUID?, of worktree: URL) async throws {}

    /// Names nothing: for managers that make no workspace of several repositories.
    package func rootFileNames(_ root: URL, leaving: [URL], preferences: ProjectPreferences) async throws
        -> [String]
    { [] }

    /// Links nothing: for managers that make no workspace of several repositories.
    package func linkRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async throws -> [FailedCopy] { [] }

    /// Has no links to remove: for managers that make no workspace of several repositories.
    package func unlinkRootFiles(_ root: URL, in folder: URL) async throws {}

    /// Has no links: for managers that make no workspace of several repositories.
    package func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> { [] }

    /// Lists nothing: for managers that make no workspace of several repositories.
    package func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] { [] }

    /// Has no copies: for managers that make no workspace of several repositories.
    package func unchangedRootCopies(in folder: URL) async -> [String] { [] }

    /// Has no copies to remove: for managers that make no workspace of several repositories.
    package func removeOwnRootCopies(in folder: URL, roots: [String]) async throws {}

    /// Keeps the folder: for managers that make no workspace of several repositories.
    package func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool { false }

    /// Lists no copy: for managers that make no workspace of several repositories.
    package func groupCopyProjects(in folder: URL) async -> [URL] { [] }

    /// Keeps the folder: for managers that make no workspace of several repositories.
    package func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool { false }

    /// Gives no ports: for managers whose workspaces have no markers.
    package func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        [:]
    }

    /// Returns the smallest `ws-N` not used by a folder, a branch or a worktree.
    package func nextFreeName(in project: URL, layout: WorktreeLayout) async throws -> String {
        try await nextFreeName(in: project, layout: layout, excluding: [])
    }
}
