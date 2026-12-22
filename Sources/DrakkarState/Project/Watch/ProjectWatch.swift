import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the watch on a project's folder needs from the project.
@MainActor
protocol ProjectWatchDelegate: AnyObject {
    /// The services the folders and git are read through, over the client the project's machine is reached
    /// through now.
    var services: StoreServices { get }
    /// The Settings that say where the workspaces live.
    var appSettings: Settings { get }
    /// True for a hidden member of a folder of several, which takes the events of its folder from its owner's stream.
    var isMember: Bool { get }
    /// Refreshes what a batch of events under the project folder can change, the members' part sent to them.
    func takeRootEvents(_ events: [FileEvent])
    /// Sends the events of the worktrees of workspaces of several repositories to their projects' stores and
    /// returns the rest; `nil` when none is left.
    func routeToGroupMembers(_ events: [FileEvent]) -> [FileEvent]?
    func refreshRepository() async
    func refreshGit(_ scope: GitRefreshScope) async
    func checkProjects() async
}

/// How a project follows its folder and git: the streams on its folders, the refreshes they schedule, and the
/// worktree list, layout and common dir they last read.
@MainActor
@Observable
final class ProjectWatch {
    static let log = DrakkarLog(.workspaces)
    static let latency = Duration.milliseconds(300)
    /// Pause after a burst of file changes before git is asked again.
    private static let refreshDelay = Duration.milliseconds(400)
    private static let firstRepositoryRetry = Duration.seconds(5)
    private static let longestRepositoryRetry = Duration.seconds(300)

    /// True from ``start()`` to ``stop()``; a member watches without a stream of its own.
    @ObservationIgnored private(set) var isOn = false
    @ObservationIgnored private var rootTask: Task<Void, Never>?
    /// Checks which repositories a folder of several holds after its first level changed.
    @ObservationIgnored private var projectsCheck: Task<Void, Never>?
    /// Streams on the workspaces folder outside the project and on `<common dir>/worktrees` outside it,
    /// by normalized path.
    @ObservationIgnored private var folderTasks: [String: Task<Void, Never>] = [:]
    /// Calls of ``updateFolderWatches()`` so far: only the last one to start changes the watches.
    @ObservationIgnored private var folderUpdates = 0
    /// Leaves out the events of agents' copies and other worktrees inside the watched folders.
    @ObservationIgnored private var filter = WorktreeEventFilter()
    /// The worktrees as last read, for their gitdirs, locks and nesting.
    @ObservationIgnored private(set) var inventory: Inventory?
    /// Where the workspaces live with the current Settings, from the last refresh.
    @ObservationIgnored var worktreeLayout: WorktreeLayout?
    /// The Location's folder inside the repository that `info/exclude` was seen to hold, so it is
    /// written once and tried again after a failure.
    @ObservationIgnored private var excludedLocationFolder: String?
    @ObservationIgnored private(set) var commonDir: URL?
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    /// What the next git refresh reads, gathered from the requests since the last one started.
    @ObservationIgnored private var pendingRefresh: GitRefreshScope?
    /// Full git refreshes started so far; each one's number orders the worktree lists they read.
    @ObservationIgnored private var refreshesStarted = 0
    /// The number of the latest-started refresh whose worktree list is shown.
    @ObservationIgnored private var shownRefresh = 0
    /// Changes when a workspace is created or removed or its branch renamed, so a git refresh started
    /// before knows its list is old.
    @ObservationIgnored private var workspaceGeneration = 0
    /// Asks git again after a repository check failed; the pause doubles up to a few minutes.
    @ObservationIgnored private(set) var repositoryRetry: Task<Void, Never>?
    @ObservationIgnored private var repositoryRetryDelay: Duration?
    /// True once the place's copies were first listed: a copy not among them since is gone.
    @ObservationIgnored var copiesWereListed = false
    /// Workspaces asked for a block of ports this run, by normalized path.
    @ObservationIgnored var portsAsked: Set<String> = []
    /// The project whose folder this watches.
    @ObservationIgnored weak var delegate: (any ProjectWatchDelegate)?
    /// The project's main checkout.
    private let root: URL

    init(root: URL) {
        self.root = root
    }

    /// Stops the streams, the refresh and the checks waiting to run.
    func stop() {
        isOn = false
        rootTask?.cancel()
        refreshTask?.cancel()
        repositoryRetry?.cancel()
        repositoryRetry = nil
        projectsCheck?.cancel()
        projectsCheck = nil
        folderTasks.values.forEach { $0.cancel() }
        folderTasks = [:]
        rootTask = nil
        refreshTask = nil
    }

    // MARK: - Lists

    /// Notes that worktrees of this project were created, removed or renamed, or their markers rewritten.
    ///
    /// A git refresh that listed worktrees before the change and finishes after the one that follows it
    /// would bring the old rows back, so its list is dropped.
    func noteWorkspacesChanged() {
        workspaceGeneration += 1
    }

    /// Notes that a full refresh starts, for ``takesList(of:)``.
    func startRefresh() -> (generation: Int, number: Int) {
        refreshesStarted += 1
        return (workspaceGeneration, refreshesStarted)
    }

    /// Returns whether the worktree list of `refresh` is to be shown, and notes it shown.
    ///
    /// A list read before a workspace was created would drop it again, and its tab with it. Overlapping
    /// refreshes may end in any order: one started earlier must not put its older list over a newer one.
    func takesList(of refresh: (generation: Int, number: Int)) -> Bool {
        guard refresh.generation == workspaceGeneration, refresh.number > shownRefresh else { return false }
        shownRefresh = refresh.number
        return true
    }

    /// Takes a fresh inventory and returns the one before it.
    func take(_ inventory: Inventory) -> Inventory? {
        let before = self.inventory
        self.inventory = inventory
        filter = eventFilter(for: inventory)
        return before
    }

    /// The listed worktree at `path`; `nil` when the last list does not have it.
    func entry(at path: URL) -> ClassifiedWorktree? {
        let key = PathKey.normalized(path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }
    }

    /// The ref `workspace` was made from, as its marker records it, for a workspace made from the main
    /// checkout; `nil` for any other copy, one made from a workspace, and one without a marker.
    func recordedBase(of workspace: WorkspaceModel) -> String? {
        guard workspace.isWorkspace, workspace.record.parent == nil else { return nil }
        return entry(at: workspace.path)?.marker?.base
    }

    /// When git made the gitdir of the copy at `path`, as the last worktree list read it; `nil` when unknown.
    func madeAt(of path: URL) -> Date? {
        let key = PathKey.normalized(path)
        return inventory?.madeAt.first { PathKey.normalized($0.key) == key }?.value
    }

    /// Returns the paths of the worktrees nested in `copy`, relative to it, by the last list.
    func nested(in copy: URL) -> [String] {
        inventory.map { Self.nested(in: $0, of: copy) } ?? []
    }

    /// Returns the paths of the worktrees nested in `copy`, relative to it.
    static func nested(in inventory: Inventory, of copy: URL) -> [String] {
        let key = PathKey.normalized(copy)
        return inventory.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
    }

    /// Reads where the workspaces live and what worktrees the repository has; `nil` when git fails.
    func readInventory() async -> Inventory? {
        guard let delegate else { return nil }
        do {
            let layout = try await delegate.services.worktrees.layout(for: root, settings: delegate.appSettings)
            worktreeLayout = layout
            if let folder = layout.rootFolder(inside: root), folder != excludedLocationFolder {
                await excludeFromStatus(folder, services: delegate.services)
            }
            if commonDir == nil {
                commonDir = try await delegate.services.git.commonDir(in: root)
            }
            // The host follows the list from then on and tells when it changes (``HostWorkspaceLists``).
            return try await delegate.services.inventory.workspaces(of: root, layout: layout)
        } catch {
            Self.log.error("Worktree list failed", error: error)
            return nil
        }
    }

    /// Keeps a Location inside the repository out of the main checkout's status, Files and Open file:
    /// the `worktree-create` hook may put subagents' copies there before any workspace is made.
    private func excludeFromStatus(_ folder: String, services: StoreServices) async {
        do {
            let exclude = try await services.git.gitPath("info/exclude", in: root)
            try await services.workspaceSettings.edit(.folder(folder), excludeFile: exclude)
            excludedLocationFolder = folder
        } catch WorkspaceFilesError.readFailed(let path, _) {
            // A file that is not text stays so: asking again on every refresh would only repeat this.
            Self.log.error("info/exclude is not readable", detail: String(describing: path))
            excludedLocationFolder = folder
        } catch {
            // Most likely written meanwhile by another refresh; the next one tries again.
            Self.log.error("Excluding the workspaces folder failed", error: error)
        }
    }

    // MARK: - Refreshes

    /// Refreshes git soon; bursts of calls collapse into one refresh that covers all of them.
    ///
    /// - Parameter scope: What to read again; the whole pass unless FSEvents named the paths.
    func scheduleRefresh(_ scope: GitRefreshScope = .full) {
        pendingRefresh = pendingRefresh.map { $0.merged(with: scope) } ?? scope
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard let self, !Task.isCancelled else { return }
            // Requests up to here join this refresh; later ones wait for the next.
            let scope = self.pendingRefresh ?? .full
            self.pendingRefresh = nil
            await self.delegate?.refreshGit(scope)
            // Re-check after await: a stop let this refresh go, and the one scheduled since is not its to clear.
            guard !Task.isCancelled else { return }
            self.refreshTask = nil
            if let next = self.pendingRefresh {
                self.pendingRefresh = nil
                self.scheduleRefresh(next)
            }
        }
    }

    /// Refreshes git for the events of a watched folder, when any of them can change what it shows.
    func scheduleRefresh(for events: [FileEvent]) {
        if let scope = filter.refreshScope(for: events) { scheduleRefresh(scope) }
    }

    /// Notes that git answered the repository check: a failure after it waits the shortest pause again.
    func resetRepositoryRetry() {
        repositoryRetryDelay = nil
    }

    /// Checks the repository again after a pause, longer after each failure in a row.
    func scheduleRepositoryRetry() {
        let delay = min((repositoryRetryDelay ?? Self.firstRepositoryRetry / 2) * 2, Self.longestRepositoryRetry)
        repositoryRetryDelay = delay
        repositoryRetry?.cancel()
        repositoryRetry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.delegate?.refreshRepository()
        }
    }

    /// Checks soon which repositories the folder holds; bursts of calls make one check.
    func scheduleProjectsCheck() {
        guard projectsCheck == nil else { return }
        projectsCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.latency)
            guard let self, !Task.isCancelled else { return }
            self.projectsCheck = nil
            await self.delegate?.checkProjects()
        }
    }

    // MARK: - Streams

    /// Follows the project folder on disk; a member takes the events of its folder from its owner's stream.
    func start() async {
        guard !isOn, let delegate else { return }
        isOn = true
        guard !delegate.isMember else {
            await updateFolderWatches()
            return
        }
        let changes = delegate.services.folderWatcher.changes(under: root, latency: Self.latency)
        rootTask = Task { [weak self] in
            for await events in changes {
                guard let delegate = self?.delegate else { return }
                delegate.takeRootEvents(events)
            }
        }
        await updateFolderWatches()
    }

    /// Returns the filter that leaves out agents' copies and external worktrees but keeps git's records
    /// of worktrees.
    private func eventFilter(for inventory: Inventory) -> WorktreeEventFilter {
        let ignored = inventory.entries.filter { entry in
            switch entry.kind {
            case .agent, .external: true
            case .main, .workspace, .inRepositoryWorkspace: false
            }
        }
        let worktreeRecords = commonDir.map { $0.appending(path: "worktrees", directoryHint: .isDirectory) }
        return WorktreeEventFilter(
            ignoring: ignored.flatMap { WorktreeEventFilter.spellings(of: $0.worktree.path) },
            keeping: worktreeRecords.map(WorktreeEventFilter.spellings(of:)) ?? []
        )
    }

    /// Watches the folders outside the project that hold its worktrees: the workspaces folder under the
    /// workspace root and `<common dir>/worktrees` when the project is a linked worktree.
    ///
    /// Each folder is watched once it exists; the refresh after the first workspace is made starts it.
    func updateFolderWatches() async {
        guard isOn else { return }
        folderUpdates += 1
        let update = folderUpdates
        let wanted = await watchedFolders()
        // Re-check after await: the watching may have stopped, or a later update read the folders anew.
        guard isOn, update == folderUpdates, let services = delegate?.services else { return }
        for (key, task) in folderTasks where wanted[key] == nil {
            task.cancel()
            folderTasks[key] = nil
        }
        for (key, folder) in wanted where folderTasks[key] == nil {
            let changes = services.folderWatcher.changes(under: folder, latency: Self.latency)
            folderTasks[key] = Task { [weak self] in
                for await events in changes {
                    guard let self else { return }
                    // A project's worktree of a workspace of several repositories is its own store's to read.
                    guard let own = self.delegate?.routeToGroupMembers(events) else { continue }
                    self.scheduleRefresh(for: own)
                }
            }
        }
    }

    /// The folders ``updateFolderWatches()`` watches, by normalized path; only those that exist.
    func watchedFolders() async -> [String: URL] {
        let rootKey = PathKey.normalized(root)
        var folders: [URL] = []
        if let layout = worktreeLayout, layout.root != nil {
            folders.append(layout.workspacesFolder(project: root))
        }
        if let commonDir {
            folders.append(commonDir.appending(path: "worktrees", directoryHint: .isDirectory))
        }
        var wanted: [String: URL] = [:]
        for folder in folders {
            let key = PathKey.normalized(folder)
            // The root's own stream already sees what is inside it.
            guard !PathKey.isWithin(key, rootKey) else { continue }
            guard let services = delegate?.services else { return wanted }
            switch await services.files.isFolder(folder) {
            case true?: wanted[key] = folder
            // One its machine could not tell of keeps the watch it has.
            case nil where folderTasks[key] != nil: wanted[key] = folder
            default: break
            }
        }
        return wanted
    }
}
