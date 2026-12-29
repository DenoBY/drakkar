import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The host's lists of its projects' workspaces: `workspace.list` reads one from the disk, and from then on the host
/// follows the project's worktrees in git and its workspaces folder, reads the list again when they change and tells
/// each workspace that came, changed or went.
///
/// A project is known by `workspace.layout`, which says where its workspaces live; the list of one never laid out
/// is refused. What the host sees on its disk is told without an origin, so every client reads the list again; what
/// a call's read found is told with the caller's. The host follows a project while a client that listed it has it
/// open: `workspace.unfollow` of the last one, or its connection's end, stops the watches.
actor WorkspaceLists {
    /// A change of a list, for the topic `workspaces`.
    struct News: Sendable {
        let kind: WorkspaceListEvent.Kind
        let event: WorkspaceListEvent
    }

    private struct Project {
        /// The project as the client named it, which the events carry back.
        let url: URL
        var layout: WorktreeLayout
        /// What the last read listed; `nil` before the first and while nobody follows the project.
        var listed: Inventory?
        /// The clients that listed the project and did not let it go, by their connection.
        var followers: Set<String> = []
        /// The folders watched, by their real paths.
        var watches: [String: Watch] = [:]
        /// Which of the watched folders' changes read the list again.
        var filter: ListEventFilter?
    }

    /// The stream of one watched folder.
    private struct Watch {
        let depth: WatchDepth
        let task: Task<Void, Never>
    }

    /// Changes gather this long after the first of them before the list is read again.
    static let latency = Duration.milliseconds(300)
    /// A gitdir's files whose change can change how its worktree is listed: git's records of the worktree and the
    /// marks Drakkar and the agents leave there; the rest, such as `HEAD` and `index`, change its work, not the list.
    static let recordFiles: Set<String> = [
        "gitdir", "locked", DrakkarWorktreeMarker.fileName, TrashedWorktree.markFileName,
    ]

    private let inventory: any WorktreeInventory
    private let git: any GitClient
    private let watcher: (any FolderWatcher)?
    private let records: Set<String>
    private let tell: @Sendable (News) -> Void
    private let log: DrakkarLog
    /// Lets one read change the lists at a time: a read compares with the one before it.
    private let turns = TurnGate()
    private var projects: [String: Project] = [:]
    private var isStopped = false

    /// Creates the lists.
    ///
    /// - Parameters:
    ///   - inventory: Reads a repository's worktrees.
    ///   - git: Finds a repository's common dir.
    ///   - watcher: Follows folders; `nil` on a machine that cannot, where only the calls read the lists.
    ///   - agents: The agents whose marks in a gitdir change how its worktree is listed.
    ///   - log: Where a list that cannot be read again is told of.
    ///   - tell: Told of each change of a list.
    init(
        inventory: any WorktreeInventory,
        git: any GitClient,
        watcher: (any FolderWatcher)?,
        agents: AgentRegistry,
        log: DrakkarLog,
        tell: @escaping @Sendable (News) -> Void
    ) {
        self.inventory = inventory
        self.git = git
        self.watcher = watcher
        records = Self.recordFiles.union(agents.worktreeConventions.flatMap(\.gitdirMarkers))
        self.log = log
        self.tell = tell
    }

    deinit {
        // The engine is gone: nobody is left to tell.
        for project in projects.values {
            for watch in project.watches.values { watch.task.cancel() }
        }
    }

    /// Keeps where the workspaces of `project` live, for its list.
    ///
    /// - Returns: True when the list was refused until now or is of other folders.
    @discardableResult
    func laidOut(_ project: URL, as layout: WorktreeLayout) -> Bool {
        let key = PathKey.normalized(project)
        let known = projects[key]?.layout
        projects[key, default: Project(url: project, layout: layout)].layout = layout
        return known != layout
    }

    var laidOutProjects: [URL] { projects.values.map(\.url) }

    /// Reads the workspaces of `project` from the disk and follows them from then on.
    ///
    /// - Parameters:
    ///   - project: A project laid out before.
    ///   - origin: The connection of the client that asked, which the changes the read found name.
    /// - Returns: The project's classified worktrees.
    /// - Throws: `HostError.refused(.notLaidOut)` for a project never laid out; what reading the worktrees throws.
    func list(_ project: URL, origin: String) async throws -> Inventory {
        let key = PathKey.normalized(project)
        guard projects[key] != nil else { throw HostError.refused(.notLaidOut) }
        if !isStopped { projects[key]?.followers.insert(origin) }
        return try await turns.run { try await self.read(key, origin: origin) }
    }

    /// Stops following `project` for the client of `origin`: the last client to let it go stops the watches.
    func unfollow(_ project: URL, origin: String) {
        let key = PathKey.normalized(project)
        projects[key]?.followers.remove(origin)
        stopIfUnfollowed(key)
    }

    func followers(of project: URL) -> Set<String> {
        projects[PathKey.normalized(project)]?.followers ?? []
    }

    /// Stops following every project for the client of `origin`, whose connection ended.
    func clientGone(_ origin: String) {
        for key in projects.keys {
            projects[key]?.followers.remove(origin)
            stopIfUnfollowed(key)
        }
    }

    func stop() {
        isStopped = true
        for key in projects.keys {
            projects[key]?.followers = []
            stopIfUnfollowed(key)
        }
    }

    /// Stops the watches of a project nobody follows any more; its next list starts afresh.
    private func stopIfUnfollowed(_ key: String) {
        guard let project = projects[key], project.followers.isEmpty else { return }
        for watch in project.watches.values { watch.task.cancel() }
        projects[key]?.watches = [:]
        projects[key]?.filter = nil
        projects[key]?.listed = nil
    }

    /// Where the workspaces of `project` live, `nil` for a project never laid out as a repository.
    func layout(of project: URL) -> WorktreeLayout? {
        projects[PathKey.normalized(project)]?.layout
    }

    /// The list of `project`: the last one while its folders are watched, else read now, without following it; `nil`
    /// for a project never laid out or whose list cannot be read.
    ///
    /// A list nobody watches, as on a machine that cannot or for a repository whose common dir git could not tell, is
    /// read again: no change would ever reach the last one.
    func current(of project: URL) async -> Inventory? {
        guard let known = projects[PathKey.normalized(project)] else { return nil }
        if let listed = known.listed, !known.watches.isEmpty { return listed }
        return try? await inventory.inventory(
            of: known.url,
            inRepositoryFolder: known.layout.inRepositoryFolder,
            drakkarRoot: known.layout.root
        )
    }

    /// The list of a project no client laid out since the host started: Drakkar's marks tell its workspaces wherever they
    /// are.
    func marked(of project: URL) async -> Inventory? {
        guard projects[PathKey.normalized(project)] == nil, NestedRepositories.holdsRepository(project) else {
            return nil
        }
        return try? await inventory.inventory(
            of: project,
            inRepositoryFolder: WorktreeLocation.inRepositoryDefaultFolder,
            drakkarRoot: nil
        )
    }

    /// Reads a project's list, tells how it differs from the last, and follows the folders it now has.
    private func read(_ key: String, origin: String?) async throws -> Inventory {
        guard let project = projects[key] else { throw HostError.refused(.notLaidOut) }
        let read = try await inventory.inventory(
            of: project.url,
            inRepositoryFolder: project.layout.inRepositoryFolder,
            drakkarRoot: project.layout.root
        )
        // Re-check after await: the project is kept for the engine's life, but its layout may have changed, and the
        // last client may have let it go.
        guard var current = projects[key], !current.followers.isEmpty else { return read }
        if let before = current.listed {
            for (kind, workspace) in Self.changes(from: before, to: read) {
                let event = WorkspaceListEvent(project: current.url, workspace: workspace, origin: origin)
                tell(News(kind: kind, event: event))
            }
        }
        current.listed = read
        projects[key] = current
        await follow(key)
        return read
    }

    /// Reads the list of `project` again now, while clients follow it: what the host itself just added or took away is
    /// in the list before the call that did it answers, not only once its watches tell of it.
    func readAgain(_ project: URL) async {
        let key = PathKey.normalized(project)
        guard let known = projects[key], !known.followers.isEmpty, known.listed != nil else { return }
        await reread(key)
    }

    /// Reads a project's list again after its folders changed; a read that fails leaves the list as it was.
    private func reread(_ key: String) async {
        do {
            _ = try await turns.run { try await self.read(key, origin: nil) }
        } catch {
            log.error("Reading a project's workspaces again failed", error: error)
        }
    }

    // MARK: - Following

    /// Watches the folders of a project's list that are there now, each only as deep as the list needs: on Linux a
    /// watch per folder, and a workspace's own folders, such as `node_modules`, would run into the user's limit.
    ///
    /// - git's worktrees folder, each worktree's gitdir in it and the gitdir's records; until the first linked
    ///   worktree makes the folder, only what comes in the common dir;
    /// - the workspaces folder two levels down, for the folders that come and go in it and each one's `.git`, which
    ///   names its gitdir: one stream however many workspaces it holds;
    /// - each linked worktree's own folder elsewhere, for its `.git`.
    private func follow(_ key: String) async {
        guard let watcher, let url = projects[key]?.url else { return }
        guard let commonDir = try? await git.commonDir(in: url) else { return }
        // Re-check after await: a later read may have listed other worktrees meanwhile, or nobody follows any more.
        guard let project = projects[key], !project.followers.isEmpty else { return }
        let workspaces = project.layout.workspacesFolder(project: project.url)
        let wanted = Self.folders(
            commonDir: commonDir,
            workspaces: workspaces,
            linked: (project.listed?.entries ?? []).filter { $0.kind != .main }.map(\.worktree.path)
        )
        projects[key]?.filter = ListEventFilter(
            commonDir: PathKey.real(standardizing: commonDir),
            workspaces: PathKey.real(standardizing: workspaces),
            listed: Set((project.listed?.entries ?? []).map { PathKey.real(standardizing: $0.worktree.path) }),
            records: records
        )
        for (folder, watch) in project.watches where wanted[folder] != watch.depth {
            watch.task.cancel()
            projects[key]?.watches[folder] = nil
        }
        var started = false
        for (folder, depth) in wanted where projects[key]?.watches[folder] == nil {
            started = true
            let stream = watcher.changes(
                under: URL(filePath: folder, directoryHint: .isDirectory),
                latency: Self.latency,
                depth: depth
            )
            let task = Task { [weak self] in
                for await events in stream {
                    guard let self else { return }
                    if await self.touchesList(key, events) { await self.reread(key) }
                }
            }
            projects[key]?.watches[folder] = Watch(depth: depth, task: task)
        }
        // A change that landed after the read and before a new watch began, such as a first worktree in the folder
        // that made git's worktrees folder, reaches no stream: the list is read once more, after this read's turn.
        // swiftlint:disable:next unowned_task - a hop into the actor
        if started { Task { await self.reread(key) } }
    }

    /// The folders of a list to follow, by their real paths, which the filter compares with: inotify tells paths as
    /// its root was given.
    private static func folders(commonDir: URL, workspaces: URL, linked: [URL]) -> [String: WatchDepth] {
        let worktrees = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        // The main checkout's `HEAD`, and git's folder of worktrees as it comes.
        var wanted: [String: WatchDepth] = [PathKey.real(standardizing: commonDir): .levels(1)]
        if isFolder(worktrees) { wanted[PathKey.real(standardizing: worktrees)] = .levels(2) }
        let folder = PathKey.real(standardizing: workspaces)
        let followsFolder = isFolder(workspaces)
        if followsFolder { wanted[folder] = .levels(2) }
        for worktree in linked where isFolder(worktree) {
            let path = PathKey.real(standardizing: worktree)
            // One in the workspaces folder is followed with it.
            if followsFolder, let inner = PathKey.relative(path, to: folder), !inner.isEmpty, !inner.contains("/") {
                continue
            }
            wanted[path] = .levels(1)
        }
        return wanted
    }

    /// Whether `events` of a project's folders can change its list.
    private func touchesList(_ key: String, _ events: [FileEvent]) -> Bool {
        projects[key]?.filter?.touchesList(events) ?? false
    }

    /// The folders a project's list follows, by their real paths, and how deep.
    func followedFolders(of project: URL) -> [String: WatchDepth] {
        (projects[PathKey.normalized(project)]?.watches ?? [:]).mapValues(\.depth)
    }

    // MARK: - Comparing

    /// The workspaces that came, changed or went from one list to the next, by path.
    ///
    /// A worktree's commit is its work, not the list's: a new HEAD alone changes nothing here.
    static func changes(from before: Inventory, to after: Inventory) -> [(WorkspaceListEvent.Kind, URL)] {
        func byPath(_ inventory: Inventory) -> [String: ClassifiedWorktree] {
            Dictionary(
                inventory.entries.map { entry in
                    var listed = entry
                    listed.worktree.head = nil
                    return (PathKey.normalized(entry.worktree.path), listed)
                }
            ) { first, _ in first }
        }
        let old = byPath(before)
        let new = byPath(after)
        var changes: [(WorkspaceListEvent.Kind, URL)] = []
        for entry in after.entries {
            let key = PathKey.normalized(entry.worktree.path)
            if let was = old[key] {
                if was != new[key] { changes.append((.changed, entry.worktree.path)) }
            } else {
                changes.append((.created, entry.worktree.path))
            }
        }
        for entry in before.entries where new[PathKey.normalized(entry.worktree.path)] == nil {
            changes.append((.removed, entry.worktree.path))
        }
        return changes
    }

    private static func isFolder(_ url: URL) -> Bool {
        DiskFiles.kind(of: url) == .folder
    }
}

/// Which changes of a project's folders can change its list of workspaces.
///
/// Paths compare without the `/private` macOS adds to `/var` and `/tmp` and without a trailing `/`: watchers report
/// real paths, git and the clients either.
struct ListEventFilter: Sendable {
    private let commonDir: String
    private let workspaces: String
    private let listed: Set<String>
    private let records: Set<String>

    /// Creates the filter.
    ///
    /// - Parameters:
    ///   - commonDir: The repository's common dir.
    ///   - workspaces: The folder of its workspaces.
    ///   - listed: The worktrees listed.
    ///   - records: The gitdir's files that change how a worktree is listed.
    init(commonDir: String, workspaces: String, listed: Set<String>, records: Set<String>) {
        self.commonDir = Self.plain(commonDir)
        self.workspaces = Self.plain(workspaces)
        self.listed = Set(listed.map(Self.plain))
        self.records = records
    }

    /// Whether any of `events` came or went among git's worktrees or the workspaces folder, changed a gitdir's
    /// records, or stands for changes that were lost.
    func touchesList(_ events: [FileEvent]) -> Bool {
        events.contains { event in
            if event.flags.contains(.mustRescan) { return true }
            let path = Self.plain(event.path)
            if let inside = PathKey.relative(path, to: commonDir) {
                let parts = inside.split(separator: "/").map(String.init)
                let tellsMainBranch = parts == ["HEAD"]
                guard parts.first == "worktrees" else { return tellsMainBranch }
                // The folder, a worktree's gitdir, or one of the gitdir's records.
                return parts.count <= 2 || (parts.count == 3 && records.contains(parts[2]))
            }
            if path == workspaces || listed.contains(path) { return true }
            let parent = Self.parent(of: path)
            // A worktree's `.git` names its gitdir.
            if listed.contains(parent), path.hasSuffix("/.git") { return true }
            return parent == workspaces
        }
    }

    /// `path` without `/private` macOS adds and without a trailing `/`.
    private static func plain(_ path: String) -> String {
        PathKey.withoutPrivate(PathKey.plain(path))
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}
