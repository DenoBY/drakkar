import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// `WorkspaceMaker` of the host's own disk, on `git worktree`.
///
/// One maker serves the host's every client: its add gate lets one creation choose a name and a branch, give out
/// ports and add worktrees at a time, its ledger hands out the blocks of ports, and its markers are the one writer
/// of `drakkar.json`. Copying files runs outside the gate.
package struct DiskWorkspaceMaker: WorkspaceMaker {
    /// Hides the workspace root from Spotlight: agents' copies hold thousands of duplicate files.
    private static let noIndexFileName = ".metadata_never_index"

    let git: any GitClient
    let platform: any HostPlatform
    let agents: AgentRegistry
    let copier: WorkspaceFileCopier
    /// Lets one creation add its worktrees at a time, in the order they asked.
    ///
    /// Worktrees of a repository share its refs and `<common dir>/worktrees`: two adds at once can take
    /// the same name or trip over git's lock files.
    let addGate = TurnGate()
    /// Hands out the workspaces' blocks of ports, inside the add gate.
    let ports: PortLedger
    let markers: WorktreeMarkers
    /// Moves deleted worktrees aside for Undo.
    let trash: WorktreeTrash
    /// The teardowns Delete readied, kept where the repository cannot write: the purge runs only these.
    let teardowns: TrashTeardownLedger
    let numbers: WorkspaceNumbers
    /// The indexes of the host's language servers, which go with the folders they index; `nil` for a host that
    /// runs none.
    let languageServerIndexes: LanguageServerIndexes?
    /// Told of a project whose worktrees or markers it just changed on the disk, before it tells of them.
    let worktreesChanged: @Sendable (_ project: URL) async -> Void
    /// Reads the projects' workspace settings for the commands it runs and the workspaces it makes.
    let settingsFiles: any WorkspaceSettingsReading
    /// The setup and teardown commands running, which the engine's stop ends.
    let scripts = ScriptProcesses()

    /// Makes workspaces on the host's disk.
    ///
    /// - Parameters:
    ///   - platform: The machine: its programs, copies and log.
    ///   - agents: The agents whose files workspaces sync and whose copy folders git leaves out.
    ///   - ports: Hands out the workspaces' blocks of ports.
    ///   - trash: Moves deleted worktrees aside for Undo.
    ///   - teardowns: Keeps the teardowns Delete readied for the purge, in the host's data folder; `nil` keeps them
    ///     in memory only.
    ///   - languageServerIndexes: The indexes of the host's language servers, removed with the folders they index.
    ///   - worktreesChanged: Told of a project whose worktrees or markers it just changed on the disk, before it tells
    ///     of them: the host's lists read them now, so whoever learns of a new workspace or a marker's change finds it
    ///     in the list, however late the watches tell of the marker.
    ///   - settingsFiles: Reads the projects' workspace settings in place of the disk, such as a test's gate over it;
    ///     `nil` reads the disk.
    package init(
        platform: any HostPlatform,
        agents: AgentRegistry,
        ports: PortLedger = PortLedger(),
        trash: WorktreeTrash = WorktreeTrash(),
        teardowns: TrashTeardownLedger? = nil,
        languageServerIndexes: LanguageServerIndexes? = nil,
        worktreesChanged: @escaping @Sendable (_ project: URL) async -> Void = { _ in },
        settingsFiles: (any WorkspaceSettingsReading)? = nil
    ) {
        let git = CLIGitClient(runner: platform.processes, trash: { try platform.trash($0) }, log: platform.log)
        self.git = git
        self.platform = platform
        self.agents = agents
        self.ports = ports
        self.trash = trash
        self.teardowns = teardowns ?? TrashTeardownLedger(file: nil, log: platform.log)
        copier = WorkspaceFileCopier(git: git, agents: agents, platform: platform)
        markers = WorktreeMarkers(log: platform.log)
        numbers = WorkspaceNumbers(log: platform.log)
        self.languageServerIndexes = languageServerIndexes
        self.worktreesChanged = worktreesChanged
        self.settingsFiles = settingsFiles ?? WorkspaceSettingsDisk(log: platform.log)
    }

    package func layout(for project: URL, root: URL?, inRepositoryFolder: String, isRepository: Bool) async throws
        -> WorktreeLayout
    {
        let name = project.standardizedFileURL.lastPathComponent
        guard isRepository else {
            // Without a common dir the folder's own path keeps two roots named alike apart.
            let path = URL(filePath: resolvedPath(project), directoryHint: .isDirectory)
            return WorktreeLayout(root: root, inRepositoryFolder: inRepositoryFolder, repoName: name, commonDir: path)
        }
        let commonDir = try await gitCall { try await git.commonDir(in: project) }
        // Every project laid out counts: its workspaces may lie where no other project looks for blocks.
        await ports.remember([commonDir])
        let resolved = URL(filePath: resolvedPath(commonDir), directoryHint: .isDirectory)
        return WorktreeLayout(root: root, inRepositoryFolder: inRepositoryFolder, repoName: name, commonDir: resolved)
    }

    package func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        // Not while a worktree is being added: git fails to list one whose files it has not written yet.
        try await addGate.run { try await freeName(in: project, layout: layout, excluding: excluding) }
    }

    /// The next `ws-N`, above every one used, in `excluding` or ever handed out in the project's workspaces
    /// folder, read without the add gate: for callers inside it.
    func freeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        let used = try await usedNames(in: project, layout: layout).union(excluding)
        return numbers.next(after: used, in: [layout.workspacesFolder(project: project)])
    }

    // MARK: - Create

    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> PreparedWorkspace {
        guard try await gitCall({ try await git.hasCommits(in: project) }) else {
            throw WorktreeError.needsFirstCommit
        }
        try await excludeWorkspaceFolders(of: project, layout: layout)
        // Name, branch and the add in one turn: a creation alongside then sees this one's folder and branch.
        let (workspace, block) = try await addGate.run {
            try await addWorkspace(options, in: project, layout: layout)
        }
        await worktreesChanged(project)
        events(.added(workspace))
        return await prepare(
            workspace,
            ports: block,
            in: project,
            agentFilesBase: options.parent,
            preferences: preferences,
            progress: { events(.copied($0)) }
        )
    }

    /// Chooses the name, the branch and the ports and adds the worktree with its marker; nothing is copied.
    private func addWorkspace(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout
    ) async throws -> (Workspace, PortBlock?) {
        let name = try await chooseName(options.name, in: project, layout: layout)
        let branch = try await chooseBranch(options.branch, name: name, in: project)
        let path = layout.workspacesFolder(project: project).appending(path: name, directoryHint: .isDirectory)
        if let root = layout.root { try prepareRoot(root) }
        numbers.raise(to: name, in: layout.workspacesFolder(project: project))
        var marker = self.marker(
            name: name,
            branch: branch,
            base: options.base,
            project: project,
            parent: options.parent,
            parentBranch: options.parentBranch,
            task: options.task,
            createdBy: options.createdBy
        )
        marker.parentID = await markerID(of: options.parent)
        marker.paneID = options.paneID
        marker.sessionID = options.sessionID
        marker.ports = await allocatePorts(for: [project], layout: layout)
        do {
            try await addWorktree(at: path, project: project, marker: marker)
        } catch {
            // git may refuse after making the worktree, as when a post-checkout hook fails: it goes back too.
            // What can't be taken back stays an ordinary worktree, which the project's next refresh lists.
            if await holdsWorktree(at: path, on: branch, in: project) {
                _ = await rollBack([(project, path)], branch: branch, folder: path)
            }
            throw Self.worktreeError(error)
        }
        return (Workspace(name: name, path: path, branch: branch, isMain: false), marker.ports)
    }

    /// Adds the worktree on the marker's new branch from its base and leaves the marker; nothing is copied yet.
    ///
    /// - Throws: `WorktreeError`; when only the marker failed, the worktree is taken back first.
    func addWorktree(at path: URL, project: URL, marker: DrakkarWorktreeMarker) async throws {
        try await gitCall {
            try await git.addWorktree(at: path, newBranch: marker.branch, base: marker.base, in: project)
        }
        do {
            try await markers.write(marker, to: try await git.gitPath(DrakkarWorktreeMarker.fileName, in: path))
        } catch {
            // Without the marker a workspace under the root would look like someone else's worktree. The worktree
            // and its branch were made a moment ago and hold nothing yet; the marker error is the one to report.
            try? await git.removeWorktree(at: path, force: .none, in: project)
            try? await git.deleteBranch(marker.branch, force: true, in: project)
            throw Self.worktreeError(error)
        }
    }

    /// Returns the marker id of the workspace a new one is made from, so its child finds it by id; `nil`
    /// for the main checkout or a parent without a readable marker, whose children go by path alone.
    func markerID(of parent: URL?) async -> UUID? {
        guard let parent, let file = try? await git.gitPath(DrakkarWorktreeMarker.fileName, in: parent) else {
            return nil
        }
        // Without the id the child is matched by path; not worth failing for.
        return WorktreeMarkers.read(at: file, log: platform.log)?.id
    }

    /// Returns the marker of a new workspace of `project`, with a new id.
    func marker(
        name: String,
        branch: String,
        base: String,
        project: URL,
        groupID: UUID? = nil,
        parent: URL? = nil,
        parentBranch: String? = nil,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user
    ) -> DrakkarWorktreeMarker {
        DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: resolvedPath(project),
            name: name,
            branch: branch,
            base: base,
            parent: parent.map(resolvedPath),
            parentBranch: parentBranch,
            groupID: groupID,
            task: task,
            createdBy: createdBy
        )
    }

    /// The path of `url` with links resolved, named as the machine's apps name it, its trailing `/` kept: as
    /// markers name checkouts and layouts hash common dirs.
    func resolvedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        var resolved = platform.folderName(ofRealPath: PathKey.real(path))
        if path.hasSuffix("/"), !resolved.hasSuffix("/") { resolved += "/" }
        return resolved
    }

    package func changeMarker(of worktree: URL, _ change: MarkerChange) async throws {
        let file = try await git.gitPath(DrakkarWorktreeMarker.fileName, in: worktree)
        guard let marker = try await markers.update(at: file, { change.apply(to: &$0) }) else { return }
        await worktreesChanged(URL(filePath: marker.projectRoot, directoryHint: .isDirectory))
    }

    /// Copies the chosen files into a worktree that was just added and gives it its own copy of the synced files
    /// of `agentFilesBase` git ignores (``AgentFileCopies``) and the main checkout's `.drakkar/workspace/` when it
    /// lacks one.
    ///
    /// The files git sees of a copied line that waits for the user's Allow are not copied
    /// (``ProjectWorkspaceSettings/markedCopyLines(_:)``). The workspace exists by then: failures go into the
    /// result, never into a throw.
    func prepare(
        _ workspace: Workspace,
        ports: PortBlock?,
        groupPorts: PortBlock? = nil,
        in project: URL,
        agentFilesBase: URL? = nil,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async -> PreparedWorkspace {
        var prepared = PreparedWorkspace(workspace: workspace, ports: ports, groupPorts: groupPorts)
        let settings = await self.settings(of: project, preferences: preferences)
        let synced = settings.syncedRoots
        let copy = await copier.copy(
            settings.copy,
            from: project,
            to: workspace.path,
            synced: synced,
            marked: settings.markedCopyLines(preferences.pendingLines),
            progress: progress
        )
        // After the copy, so the files it copies, such as `.claude/settings.local.json`, stay the workspace's own.
        await provideAgentFiles(from: agentFilesBase ?? project, into: workspace.path, roots: synced)
        prepared.copied = copy.copied
        prepared.failedCopies = copy.failures
        // A `.drakkar/workspace/` the checkout lacks, such as one kept out of git, comes along; the branch's own
        // stays until a command needs the main checkout's scripts, so the new workspace starts clean.
        var info = stat()
        let folder = workspace.path.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory)
        if stat(folder.path(percentEncoded: false), &info) != 0 {
            prepared.failedCopies += await copyDrakkarFolder(from: project, to: workspace.path)
        }
        return prepared
    }

    /// Gives `folder` its own copy of the synced files of `base` (``AgentFileCopies``), recorded for the agent
    /// whose files they are (``AgentRegistry/fileSet(syncing:)``).
    func provideAgentFiles(from base: URL, into folder: URL, roots: [String]) async {
        guard let files = agents.fileSet(syncing: roots) else { return }
        await AgentFileCopies.provide(from: base, into: folder, roots: roots, files: files, platform: platform)
    }

    /// The workspace settings of `project`, its files read on this disk now.
    func settings(of project: URL, preferences: ProjectPreferences) async -> ProjectWorkspaceSettings {
        let files = await settingsFiles.files(of: project, copyListFiles: agents.copyListFiles)
        return ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents)
    }

    private func chooseName(_ chosen: String?, in project: URL, layout: WorktreeLayout) async throws -> String {
        guard let chosen else {
            return try await freeName(in: project, layout: layout, excluding: [])
        }
        guard !chosen.isEmpty, chosen != ".", chosen != "..", !chosen.contains("/") else {
            throw WorktreeError.fileOperationFailed(path: chosen, reason: "A workspace name is one folder name.")
        }
        guard try await !usedNames(in: project, layout: layout).contains(chosen) else {
            throw WorktreeError.nameTaken(chosen)
        }
        return chosen
    }

    func chooseBranch(_ chosen: String?, name: String, in project: URL) async throws -> String {
        let branch = chosen ?? name
        guard BranchName.isValid(branch) else {
            throw chosen == nil ? WorktreeError.nameTaken(name) : WorktreeError.invalidBranch(branch)
        }
        guard try await !gitCall({ try await git.branchExists(branch, in: project) }) else {
            throw chosen == nil ? WorktreeError.nameTaken(name) : WorktreeError.branchTaken(branch)
        }
        return branch
    }

    /// Creates the workspace root, hidden from Spotlight and kept out of backups.
    func prepareRoot(_ root: URL) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let noIndex = root.appending(path: Self.noIndexFileName)
            if !fileManager.fileExists(atPath: noIndex.path(percentEncoded: false)) {
                try AtomicFile.write(Data(), to: noIndex)
            }
            try platform.excludeFromBackup(root)
        } catch {
            throw WorktreeError.fileOperationFailed(
                path: root.path(percentEncoded: false),
                reason: ErrorText.of(error)
            )
        }
    }

    /// Returns the names a new `ws-N` must not take: folders in the workspace folders, the subagents'
    /// copies folder, worktrees and local branches.
    func usedNames(in project: URL, layout: WorktreeLayout) async throws -> Set<String> {
        var used = Set<String>()
        var folders = [project.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory)]
        if layout.root != nil {
            // Subagents' copies live in `<root>/<repo key>/agents` even before the folder exists.
            used.insert(WorktreeLocation.agentsFolder)
            folders.append(layout.workspacesFolder(project: project))
            // A new workspace would take the copies an earlier one of the name left in its agents' folder.
            used.formUnion(Self.agentsFoldersWithCopies(in: layout.workspacesFolder(project: project)))
        }
        if let root = layout.root {
            used.formUnion(trashedNames(in: layout.workspacesFolder(project: project), root: root))
        }
        for folder in folders {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) {
                used.formUnion(entries)
            }
        }
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        used.formUnion(worktrees.dropFirst().map(\.path.lastPathComponent))
        let refs = try await gitCall { try await git.refs(in: project) }
        used.formUnion(refs.filter { $0.kind == .local }.map(\.name))
        return used
    }

    /// Returns the names of the workspaces of `workspaces`, a folder right under the workspace `root`, that the
    /// root's trash holds: Undo brings each back to its own folder.
    func trashedNames(in workspaces: URL, root: URL) -> Set<String> {
        let trash = root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        let rootKey = PathKey.real(standardizing: root)
        var names = Set<String>()
        for record in WorktreeTrash.records(in: trash) {
            // A member of a workspace of several repositories was moved from `<workspaces>/<name>/<project>`.
            var folder = record.original
            while folder.pathComponents.count > 1 {
                let parent = folder.deletingLastPathComponent()
                if parent.lastPathComponent == workspaces.lastPathComponent,
                    PathKey.real(standardizing: parent.deletingLastPathComponent()) == rootKey
                {
                    names.insert(folder.lastPathComponent)
                    break
                }
                folder = parent
            }
        }
        return names
    }

    /// The names of the folders under `<workspaces>/agents` that hold anything but Finder's files.
    private static func agentsFoldersWithCopies(in workspaces: URL) -> [String] {
        let agents = workspaces.appending(path: WorktreeLocation.agentsFolder, directoryHint: .isDirectory)
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: agents.path(percentEncoded: false))) ?? []
        return names.filter { name in
            let folder = agents.appending(path: name).path(percentEncoded: false)
            let entries = try? files.contentsOfDirectory(atPath: folder)
            return entries?.contains { $0 != ".DS_Store" } ?? false
        }
    }

    /// True when git lists a worktree of `project` at `path` on `branch`: one a refused `worktree add` made.
    func holdsWorktree(at path: URL, on branch: String, in project: URL) async -> Bool {
        guard let listed = try? await git.worktrees(in: project) else { return false }
        // git prints `/private/var` where the path may say `/var`.
        let key = PathKey.real(standardizing: path)
        return listed.contains { PathKey.real(standardizing: $0.path) == key && $0.branch == branch }
    }

    func gitCall<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }

    static func worktreeError(_ error: any Error) -> WorktreeError {
        switch error {
        case let error as WorktreeError: error
        case let error as GitError: .git(error)
        default: .fileOperationFailed(path: "", reason: ErrorText.of(error))
        }
    }

    /// The text a failed step gives: git's message, or what the error says.
    static func reason(_ error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message, _): message
        case WorktreeError.git(.commandFailed(_, _, let message, _)): message
        default: ErrorText.of(error)
        }
    }
}
