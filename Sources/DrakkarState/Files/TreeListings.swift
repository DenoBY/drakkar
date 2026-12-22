import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the tree's listings need of the files whose tree they are.
protocol TreeListingsDelegate: AnyObject {
    /// The copies the tree can show: the project's checkout, then its workspaces.
    var copies: [WorkspaceModel] { get }
    var tabs: [EditorDocument] { get }
    var excludedFolders: ExcludedFolders { get }
    /// Open file's Include excluded box.
    var quickOpenIncludesExcluded: Bool { get }
    func tree(of copy: URL) -> FileTree?
    /// The folders of a copy Project shows.
    func shownFolders(in copy: URL) -> Set<String>
    func repositories(of copy: URL) -> [CopyRepository]
    /// Files changed on disk under the project, as the watch reported them.
    func diskChanged(_ events: [FileEvent])
    /// Reads an open tab's file again when it changed on disk.
    func checkDisk(_ document: EditorDocument) async
    /// Opens the folders read that hold one folder only, with it.
    func openChains(_ folders: Set<String>, in copy: URL) async
    /// Reads the change bases of a copy's tabs again.
    func refreshChangeBases(in copy: URL) async
    /// Reads the change bases of the workspaces' tabs again after the main checkout's commit moved.
    func refreshWorkspaceChangeBases() async
    /// Git's status of a copy arrived: a merge or rebase may have stopped or ended there.
    func conflictStateChanged(in copy: URL)
}

@MainActor
protocol TreeListingsProject: AnyObject {
    var model: ProjectModel { get }
}

extension ProjectStore: TreeListingsProject {}

// `@MainActor` is spelled out for the isolated deinit, as on `FileLanguageServers`.
/// What the Files tree knows of each copy of a project, and the watch on the disk that keeps it current: git's lists
/// and status, the folders read from disk and the files inside ignored folders.
@MainActor
@Observable
package final class TreeListings {
    /// What the tree knows about one copy.
    package struct Listing: Sendable, Hashable {
        /// Files git lists, tracked and new; Open file, Changes and Expand all work from them.
        package var files: [String] = []
        /// Ignored entries; a folder ends with `/`.
        package var ignored: [String] = []
        package var marks: [String: GitMark] = [:]
        /// The lines each deleted file had, by path, for its `−N` in Changes.
        package var deletions: [String: Int] = [:]
        /// The commit checked out, from git's status; `nil` before the first commit or the first status.
        package var head: String?
        /// The commit checked out in each project of a folder of several, by the project's prefix (`web/`).
        package var projectHeads: [String: String] = [:]
        /// The merge or rebase stopped in the copy with files git could not merge; `nil` otherwise.
        package var operation: GitOperation?
        /// Folders read from disk for Project, by path without the trailing `/`; `""` is the root.
        package var contents: [String: FolderRead] = [:]
        /// False until git's listing arrived.
        package var isLoaded = false
        /// False until ``files`` and ``ignored`` arrived: a listing that failed leaves them empty.
        package var isListed = false
    }

    /// The files whose tree the listings are.
    @ObservationIgnored weak var delegate: (any TreeListingsDelegate)?
    /// The project whose copies are listed; the listings do not keep it alive.
    @ObservationIgnored private(set) weak var project: (any TreeListingsProject)?
    /// What the tree knows of each copy, by its root.
    package internal(set) var listings: [URL: Listing] = [:]
    /// Folders per copy whose first read is slow enough for the tree to say Loading….
    package internal(set) var loadingFolders: [URL: Set<String>] = [:]
    /// Files inside ignored entries per copy, read from disk once the copy is listed, for Open file and Expand all;
    /// files in excluded folders only with Include excluded.
    package internal(set) var ignoredFiles: [URL: [String]] = [:]
    @ObservationIgnored private(set) var services: StoreServices
    @ObservationIgnored private(set) var files: any ProjectFiles
    /// Streams of changes on disk, by the folder they watch.
    @ObservationIgnored var watchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var isWatching = false
    /// Bumped by each ``watch()``: an observation of the copies from an earlier one stops.
    @ObservationIgnored var watchGeneration = 0
    @ObservationIgnored var refreshTasks: [URL: Task<Void, Never>] = [:]
    /// Folders per copy changed on disk since the last refresh.
    @ObservationIgnored var changedFolders: [URL: FolderChange] = [:]
    /// Copies where a file came, went or was renamed, or git's ignore rules changed, since git last
    /// listed their files, with the number of the latest such change.
    ///
    /// A copy leaves only once a listing started after that change is stored: a refresh cancelled by
    /// a newer batch of rewrites keeps the copy listed again.
    @ObservationIgnored var renamedIn: [URL: Int] = [:]
    /// Numbers the changes in ``renamedIn``.
    @ObservationIgnored var renameCount = 0
    /// Folders per copy being read from disk now.
    @ObservationIgnored var readingFolders: [URL: Set<String>] = [:]
    /// Folders per copy asked for while they were being read: read once more when that read ends.
    @ObservationIgnored var pendingFolders: [URL: Set<String>] = [:]
    @ObservationIgnored var ignoredFilesTasks: [URL: Task<Void, Never>] = [:]

    /// Wait after the last change on disk before listing again: a checkout touches many files.
    static let refreshDelay = Duration.milliseconds(250)
    /// Files inside ignored folders Open file reads at most: `node_modules` can hold far more.
    static let ignoredFileLimit = 20_000

    nonisolated static let log = DrakkarLog(.editor)

    init(project: any TreeListingsProject, files: any ProjectFiles) {
        self.project = project
        services = project.model.services
        self.files = files
    }

    isolated deinit {
        watchTasks.values.forEach { $0.cancel() }
        refreshTasks.values.forEach { $0.cancel() }
        ignoredFilesTasks.values.forEach { $0.cancel() }
    }

    /// The folders the project leaves out of its copies.
    var excludedFolders: ExcludedFolders {
        delegate?.excludedFolders ?? .standard
    }

    // MARK: - Watching the disk

    /// Starts following changes on disk, unless it follows them already.
    func watch() {
        guard !isWatching else { return }
        isWatching = true
        watchGeneration += 1
        followCopies(generation: watchGeneration)
    }

    /// Lists and follows the disk through `services` and `files` from now on, the place's over the new client of its
    /// server.
    func take(_ services: StoreServices, files: any ProjectFiles) {
        self.services = services
        self.files = files
        guard isWatching else { return }
        stopWatching()
        watch()
    }

    /// Stops following the disk and the refreshes it scheduled.
    func stopWatching() {
        isWatching = false
        watchTasks.values.forEach { $0.cancel() }
        watchTasks = [:]
        refreshTasks.values.forEach { $0.cancel() }
    }

    /// Follows the disk under the project folder and under each copy outside it, again whenever the
    /// copies change: workspaces live in `~/.drakkar/worktrees` by default, which the project folder's
    /// stream does not see.
    private func followCopies(generation: Int) {
        guard isWatching, generation == watchGeneration, let delegate, let root = project?.model.project.root else {
            return
        }
        let roots = withObservationTracking {
            [root] + delegate.copies.filter { $0.availability == .present }.map(\.path)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followCopies(generation: generation) }
        }
        let rootKey = Self.watchKey(root)
        var wanted: [String: URL] = [:]
        // The project folder's stream already sees the copies inside it.
        for root in roots where !PathKey.isStrictlyInside(Self.watchKey(root), rootKey) {
            wanted[Self.watchKey(root)] = root
        }
        for (key, task) in watchTasks where wanted[key] == nil {
            task.cancel()
            watchTasks[key] = nil
        }
        for (key, root) in wanted where watchTasks[key] == nil {
            let changes = services.folderWatcher.changes(under: root, latency: .milliseconds(200))
            watchTasks[key] = Task { [weak self] in
                for await events in changes {
                    guard let self else { return }
                    self.handle(events)
                }
            }
        }
    }

    /// A folder's path for telling streams apart, without touching the disk.
    private static func watchKey(_ folder: URL) -> String {
        PathKey.standard(folder)
    }

    private func handle(_ events: [FileEvent]) {
        guard let delegate else { return }
        delegate.diskChanged(events)
        let documents = delegate.tabs.map { (id: $0.id, path: $0.url.path(percentEncoded: false)) }
        let copies = Array(listings.keys)
        let onThisMac = !(project?.model.isServerPlace ?? false)
        // Resolving symlinks touches the disk: it runs off the main actor, once per batch.
        Task { [weak self] in
            let affected = await Self.affected(by: events, documents: documents, copies: copies, onThisMac: onThisMac)
            guard let self, let delegate = self.delegate else { return }
            // Re-check after await: tabs may have closed; only the ones still open are read.
            for document in delegate.tabs where affected.documents.contains(document.id) {
                Task { await delegate.checkDisk(document) }
            }
            for (copy, change) in affected.copies {
                self.scheduleRefresh(copy, change, names: affected.names.contains(copy))
            }
        }
    }

    /// What a batch of changes on disk touches.
    nonisolated struct DiskChanges: Sendable {
        /// Open files to read again.
        var documents: Set<UUID>
        /// Listed copies to refresh, with the folders touched in each.
        var copies: [URL: FolderChange]
        /// Copies whose file names may have changed, whose lists git makes again.
        var names: Set<URL>
    }

    /// The open files and listed copies a batch of events touches.
    ///
    /// - Parameters:
    ///   - events: The batch.
    ///   - documents: The open files, by id and path.
    ///   - copies: The listed copies.
    ///   - onThisMac: False for a server's place, whose paths this Mac's disk does not resolve.
    /// - Returns: What to read again.
    @concurrent
    nonisolated static func affected(
        by events: [FileEvent],
        documents: [(id: UUID, path: String)],
        copies: [URL],
        onThisMac: Bool = true
    ) async -> DiskChanges {
        let normalized = { (path: String) in FilesStore.normalized(path, onThisMac: onThisMac) }
        let rescan = events.contains { $0.flags.contains(.mustRescan) }
        let changed = events.map { (path: normalized($0.path), flags: $0.flags) }
        let paths = Set(changed.map(\.path))
        // A folder moved or removed reports only itself, not the files inside it.
        let gone = events.filter {
            $0.flags.contains(.isDirectory) && !$0.flags.isDisjoint(with: [.renamed, .removed])
        }
        .map { normalized($0.path) }
        var touched = Set<UUID>()
        for document in documents {
            let path = normalized(document.path)
            guard rescan || paths.contains(path) || gone.contains(where: { PathKey.isStrictlyInside(path, $0) }) else {
                continue
            }
            touched.insert(document.id)
        }
        var refreshed: [URL: FolderChange] = [:]
        var names = Set<URL>()
        for copy in copies {
            let root = normalized(copy.path(percentEncoded: false))
            if rescan {
                refreshed[copy] = .all
                names.insert(copy)
                continue
            }
            var folders = Set<String>()
            for item in changed {
                if item.path == root {
                    folders.insert("")
                    names.insert(copy)
                } else if let relative = PathKey.relative(item.path, to: root), !relative.isEmpty {
                    let namesChange = changesNames(relative, flags: item.flags)
                    let isDirectory = item.flags.contains(.isDirectory)
                    folders.formUnion(changedFolders(at: relative, isDirectory: isDirectory, namesChange: namesChange))
                    if namesChange { names.insert(copy) }
                }
            }
            if !folders.isEmpty { refreshed[copy] = .folders(folders) }
        }
        return DiskChanges(documents: touched, copies: refreshed, names: names)
    }

    /// Whether an event can change git's lists of a copy's files: anything but a rewrite of a file
    /// that was there, and any change to the ignore rules or inside `.git`, as `git add -f` moves an
    /// ignored file into the index.
    nonisolated static func changesNames(_ relative: String, flags: FileEvent.Flags) -> Bool {
        guard flags.contains(.modified), flags.isSubset(of: [.modified, .isDirectory]) else { return true }
        let parts = relative.split(separator: "/")
        return parts.last == ".gitignore" || parts.contains(".git")
    }

    // MARK: - Listing

    func scheduleRefresh(_ copy: URL, _ change: FolderChange, names: Bool) {
        changedFolders[copy] = change.merged(with: changedFolders[copy])
        if names {
            renameCount += 1
            renamedIn[copy] = renameCount
        }
        refreshTasks[copy]?.cancel()
        refreshTasks[copy] = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled, let self else { return }
            let change = self.changedFolders.removeValue(forKey: copy) ?? .all
            let names = self.renamedIn[copy] != nil
            await self.refresh(copy, change: change, names: names)
        }
    }

    /// Lists a copy's files, reads its git status and reads its shown folders from disk again.
    ///
    /// - Parameters:
    ///   - copy: Root of the copy.
    ///   - change: The folders changed on disk; only the shown ones among them are read.
    ///   - names: False when the files on disk were only rewritten: git's lists of them stay, and only
    ///     its status is read again.
    func refresh(_ copy: URL, change: FolderChange = .all, names: Bool = true) async {
        guard let delegate else { return }
        let shown = delegate.shownFolders(in: copy)
        let folders: Set<String> =
            switch change {
            case .all: shown
            case .folders(let changed): changed.intersection(shown)
            }
        // The disk shows first; git's colours follow.
        let reading = Task { await readFolders(folders, in: copy) }
        let repositories = delegate.repositories(of: copy)
        let lists = names || listings[copy]?.isLoaded != true
        let renames = renamedIn[copy]
        async let listed = list(copy, repositories: repositories, again: lists)
        async let status = status(of: copy, repositories: repositories)
        do {
            let files = try await listed
            let status = await status
            // Re-check after await: a newer refresh replaced this one and lists the copy itself.
            guard !Task.isCancelled else { return }
            let mainMoved = take(files, status: status, in: copy)
            // A change after this listing started stays to be listed by the next refresh.
            if files != nil, renamedIn[copy] == renames { renamedIn[copy] = nil }
            if mainMoved { await delegate.refreshWorkspaceChangeBases() }
        } catch {
            // A newer refresh cancelled this one; it is no failure.
            guard !Task.isCancelled else { return }
            Self.log.error("Listing a copy failed", error: error, context: copy.lastPathComponent)
            if listings[copy]?.isLoaded != true { listings[copy, default: Listing()].isLoaded = true }
        }
        await reading.value
        await delegate.refreshChangeBases(in: copy)
    }

    /// Puts git's lists and status of a copy into its listing; a `nil` keeps what the listing had.
    ///
    /// - Returns: Whether the main checkout's commit moved, which moves the fork point of every workspace.
    private func take(_ files: FileListing?, status: CopyStatus?, in copy: URL) -> Bool {
        var listing = listings[copy] ?? Listing()
        var ignoredChanged = false
        if let files {
            ignoredChanged = listing.ignored != files.ignored
            listing.files = files.files
            listing.ignored = files.ignored
            listing.isListed = true
        }
        let headBefore = listing.head
        if let status {
            listing.marks = status.marks
            listing.deletions = status.deletions
            listing.head = status.head
            listing.projectHeads = status.heads
            listing.operation = status.operation
        }
        listing.isLoaded = true
        if listings[copy] != listing { listings[copy] = listing }
        if status != nil { delegate?.conflictStateChanged(in: copy) }
        if listing.isListed, ignoredChanged || ignoredFilesTasks[copy] == nil { loadIgnoredFiles(in: copy) }
        return copy == project?.model.main.path && listing.head != headBefore
    }

    /// Git's lists of a copy's files; `nil` without `again`, when the lists the tree has stand.
    private func list(_ copy: URL, repositories: [CopyRepository], again: Bool) async throws -> FileListing? {
        guard again else { return nil }
        if repositories.contains(where: { !$0.prefix.isEmpty }) {
            return try await listProjects(repositories, in: copy)
        }
        return try await files.list(
            in: copy,
            isRepository: !repositories.isEmpty,
            excluded: excludedFolders
        )
    }

    /// What git's status says of a copy: its files' colours, its commit and a stop with unmerged files.
    private struct CopyStatus {
        var marks: [String: GitMark]
        var deletions: [String: Int] = [:]
        var head: String?
        var operation: GitOperation?
        /// The commits of the projects of a folder of several, by prefix.
        var heads: [String: String] = [:]
    }

    /// Git's colours of a copy's files and its commit; `nil` when its status failed, so the tree keeps
    /// the colours it had rather than losing them.
    private func status(of copy: URL, repositories: [CopyRepository]) async -> CopyStatus? {
        guard !repositories.isEmpty else { return CopyStatus(marks: [:]) }
        if repositories.contains(where: { !$0.prefix.isEmpty }) {
            guard let status = await statusOfProjects(repositories) else { return nil }
            var operation: GitOperation?
            if let root = status.rootSnapshot { operation = await self.operation(of: copy, status: root) }
            return CopyStatus(
                marks: status.marks,
                deletions: status.deletions,
                head: status.head,
                operation: operation,
                heads: status.heads
            )
        }
        do {
            let snapshot = try await services.git.status(in: copy)
            return CopyStatus(
                marks: Self.marks(snapshot),
                deletions: await Self.deletedLines(of: snapshot, in: copy, git: services.git),
                head: snapshot.head,
                operation: await operation(of: copy, status: snapshot)
            )
        } catch {
            if !Task.isCancelled {
                Self.log.error("Status of a copy failed", error: error, context: copy.lastPathComponent)
            }
            return nil
        }
    }

    /// The stop of a copy whose status lists unmerged files; without them no file has conflicts to compare.
    private func operation(of copy: URL, status: StatusSnapshot) async -> GitOperation? {
        guard !status.unmerged.isEmpty else { return nil }
        do {
            return try await services.git.operationInProgress(in: copy, status: status)
        } catch {
            Self.log.error("Stop in a copy unreadable", error: error, context: copy.lastPathComponent)
            return nil
        }
    }

    static func marks(_ snapshot: StatusSnapshot?) -> [String: GitMark] {
        guard let snapshot else { return [:] }
        var marks: [String: GitMark] = [:]
        for change in snapshot.changes {
            marks[change.path] = GitMark(change.kind)
        }
        for path in snapshot.ignored { marks[path] = .ignored }
        return marks
    }

    /// The lines each deleted file of `snapshot` had, by path; none when git cannot say, which is logged: the
    /// rows show without their `−N`.
    nonisolated static func deletedLines(of snapshot: StatusSnapshot, in folder: URL, git: any GitClient) async
        -> [String: Int]
    {
        let deleted = snapshot.changes.filter { $0.kind == .deleted }.map(\.path)
        guard !deleted.isEmpty else { return [:] }
        do {
            let stats = try await git.numstat(.workingTree, paths: deleted, in: folder)
            return Dictionary(stats.compactMap { stat in stat.deletions.map { (stat.path, $0) } }) { first, _ in first }
        } catch {
            if !Task.isCancelled { Self.log.error("Lines of deleted files unreadable", error: error) }
            return [:]
        }
    }

    /// Lists a copy of several repositories: each by git, its paths behind its folder, and, when the root is
    /// no repository itself, the root's other files from disk.
    func listProjects(_ repositories: [CopyRepository], in copy: URL) async throws -> FileListing {
        let files = self.files
        let excluded = excludedFolders
        let nested = repositories.map(\.prefix).filter { !$0.isEmpty }
        var listings: [(prefix: String, listing: FileListing)] = []
        try await withThrowingTaskGroup(of: (String, FileListing).self) { group in
            for repository in repositories {
                group.addTask {
                    let listing = try await files.list(in: repository.folder, isRepository: true, excluded: excluded)
                    return (repository.prefix, listing)
                }
            }
            if !repositories.contains(where: { $0.prefix.isEmpty }) {
                // Drakkar's notes in a workspace's folder without git are no one's files.
                let names = Set(nested.map { String($0.dropLast()) } + [PlainRootCopies.notesName])
                group.addTask { ("", try await files.list(in: copy, leavingOut: names, excluded: excluded)) }
            }
            for try await (prefix, listing) in group {
                listings.append((prefix, listing))
            }
        }
        var all = FileListing(files: [], ignored: [])
        for (prefix, listing) in listings.sorted(by: { $0.prefix < $1.prefix }) {
            // The root's own git sees the projects in it as folders it does not track, or ignores.
            let outside = { (path: String) in prefix.isEmpty ? !nested.contains { PathKey.isWithin(path, $0) } : true }
            all.files += listing.files.filter(outside).map { prefix + $0 }
            all.ignored += listing.ignored.filter(outside).map { prefix + $0 }
        }
        all.files.sort()
        all.ignored.sort()
        return all
    }

    /// Reads git's status of each repository of a copy of several, its paths behind its folder.
    ///
    /// - Returns: The marks of all of them, the root's commit and stop when it is a repository, and the
    ///   projects' commits; `nil` when a status failed, so the tree keeps the colours it had.
    func statusOfProjects(_ repositories: [CopyRepository]) async -> ProjectsStatus? {
        let git = services.git
        let nested = repositories.map(\.prefix).filter { !$0.isEmpty }
        var status = ProjectsStatus()
        do {
            try await withThrowingTaskGroup(of: (String, StatusSnapshot, [String: Int]).self) { group in
                for repository in repositories {
                    group.addTask {
                        let snapshot = try await git.status(in: repository.folder)
                        let deletions = await Self.deletedLines(of: snapshot, in: repository.folder, git: git)
                        return (repository.prefix, snapshot, deletions)
                    }
                }
                for try await (prefix, snapshot, deletions) in group {
                    for (path, mark) in Self.marks(snapshot)
                    where !prefix.isEmpty || !nested.contains(where: { PathKey.isWithin(path, $0) }) {
                        status.marks[prefix + path] = mark
                        if let lines = deletions[path] { status.deletions[prefix + path] = lines }
                    }
                    if prefix.isEmpty {
                        status.head = snapshot.head
                        status.rootSnapshot = snapshot
                    } else if let head = snapshot.head {
                        status.heads[prefix] = head
                    }
                }
            }
        } catch {
            if !Task.isCancelled {
                Self.log.error("Status of a project failed", error: error)
            }
            return nil
        }
        return status
    }

    /// What git's status says of a copy of several repositories.
    struct ProjectsStatus {
        var marks: [String: GitMark] = [:]
        /// The lines each deleted file had, by path in the folder.
        var deletions: [String: Int] = [:]
        /// The root repository's commit; `nil` when the root is none.
        var head: String?
        /// The root repository's status, for a stop with unmerged files.
        var rootSnapshot: StatusSnapshot?
        /// The projects' commits, by prefix.
        var heads: [String: String] = [:]
    }

    // MARK: - Ignored files for Open file

    /// Reads the files inside the ignored entries of `copy` from disk, for Open file and Expand all.
    ///
    /// Excluded folders are read only with Open file's Include excluded. The list is capped at
    /// ``ignoredFileLimit``; a newer call for the same copy replaces a read still running, one for another
    /// copy leaves it be.
    func loadIgnoredFiles(in copy: URL) {
        guard let delegate, let listing = listings[copy], listing.isLoaded, let tree = delegate.tree(of: copy) else {
            return
        }
        let includingExcluded = delegate.quickOpenIncludesExcluded
        let excluded = includingExcluded ? nil : excludedFolders
        // The walk counts excluded folders from the copy's root only: a project's own (`web/vendor/`) is left out here.
        let entries = listing.ignored.filter { entry in
            !tree.hidden.contains(PathKey.plain(entry))
                && (includingExcluded || !tree.isExcluded(entry))
        }
        let files = self.files
        ignoredFilesTasks[copy]?.cancel()
        ignoredFilesTasks[copy] = Task { [weak self] in
            let found =
                (try? await files.ignoredFiles(
                    entries,
                    in: copy,
                    limit: Self.ignoredFileLimit,
                    excluded: excluded
                )) ?? []
            guard !Task.isCancelled, let self else { return }
            if self.ignoredFiles[copy] != found { self.ignoredFiles[copy] = found }
        }
    }
}
