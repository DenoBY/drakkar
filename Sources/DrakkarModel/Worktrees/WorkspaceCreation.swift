#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where one repository's workspaces live (Settings → Workspaces & Git → Location), as ready paths.
package struct WorktreeLayout: Sendable, Hashable, Codable {
    /// The workspace root, such as `~/.drakkar/worktrees`; `nil` keeps workspaces inside the repository.
    package var root: URL?
    /// The repository's folder under the root (`WorktreeLocation.repoKey`).
    package var repoKey: String
    /// The folder inside the repository with in-repository workspaces: new ones when `root` is `nil`,
    /// the ones older versions made otherwise.
    package var inRepositoryFolder: String

    // The data files keep the folder under its former name.
    private enum CodingKeys: String, CodingKey {
        case root, repoKey
        case inRepositoryFolder = "legacyFolder"
    }

    package init(
        root: URL?,
        repoKey: String,
        inRepositoryFolder: String = WorktreeLocation.inRepositoryDefaultFolder
    ) {
        self.root = root
        self.repoKey = repoKey
        self.inRepositoryFolder = inRepositoryFolder
    }

    /// Creates the layout of a repository.
    ///
    /// - Parameters:
    ///   - root: The workspace root, `nil` for workspaces inside the repository.
    ///   - inRepositoryFolder: The folder inside the repository with in-repository workspaces.
    ///   - repoName: The folder name of the main checkout.
    ///   - commonDir: The repository's common git directory, with symlinks resolved.
    package init(root: URL?, inRepositoryFolder: String, repoName: String, commonDir: URL) {
        self.init(
            root: root,
            repoKey: WorktreeLocation.repoKey(name: repoName, commonDir: commonDir),
            inRepositoryFolder: inRepositoryFolder
        )
    }

    /// Returns the folder that holds the repository's new workspaces.
    package func workspacesFolder(project: URL) -> URL {
        guard let root else {
            return project.appending(path: inRepositoryFolder, directoryHint: .isDirectory)
        }
        return root.appending(path: repoKey, directoryHint: .isDirectory)
    }

    /// Returns the folder of `project` the root is, or lies in, when the Location points inside the repository; `nil`
    /// when the root is elsewhere or `nil`.
    ///
    /// Both paths are compared with their links followed, as far as they exist: the root may not be made yet.
    ///
    /// - Parameter project: The main checkout's root.
    /// - Returns: The root relative to `project`, such as `wt`.
    package func rootFolder(inside project: URL) -> String? {
        guard let root else { return nil }
        let projectPath = PathKey.canonicalOfExistingPart(project.standardizedFileURL)
        let rootPath = PathKey.canonicalOfExistingPart(root.standardizedFileURL)
        guard PathKey.isStrictlyInside(rootPath, projectPath),
            var folder = PathKey.relative(rootPath, to: projectPath)
        else { return nil }
        while folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }
}

/// What a new workspace starts from.
package struct WorkspaceOptions: Sendable, Hashable, Codable {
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

/// A file or folder that could not be copied into a new workspace.
package struct FailedCopy: Sendable, Hashable, Codable {
    package var path: String
    package var reason: String

    package init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

/// How far copying files into a new workspace has got.
package struct CopyProgress: Sendable, Hashable, Codable {
    /// Files copied so far, the ones inside copied folders included.
    package var files: Int
    /// Their size in bytes; clones on APFS take no space but count their size here.
    package var bytes: Int64

    package init(files: Int = 0, bytes: Int64 = 0) {
        self.files = files
        self.bytes = bytes
    }

    /// The progress of a copy that comes after one that copied `self`.
    package func adding(_ other: CopyProgress) -> CopyProgress {
        CopyProgress(files: files + other.files, bytes: bytes + other.bytes)
    }
}

/// A call to a machine that failed for the machine, not for what was asked: its host was not reached, or its answer
/// did not come.
package protocol MachineCallFailure: Error {
    /// True when the call never reached the machine, which then did nothing.
    var notReached: Bool { get }
}

/// Why a workspace operation failed.
package enum WorktreeError: Error, Sendable, Hashable, Codable {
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
    /// The machine's host gave no answer: it was not reached, so nothing was made, or the answer was cut, so what was
    /// made is not known.
    case unanswered(mayHaveRun: Bool)
}

extension WorktreeError: UserFacingError {
    package var sentence: String {
        switch self {
        case .needsFirstCommit: "The repository has no commits yet."
        case .nameTaken(let name): "A workspace named \(name) exists already."
        case .invalidBranch(let branch): "\(branch) is not a usable branch name."
        case .branchTaken(let branch): "A branch named \(branch) exists already."
        case .notAWorkspace(let folder): "\(folder.lastPathComponent) is not a workspace of this project."
        case .syncedFilesNotLinked(let folder): "The synced files were not linked into \(folder.lastPathComponent)."
        case .fileOperationFailed(let path, let reason): path.isEmpty ? reason : "\(path): \(reason)"
        case .needsWorkspaceRoot:
            "Workspaces of several projects go in the workspace Location, which is inside the repository now."
        case .git(let error): error.sentence
        case .unanswered(let mayHaveRun):
            mayHaveRun ? "Its machine did not say how it went." : "Not connected to its machine."
        }
    }
}

/// A workspace whose worktree and marker were just made and whose files were copied; its setup has not run.
///
/// The worktree exists by then: what failed to copy is told here, never thrown.
package struct PreparedWorkspace: Sendable, Hashable, Codable {
    package var workspace: Workspace
    /// The workspace's block of ports, as its marker keeps it; `nil` when none was free.
    package var ports: PortBlock?
    /// The block of the workspace of several repositories it is a project of, as its marker keeps it.
    package var groupPorts: PortBlock?
    /// What the copy did in the end.
    package var copied: CopyProgress
    /// Copied paths that exist but could not be copied.
    package var failedCopies: [FailedCopy]

    package init(
        workspace: Workspace,
        ports: PortBlock? = nil,
        groupPorts: PortBlock? = nil,
        copied: CopyProgress = CopyProgress(),
        failedCopies: [FailedCopy] = []
    ) {
        self.workspace = workspace
        self.ports = ports
        self.groupPorts = groupPorts
        self.copied = copied
        self.failedCopies = failedCopies
    }
}

/// What a creation of one workspace tells while it runs.
package enum WorkspaceCreationEvent: Sendable, Hashable, Codable {
    /// The worktree and its marker are there, before anything is copied; not told when the creation fails
    /// before that.
    case added(Workspace)
    /// How far the copy has got, at most every 100 ms.
    case copied(CopyProgress)
    /// The setup command is about to start, once nothing keeps it from running; told only by a creation that sets the
    /// workspace up too (``WorkspaceMaker/createAndSetUp(_:in:layout:preferences:events:)``).
    case setupStarted(command: String)
}

/// A workspace its machine made and, when asked to, set up right after.
///
/// Coded as a ``PreparedWorkspace`` with a `setup` key beside its own: the answer of a machine that sets nothing up
/// reads as one without it.
package struct MadeWorkspace: Sendable, Hashable {
    package var prepared: PreparedWorkspace
    /// The setup the machine ran, `nil` when it ran none: the caller then runs it.
    package var setup: MadeSetup?

    package init(prepared: PreparedWorkspace, setup: MadeSetup? = nil) {
        self.prepared = prepared
        self.setup = setup
    }
}

extension MadeWorkspace: Codable {
    private enum CodingKeys: String, CodingKey {
        case setup
    }

    package init(from decoder: any Decoder) throws {
        prepared = try PreparedWorkspace(from: decoder)
        setup = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(MadeSetup.self, forKey: .setup)
    }

    package func encode(to encoder: any Encoder) throws {
        try prepared.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(setup, forKey: .setup)
    }
}

/// The setup a machine ran right after it made a workspace.
package struct MadeSetup: Sendable, Hashable, Codable {
    /// How it ended and its run, `nil` when the project has no setup.
    package var ran: RanScript?

    package init(ran: RanScript?) {
        self.ran = ran
    }
}

/// One project of a workspace of a folder of several repositories.
package struct GroupProjectOptions: Sendable, Hashable, Codable {
    /// Root of the project's main checkout: the folder itself or a repository on its first level.
    package var project: URL
    /// The project's layout, from its machine.
    package var layout: WorktreeLayout
    /// Branch or commit the project's branch starts at.
    package var base: String
    /// The project's own setup, copy list and approvals.
    package var preferences: ProjectPreferences
    /// The worktree of this project the member is made from, `nil` for the main checkout.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?

    package init(
        project: URL,
        layout: WorktreeLayout,
        base: String,
        preferences: ProjectPreferences,
        parent: URL? = nil,
        parentBranch: String? = nil
    ) {
        self.project = project
        self.layout = layout
        self.base = base
        self.preferences = preferences
        self.parent = parent
        self.parentBranch = parentBranch
    }
}

/// What a workspace of a folder of several repositories starts from.
package struct GroupWorkspaceOptions: Sendable, Hashable, Codable {
    /// The id the members' markers carry; the `WorkspaceGroup` keeps the same one.
    package var id: UUID
    /// The folder name, `nil` for the next `ws-N` free in every project.
    package var name: String?
    /// The branch made in every chosen project, such as `feature/login`; `nil` names it after the folder.
    package var branch: String?
    /// The folder of several repositories.
    package var root: URL
    /// The folder's layout, from its machine: where the workspace's folder goes.
    package var layout: WorktreeLayout
    /// The root's own preferences, for the agent files it syncs: its setup, teardown and copy list are its
    /// window's and never run for a workspace.
    package var rootPreferences: ProjectPreferences
    /// The chosen projects; the root's own, when it is a repository, has `project` equal to `root`.
    package var projects: [GroupProjectOptions]
    /// Every project of the folder, chosen or not: none is linked from the root, and a name is free in all.
    package var allProjects: [URL]
    /// What the workspace is made to do, kept in every member's marker.
    package var task: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The pane (`DRAKKAR_AGENT_ID`) of the agent that asked, kept in every member's marker.
    package var paneID: String?
    /// The Claude Code session of the agent that asked, kept in every member's marker.
    package var sessionID: String?

    package init(
        id: UUID = UUID(),
        name: String? = nil,
        branch: String? = nil,
        root: URL,
        layout: WorktreeLayout,
        rootPreferences: ProjectPreferences,
        projects: [GroupProjectOptions],
        allProjects: [URL],
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        paneID: String? = nil,
        sessionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.root = root
        self.layout = layout
        self.rootPreferences = rootPreferences
        self.projects = projects
        self.allProjects = allProjects
        self.task = task
        self.createdBy = createdBy
        self.paneID = paneID
        self.sessionID = sessionID
    }

    /// The chosen projects in the order their worktrees are added: the root's own first, as the others go
    /// inside its folder.
    package var orderedProjects: [GroupProjectOptions] {
        let rootKey = WorktreeGroupPath.key(root)
        return projects.filter { WorktreeGroupPath.key($0.project) == rootKey }
            + projects.filter { WorktreeGroupPath.key($0.project) != rootKey }
    }
}

/// A workspace of a folder of several repositories whose worktrees were just made and whose files were copied;
/// no setup has run.
package struct PreparedGroup: Sendable, Hashable, Codable {
    package var name: String
    package var branch: String
    /// The workspace's folder, where its agent runs.
    package var folder: URL
    /// The workspace's block of ports, ten for each project of the folder, as the projects' markers keep it;
    /// `nil` when none was free.
    package var ports: PortBlock?
    /// The workspace's folder, with the root's files that failed to come along.
    package var root: PreparedWorkspace
    /// Every chosen project but the root's own, with its ten ports and what its copy did, in the order added.
    package var members: [PreparedWorkspace]

    package init(
        name: String,
        branch: String,
        folder: URL,
        ports: PortBlock?,
        root: PreparedWorkspace,
        members: [PreparedWorkspace]
    ) {
        self.name = name
        self.branch = branch
        self.folder = folder
        self.ports = ports
        self.root = root
        self.members = members
    }
}

/// What a creation of a workspace of several repositories tells while it runs.
package enum GroupCreationEvent: Sendable, Hashable, Codable {
    /// Every chosen project's worktree is there, in the workspace's folder, before anything is copied.
    case added(folder: URL)
    /// How far the copies of all its projects have got, at most every 100 ms.
    case copied(CopyProgress)
}

/// Something a failed creation across several repositories made and could not take back.
package struct RollbackFailure: Sendable, Hashable, Codable {
    /// Root of the project it is in.
    package var project: URL
    /// The worktree that stays, as an ordinary workspace; `nil` when only the branch stays.
    package var worktree: URL?
    package var branch: String
    /// Git's message.
    package var reason: String

    package init(project: URL, worktree: URL?, branch: String, reason: String) {
        self.project = project
        self.worktree = worktree
        self.branch = branch
        self.reason = reason
    }
}

/// Why a workspace of a folder of several repositories was not created.
package struct GroupCreationError: Error, Sendable, Hashable, Codable {
    /// Root of the project that refused, or the folder of several itself.
    package var project: URL
    package var error: WorktreeError
    /// What was made in the other projects and could not be removed again; empty when nothing is left.
    package var leftBehind: [RollbackFailure]

    package init(project: URL, error: WorktreeError, leftBehind: [RollbackFailure] = []) {
        self.project = project
        self.error = error
        self.leftBehind = leftBehind
    }
}

/// Paths of a workspace's folder compared as folders.
package enum WorktreeGroupPath {
    /// The standardized path with a trailing `/`.
    package static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }
}

/// A change of a worktree's marker that leaves the rest of it as it is on disk.
package enum MarkerChange: Sendable, Hashable, Codable {
    /// The branch, when the marker still names `from`.
    case branch(from: String, to: String)
    /// The agent that waits for the workspace and gets its report.
    case requester(paneID: String, sessionID: String)
    /// The workspace of several repositories the worktree is a project of, `nil` for none.
    case group(UUID?)
    /// The worktree came back from the trash.
    case cameBackFromTrash

    /// Applies the change to `marker`.
    package func apply(to marker: inout DrakkarWorktreeMarker) {
        switch self {
        case .branch(let from, let to):
            if marker.branch == from { marker.branch = to }
        case .requester(let paneID, let sessionID):
            marker.paneID = paneID
            marker.sessionID = sessionID
        case .group(let id):
            marker.groupID = id
        case .cameBackFromTrash:
            marker.cameBackFromTrash = true
        }
    }
}

/// Makes the workspaces of a machine's projects on its disk.
///
/// The worktree with Drakkar's marker, its name and branch, the block of ports it holds and the files a new one
/// copies: the machine's host is the one place that adds them, gives out ports and writes markers, so creations at
/// once never take the same name or block.
package protocol WorkspaceMaker: Sendable {
    /// Returns where the workspaces of `project` live, and counts its workspaces' blocks of ports from now on.
    ///
    /// - Parameters:
    ///   - project: The main checkout, or the folder of several repositories.
    ///   - root: The workspace root the Location setting names, `nil` for workspaces inside the repository.
    ///   - inRepositoryFolder: The folder inside the repository with in-repository workspaces.
    ///   - isRepository: False for a folder of several repositories that is no repository: its own path keeps
    ///     two folders named alike apart.
    /// - Returns: The layout.
    /// - Throws: `WorktreeError.git` when git cannot find the repository.
    func layout(for project: URL, root: URL?, inRepositoryFolder: String, isRepository: Bool) async throws
        -> WorktreeLayout

    /// Returns the first `ws-N` that no folder, worktree or branch of `project` uses and `excluding` lacks.
    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String

    /// Returns the first `ws-N` free in every project of a folder of several repositories.
    func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String

    /// Adds a workspace's worktree with its marker and block of ports and copies its files in; runs no setup.
    ///
    /// - Parameters:
    ///   - options: Name, branch, base and who asked.
    ///   - project: Root of the main checkout.
    ///   - layout: From ``layout(for:root:inRepositoryFolder:isRepository:)``.
    ///   - preferences: The project's copy list and approvals.
    ///   - events: Told once the worktree is there and while files are copied.
    /// - Returns: The workspace, its ports and what its copy did.
    /// - Throws: `WorktreeError` when no worktree was made; one that was is taken back first.
    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> PreparedWorkspace

    /// Adds a workspace as ``create(_:in:layout:preferences:events:)`` does, then runs its setup with the variables of
    /// a workspace just made, as one change on the machine: a caller that loses the machine midway still learns how
    /// the setup went.
    ///
    /// Cancelling the caller stops only the setup, which then ends `.cancelled`; the creation goes on. `events` also
    /// gets `.setupStarted` right before the setup command starts.
    ///
    /// - Returns: The workspace, with its setup unless the machine ran none: the caller then runs it.
    /// - Throws: As `create`.
    func createAndSetUp(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> MadeWorkspace

    /// Adds the worktrees of a workspace of a folder of several repositories, the root's own first, and gives
    /// its folder the root's files; runs no setup.
    ///
    /// - Throws: `GroupCreationError` when no workspace was made: the worktrees already added are taken back,
    ///   and what stays is told.
    func createGroup(
        _ options: GroupWorkspaceOptions,
        events: @escaping @Sendable (GroupCreationEvent) -> Void
    ) async throws(GroupCreationError) -> PreparedGroup

    /// Adds a project's worktree to a workspace of several repositories, on its branch, with its ten ports of the
    /// workspace's block, and copies its files; runs no setup.
    ///
    /// - Parameters:
    ///   - project: The project and its layout.
    ///   - group: The workspace.
    ///   - place: The project's place in the folder, which picks its ten of the block when free.
    /// - Returns: The project's worktree, its ten ports and the workspace's block.
    /// - Throws: `WorktreeError` when no worktree was made.
    func addGroupProject(_ project: GroupProjectOptions, to group: WorkspaceGroup, place: Int) async throws
        -> PreparedWorkspace

    /// Adds a project's worktree as ``addGroupProject(_:to:place:)`` does, then runs its setup with the variables of
    /// a project just added, as one change on the machine: a caller that loses the machine midway still learns how the
    /// setup went.
    ///
    /// Cancelling the caller stops only the setup, which then ends `.cancelled`; the add goes on. `projects` are the
    /// workspace's projects with this one, for `$DRAKKAR_PROJECTS`.
    ///
    /// - Returns: The project's worktree, with its setup unless the machine ran none: the caller then runs it.
    /// - Throws: As `addGroupProject`.
    func addGroupProjectAndSetUp(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> MadeWorkspace

    /// Gives a block of ports to each of `worktrees` whose marker has none, in order, until none is free.
    ///
    /// - Returns: The blocks given, by worktree.
    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock]

    /// Changes the marker of a worktree; a worktree without a marker is left alone.
    ///
    /// - Throws: `GitError` when git cannot locate the gitdir, `WorktreeError.fileOperationFailed` when the
    ///   marker cannot be written.
    func changeMarker(of worktree: URL, _ change: MarkerChange) async throws

    /// Gives the folder of a workspace of several repositories what the root's copy list takes and the root's
    /// synced files and `.drakkar/workspace/` as its own copies.
    ///
    /// - Returns: What could not be copied.
    func provideRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences) async
        -> [FailedCopy]

    /// Returns the lines of a copy list a folder of several repositories without git would refuse: those naming a
    /// path below the first level of an entry its workspaces link; none when the folder cannot be read.
    ///
    /// - Parameters:
    ///   - root: The folder.
    ///   - projects: Its projects, never linked.
    ///   - copy: The copied lines of the list to check.
    ///   - sync: Its synced lines.
    ///   - removedPresets: The presets it removed.
    /// - Returns: The refused lines, as the list writes them.
    func refusedRootCopies(of root: URL, projects: [URL], copy: [String], sync: [String], removedPresets: [String])
        async -> [String]

    /// Links into the folder of a workspace of several repositories each entry of the root no project holds and it
    /// does not take as its own.
    ///
    /// - Returns: The names that could not be linked.
    /// - Throws: When the folder or the root cannot be read.
    func linkRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences) async throws
        -> [FailedCopy]
}

extension WorkspaceMaker {
    /// Adds the workspace and runs no setup: the caller runs it.
    package func createAndSetUp(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> MadeWorkspace {
        MadeWorkspace(
            prepared: try await create(options, in: project, layout: layout, preferences: preferences, events: events)
        )
    }

    /// Adds the project's worktree and runs no setup: the caller runs it.
    package func addGroupProjectAndSetUp(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> MadeWorkspace {
        MadeWorkspace(prepared: try await addGroupProject(project, to: group, place: place))
    }
}

extension GroupCreationError: UserFacingError {
    package var sentence: String { error.sentence }
}
