import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The files of one project: the tree of the Files panel, the file tabs of the strip, Open file and Find in files.
///
/// A copy is the project's own checkout or a workspace worktree. The tree shows one copy at a
/// time and follows the copy of the tab in front; a file tab is one file in one copy, a tab of the project's strip
/// with the document's id.
@MainActor
@Observable
package final class FilesStore {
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

    /// The project the store belongs to; the store does not keep it alive.
    package private(set) weak var project: ProjectStore?
    /// Root of the copy the tree shows.
    package internal(set) var copyPath: URL {
        didSet { if copyPath != oldValue { revealActiveParents() } }
    }
    /// `Project | Changes`, one for all places of the project's tab; a folder without git shows Project only
    /// (``shownFilter``).
    package var filter: TreeFilter {
        get { project?.panels.filesFilter ?? .project }
        set { project?.panels.filesFilter = newValue }
    }
    package internal(set) var listings: [URL: Listing] = [:]
    /// Folders opened in Project per copy, paths without the trailing `/`; everything starts closed.
    package internal(set) var expanded: [URL: Set<String>] = [:]
    /// Copies whose tree lists excluded folders (the eye button); excluded folders are hidden by default.
    package internal(set) var excludedShown: Set<URL> = []
    /// Open file's Include excluded box, kept while Drakkar runs.
    package internal(set) var quickOpenIncludesExcluded = false
    /// Files inside ignored entries per copy, read from disk once the copy is listed, for Open file and Expand all;
    /// files in excluded folders only with Include excluded.
    package internal(set) var ignoredFiles: [URL: [String]] = [:]
    /// Folders opened in Changes per copy; like Project, everything starts closed.
    package internal(set) var expandedChanges: [URL: Set<String>] = [:]
    /// The files open in tabs, in the order they opened; the project's strip orders their tabs.
    package internal(set) var tabs: [EditorDocument] = []
    /// The file tab in front, `nil` while another tab is.
    ///
    /// Showing another file, or the tree showing the copy of the active file again, opens the folders above it
    /// while the Files panel is on screen.
    package internal(set) var activeID: UUID? {
        didSet { if activeID != oldValue { revealActiveParents() } }
    }
    /// The latest file whose row the tree should scroll to, once the row is listed.
    package internal(set) var treeReveal: TreeReveal?
    /// Rename… or New file… while its form is open.
    package internal(set) var fileNameForm: FileNameForm?
    /// The file or folder Delete… asks about.
    package internal(set) var deleteRequest: DeleteRequest?
    /// Send to <machine> of the tree's rows, with its question while it waits for the user.
    package let sender = FileSender(origin: "Files")
    /// Find in files: query, scope and results.
    package let search: FileSearch
    /// Folders per copy whose first read is slow enough for the tree to say Loading….
    package internal(set) var loadingFolders: [URL: Set<String>] = [:]
    /// Editor, Split or Preview of each file with a preview switched from where it starts, while Drakkar runs.
    package internal(set) var markdownModes: [MarkdownModeKey: MarkdownViewMode] = [:]
    /// The delimiter picked in the status bar for each CSV or TSV file, in place of the one found, while Drakkar runs.
    package internal(set) var tableDelimiters: [MarkdownModeKey: CSVDelimiter] = [:]
    /// Column widths dragged in each CSV or TSV file's table, by column, while Drakkar runs.
    @ObservationIgnored package internal(set) var tableWidths: [MarkdownModeKey: [Int: Double]] = [:]

    @ObservationIgnored let services: StoreServices
    @ObservationIgnored let filesServices: FilesServices
    /// How long a write runs before the file counts as saving; a quick write would only flicker.
    @ObservationIgnored var savingIndicatorDelay = Duration.milliseconds(500)
    /// Streams of changes on disk, by the folder they watch.
    @ObservationIgnored var watchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var isWatching = false
    /// Bumped by each ``start()``: an observation of the copies from an earlier one stops.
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
    @ObservationIgnored var languageServers: (any LanguageServerProvider)?
    @ObservationIgnored var languageEventsTask: Task<Void, Never>?
    /// Recent crashes of the language servers, for the restart after a crash.
    @ObservationIgnored var serverCrashes = ServerCrashes()
    /// Restarts of crashed servers waiting out their pause, by server.
    @ObservationIgnored var serverRestarts: [LanguageServerKey: Task<Void, Never>] = [:]
    /// The serial of the server whose crash was counted last, by key: a process that reports its
    /// exit twice counts once.
    @ObservationIgnored var countedCrashes: [LanguageServerKey: Int] = [:]
    /// The file Review shows, held on its language server while Review is on it.
    @ObservationIgnored var reviewHold: ReviewHold?
    /// What the language server of the file Review shows does, as a tab's status says.
    package internal(set) var reviewServerStatus = LanguageStatus.none
    /// Whether each language's server is installed, for the files Review shows: on a server the
    /// look is a search of its disk.
    @ObservationIgnored var serverAvailability: [String: LanguageServerAvailability] = [:]
    /// Ends the wait of a rename for its language servers early, as Revoke does.
    @ObservationIgnored var renameWait: AsyncStream<Void>.Continuation?
    /// The starts of the language servers not ready yet, which the corner of the status bar shows, by server.
    @ObservationIgnored var serverStarts: [LanguageServerKey: ServerStart] = [:]
    /// The short name of each language's server, `intelephense` for `php`, as its tabs name it.
    @ObservationIgnored var serverNames: [String: String] = [:]
    /// How long a server starts before its start counts as an activity, unless it tells its progress sooner: one
    /// without progress is ready only once a probe a second after `initialize` answers, past the corner's threshold.
    @ObservationIgnored var serverStartQuiet = Duration.seconds(2)

    nonisolated static let log = DrakkarLog(.editor)
    /// Wait after the last change on disk before listing again: a checkout touches many files.
    static let refreshDelay = Duration.milliseconds(250)

    /// Creates the files of `project`.
    package init(project: ProjectStore, services: FilesServices) {
        self.project = project
        self.services = project.services
        filesServices = services
        copyPath = project.activeTab.map(project.workspace(of:))?.path ?? project.main.path
        search = FileSearch(files: services.files)
        search.store = self
        project.files = self
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        watchTasks.values.forEach { $0.cancel() }
        languageEventsTask?.cancel()
        refreshTasks.values.forEach { $0.cancel() }
        ignoredFilesTasks.values.forEach { $0.cancel() }
        endServerStarts { _ in true }
    }

    // MARK: - Copies

    /// The copies the tree can show: the project's checkout, then its workspaces.
    package var copies: [WorkspaceModel] {
        guard let project else { return [] }
        return [project.main] + project.workspaces
    }

    /// The name of a copy: the branch of the checkout, a workspace's name.
    package func name(of copy: URL) -> String {
        guard let project else { return copy.lastPathComponent }
        if copy == project.main.path { return project.mainName }
        return project.workspace(at: copy)?.name ?? copy.lastPathComponent
    }

    /// The server the project's place is on, which every file tab names as its edits go there; `nil` for this Mac's.
    package var serverName: String? {
        guard let project, project.isServerPlace else { return nil }
        return project.app?.machines.serverName(of: project.place.hostId)
    }

    /// The agent that works in a copy, `nil` when none runs there.
    func agent(in copy: URL) -> AgentKind? {
        guard let project, let workspace = project.workspace(at: copy) else { return nil }
        let panes = project.tabs.filter { $0.workspacePath == workspace.path }.flatMap(\.orderedPanes)
        return panes.first { $0.kind.isAgent }?.kind
    }

    /// True when the project is a git repository or a folder of several: Changes and Review work.
    package var isRepository: Bool {
        project?.repository.hasRepositories ?? false
    }

    /// Lists every copy not listed yet, for Open file's All copies.
    package func loadAllCopies() {
        for copy in copies.map(\.path) where listings[copy]?.isLoaded != true {
            Task { await refresh(copy) }
        }
    }

    private func revealActiveParents() {
        guard let document = active, document.copy == copyPath, project?.isFilesPanelShown != false else { return }
        expandParents(of: document.path)
        treeReveal = TreeReveal(copy: copyPath, path: document.path)
    }

    /// Shows another copy in the tree.
    package func showCopy(_ copy: URL) {
        copyPath = copy
        Task { await refresh(copy) }
    }

    // MARK: - Lifecycle

    /// Lists the shown copy and starts following changes on disk; called when the tree or a file tab appears.
    package func start() {
        if let project, project.workspace(at: copyPath) == nil { copyPath = project.main.path }
        if listings[copyPath]?.isLoaded != true { Task { await refresh(copyPath) } }
        guard !isWatching else { return }
        isWatching = true
        watchGeneration += 1
        followCopies(generation: watchGeneration)
    }

    /// Follows the disk under the project folder and under each copy outside it, again whenever the
    /// copies change: workspaces live in `~/.drakkar/worktrees` by default, which the project folder's
    /// stream does not see.
    private func followCopies(generation: Int) {
        guard isWatching, generation == watchGeneration, let project else { return }
        let roots = withObservationTracking {
            [project.project.root] + copies.filter { $0.availability == .present }.map(\.path)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followCopies(generation: generation) }
        }
        let rootKey = Self.watchKey(project.project.root)
        var wanted: [String: URL] = [:]
        // The project folder's stream already sees the copies inside it.
        for root in roots where !Self.watchKey(root).hasPrefix(rootKey + "/") {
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
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }

    private func handle(_ events: [FileEvent]) {
        projectFilesChanged(events)
        let documents = tabs.map { (id: $0.id, path: $0.url.path(percentEncoded: false)) }
        let copies = Array(listings.keys)
        let onThisMac = !isServerPlace
        // Resolving symlinks touches the disk: it runs off the main actor, once per batch.
        Task { [weak self] in
            let affected = await Self.affected(by: events, documents: documents, copies: copies, onThisMac: onThisMac)
            guard let self else { return }
            // Re-check after await: tabs may have closed; only the ones still open are read.
            for document in self.tabs where affected.documents.contains(document.id) {
                Task { await self.checkDisk(document) }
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
        let normalized = { (path: String) in Self.normalized(path, onThisMac: onThisMac) }
        let rescan = events.contains { $0.flags.contains(.mustRescan) }
        let changed = events.map { (path: normalized($0.path), flags: $0.flags) }
        let paths = Set(changed.map(\.path))
        // A folder moved or removed reports only itself, not the files inside it.
        let gone = events.filter {
            $0.flags.contains(.isDirectory) && !$0.flags.isDisjoint(with: [.renamed, .removed])
        }
        .map { normalized($0.path) + "/" }
        var touched = Set<UUID>()
        for document in documents {
            let path = normalized(document.path)
            guard rescan || paths.contains(path) || gone.contains(where: path.hasPrefix) else { continue }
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
                } else if item.path.hasPrefix(root + "/") {
                    let relative = String(item.path.dropFirst(root.count + 1))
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

    /// Paths as the place's machine reports them, no trailing `/`: on this Mac as FSEvents does, symlinks resolved,
    /// `/private` kept; on a server as written, `.` and `..` taken out: its host tells paths as it was asked of them,
    /// and this Mac's disk knows nothing of the server's links.
    nonisolated static func normalized(_ path: String, onThisMac: Bool) -> String {
        let url = URL(filePath: path)
        let resolved = (onThisMac ? url.resolvingSymlinksInPath() : url.standardizedFileURL).path(percentEncoded: false)
        return resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }

    /// ``normalized(_:onThisMac:)`` on the machine of the store's place.
    func normalized(_ path: String) -> String {
        Self.normalized(path, onThisMac: !isServerPlace)
    }

    /// True when the project's place is on a server.
    var isServerPlace: Bool { project?.isServerPlace ?? false }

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
    package func refresh(_ copy: URL, change: FolderChange = .all, names: Bool = true) async {
        let shown = shownFolders(in: copy)
        let folders: Set<String> =
            switch change {
            case .all: shown
            case .folders(let changed): changed.intersection(shown)
            }
        // The disk shows first; git's colours follow.
        let reading = Task { await readFolders(folders, in: copy) }
        let repositories = repositories(of: copy)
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
            if mainMoved { await refreshWorkspaceChangeBases() }
        } catch {
            // A newer refresh cancelled this one; it is no failure.
            guard !Task.isCancelled else { return }
            Self.log.error("Listing a copy failed", error: error, context: copy.lastPathComponent)
            if listings[copy]?.isLoaded != true { listings[copy, default: Listing()].isLoaded = true }
        }
        await reading.value
        await refreshChangeBases(in: copy)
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
        if status != nil { conflictStateChanged(in: copy) }
        if listing.isListed, ignoredChanged || ignoredFilesTasks[copy] == nil { loadIgnoredFiles(in: copy) }
        return copy == project?.main.path && listing.head != headBefore
    }

    /// Reads the change bases of the workspaces' tabs again after the main checkout's commit moved:
    /// a workspace refresh that ran before the main one compared with the old commit.
    private func refreshWorkspaceChangeBases() async {
        guard let main = project?.main.path else { return }
        let copies = Set(tabs.map(\.copy)).subtracting([main])
        for copy in copies.sorted(by: { $0.path < $1.path }) {
            await refreshChangeBases(in: copy)
        }
    }

    /// Reads the change bases of a copy's tabs again, the ones whose commits moved.
    ///
    /// The base is the file at a commit: while the commits stay, so does the base, and git is not
    /// asked again for every tab on every change on disk.
    private func refreshChangeBases(in copy: URL) async {
        for document in tabs where document.copy == copy && document.content == .text {
            let commits = changeBaseCommits(of: document)
            if let commits, commits == document.changeBaseCommits, document.changeBase != nil { continue }
            await refreshChanges(document)
        }
    }

    /// What a tab's change base was read at: the copy's commit, the main checkout's for a workspace,
    /// and whether git knows the file; `nil` while a commit is unknown.
    func changeBaseCommits(of document: EditorDocument) -> ChangeBaseCommits? {
        guard let project, let listing = listings[document.copy] else { return nil }
        let prefix = place(of: document.path, in: document.copy)?.repository.prefix ?? ""
        guard let head = prefix.isEmpty ? listing.head : listing.projectHeads[prefix] else { return nil }
        let isMain = document.copy == project.main.path
        let mainListing = listings[project.main.path]
        let mainHead = isMain ? nil : prefix.isEmpty ? mainListing?.head : mainListing?.projectHeads[prefix]
        guard isMain || mainHead != nil else { return nil }
        return ChangeBaseCommits(
            path: document.path,
            head: head,
            mainHead: mainHead,
            isUntracked: listing.marks[document.path] == .untracked
        )
    }

    /// Git's lists of a copy's files; `nil` without `again`, when the lists the tree has stand.
    private func list(_ copy: URL, repositories: [CopyRepository], again: Bool) async throws -> FileListing? {
        guard again else { return nil }
        if repositories.contains(where: { !$0.prefix.isEmpty }) {
            return try await listProjects(repositories, in: copy)
        }
        return try await filesServices.files.list(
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
            if !Task.isCancelled { log.error("Lines of deleted files unreadable", error: error) }
            return [:]
        }
    }

    // MARK: - Tabs

    /// The tab shown in the editor.
    package var active: EditorDocument? {
        tabs.first { $0.id == activeID }
    }

    /// How a file opens.
    package enum OpenMode: Sendable {
        /// In its tab if one is open, else in a new tab.
        case tab
        /// Always a new tab, even when one is open.
        case newTab
        /// In its tab if one is open, else in place of the active tab.
        case replacingActive
    }

    /// Opens a file of a copy in an editor tab and shows its copy in the tree.
    ///
    /// - Parameters:
    ///   - path: Path relative to the copy's root.
    ///   - copy: Root of the copy.
    ///   - place: Where to put the caret, such as a search hit.
    ///   - mode: Whether to reuse a tab.
    /// - Returns: The document of the tab.
    @discardableResult
    package func open(
        _ path: String,
        in copy: URL,
        at place: TextReveal.Place? = nil,
        mode: OpenMode = .tab
    ) -> EditorDocument {
        let existing = tabs.first { $0.copy == copy && $0.path == path }
        let wasShown = mode != .newTab && existing != nil && existing === active && copyPath == copy
        let document: EditorDocument
        if let existing, mode != .newTab {
            document = existing
        } else {
            document = EditorDocument(copy: copy, path: path)
            tabs.append(document)
            // A tab with edits not on disk yet is never replaced: they would be lost with it.
            let replaced = active.flatMap { active in
                mode == .replacingActive && !active.isDirty && active.conflict == nil ? active : nil
            }
            // A new tab goes to the end of the strip; one in place of the active file next to it.
            project?.addFileTab(id: document.id, copy: copy, title: document.name, after: replaced?.id)
            if let replaced { removeTab(replaced) }
            Task { await load(document) }
        }
        activate(document)
        // Showing another tab or copy reveals the file on its own; opening the shown tab again
        // changes neither, yet the folders above it may have been closed since.
        if wasShown { revealActiveParents() }
        if let place { document.show(place) }
        return document
    }

    /// Opens an absolute file URL in the copy that contains it.
    ///
    /// - Returns: False when the file is outside the project.
    @discardableResult
    package func open(url: URL, at place: TextReveal.Place? = nil) -> Bool {
        let path = normalized(url.path(percentEncoded: false))
        let containing = copies.map(\.path).sorted { $0.path.count > $1.path.count }.first { copy in
            path.hasPrefix(normalized(copy.path(percentEncoded: false)) + "/")
        }
        guard let copy = containing else { return false }
        let relative = String(path.dropFirst(normalized(copy.path(percentEncoded: false)).count + 1))
        open(relative, in: copy, at: place)
        return true
    }

    /// Brings a file's tab in front, in the Workspaces mode; the tree follows its copy.
    package func activate(_ document: EditorDocument) {
        guard let project, let tab = project.tab(id: document.id) else {
            show(document)
            return
        }
        if project.mode != .workspaces || project.isInboxOpen { project.show(.workspaces) }
        project.activate(tab)
        // The project's tab may be in front already.
        if activeID != document.id { show(document) }
    }

    /// Makes `document` the file in front and shows its copy in the tree.
    private func show(_ document: EditorDocument) {
        if copyPath != document.copy { showCopy(document.copy) }
        activeID = document.id
        // Showing the tab is use of its server, and brings back one the pool stopped or that failed.
        Task { _ = await liveServer(of: document, restartingFailed: true) }
    }

    /// Follows the project's tab in front: a file tab shows its file, any tab its copy in the tree.
    func followActiveTab() {
        guard let project, let tab = project.activeTab else {
            activeID = nil
            return
        }
        if let document = document(id: tab.id) {
            if activeID != document.id || copyPath != document.copy { show(document) }
            tellAsk(document)
            return
        }
        activeID = nil
        let copy = project.workspace(of: tab).path
        if copyPath != copy, tab.retirement == nil { showCopy(copy) }
    }

    /// The open file whose tab has `id`.
    package func document(id: UUID) -> EditorDocument? {
        tabs.first { $0.id == id }
    }

    /// Closes a tab (⌘W) once its edits are on disk.
    ///
    /// Unsaved edits are saved first; the tab closes only when that worked. A tab at the banner
    /// with edits, in Merge… or whose save failed stays open and shows why; one at the
    /// banner without edits closes, as there is nothing to lose.
    package func closeTab(_ document: EditorDocument) {
        guard document.diskMerge == nil, document.conflict == nil || !document.isDirty else {
            activate(document)
            return
        }
        guard document.conflict == nil, document.isDirty || document.saveState != .saved else {
            removeTab(document)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await self.save(document)
            // Re-check after await: the save may have met a change on disk or failed.
            guard !document.isDirty, document.conflict == nil, document.saveState == .saved else {
                if self.tabs.contains(where: { $0 === document }) { self.activate(document) }
                return
            }
            self.removeTab(document)
        }
    }

    /// Closes the active tab.
    package func closeActiveTab() {
        if let active { closeTab(active) }
    }

    /// Closes every tab whose edits are not on disk, without writing them (Don't save).
    package func discardUnsaved() {
        for document in unsavedTabs {
            document.saveTask?.cancel()
            removeTab(document)
        }
    }

    /// Takes a tab away without saving it; the strip shows its neighbour.
    func removeTab(_ document: EditorDocument) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        tabs.remove(at: index)
        if activeID == document.id { activeID = nil }
        close(document)
        project?.removeFileTab(id: document.id)
    }

    /// Lets go of the file of a tab the project took away, such as with its copy, without saving it.
    func forgetTab(id: UUID) {
        guard let document = document(id: id) else { return }
        tabs.removeAll { $0 === document }
        if activeID == id { activeID = nil }
        close(document)
    }

    /// Stops following the disk and the language servers, as the project closes or the app
    /// quits; saving is the caller's, so a "Don't save" answer is kept.
    package func shutdown() async {
        isWatching = false
        watchTasks.values.forEach { $0.cancel() }
        watchTasks = [:]
        refreshTasks.values.forEach { $0.cancel() }
        await stopLanguageServers()
    }

    private func close(_ document: EditorDocument) {
        document.saveTask?.cancel()
        Task { await closeLanguageServer(of: document) }
    }
}

/// A request for the tree to scroll to a file's or folder's row; every request is a new value.
package struct TreeReveal: Sendable, Hashable {
    /// Root of the copy the file is in.
    package let copy: URL
    /// Path relative to the copy; a folder's without the trailing `/`.
    package let path: String
    package let isFolder: Bool
    /// True when the row becomes the tree's selected row, open if a folder, and the tree takes the keyboard.
    package let takesKeyboard: Bool
    private let id = UUID()

    /// Creates a request for `path` in `copy`.
    package init(copy: URL, path: String, isFolder: Bool = false, takesKeyboard: Bool = false) {
        self.copy = copy
        self.path = path
        self.isFolder = isFolder
        self.takesKeyboard = takesKeyboard
    }
}

/// What Delete… in the tree asks about.
package struct DeleteRequest: Sendable, Hashable {
    /// Root of the copy.
    package var copy: URL
    /// Path relative to the copy; a folder's has no trailing `/`.
    package var path: String
    package var isFolder: Bool
    /// True when a tab shows the file, or a file inside the folder.
    package var closesTabs: Bool
    /// Files the tree lists inside the folder; 0 for a file.
    package var fileCount = 0
}
