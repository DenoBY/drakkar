import DrakkarCore
import DrakkarServices
import Foundation
import Observation
import os

/// The Files mode of one project: the tree of one copy, editor tabs, Open file and Find in files.
///
/// A copy is the project's own checkout or a workspace worktree. The tree shows one copy at a
/// time and follows the active editor tab; a tab is one file in one copy.
@Observable
package final class FilesStore {
    /// What the tree knows about one copy.
    package struct Listing: Sendable, Hashable {
        package var files: [String] = []
        package var ignored: [String] = []
        package var marks: [String: GitMark] = [:]
        /// Ignored folders read from disk while they are open, by path without the trailing `/`.
        package var ignoredContents: [String: [FolderEntry]] = [:]
        /// False until the first listing arrived.
        package var isLoaded = false
    }

    /// The project the store belongs to; the store does not keep it alive.
    package private(set) weak var project: ProjectStore?
    /// Root of the copy the tree shows.
    package internal(set) var copyPath: URL {
        didSet { if copyPath != oldValue { revealActiveParents() } }
    }
    /// `All | Changes`.
    package var filter: TreeFilter = .all
    package internal(set) var listings: [URL: Listing] = [:]
    /// Folders opened in All per copy, paths without the trailing `/`; everything starts closed.
    package internal(set) var expanded: [URL: Set<String>] = [:]
    /// Folders opened in Changes per copy; like All, everything starts closed.
    package internal(set) var expandedChanges: [URL: Set<String>] = [:]
    /// Editor tabs, left to right.
    package internal(set) var tabs: [EditorDocument] = []
    /// Showing another tab, or the tree showing the copy of the active tab again, opens the folders above its file.
    package internal(set) var activeID: UUID? {
        didSet { if activeID != oldValue { revealActiveParents() } }
    }
    /// The latest file whose row the tree should scroll to, once the row is listed.
    package internal(set) var treeReveal: TreeReveal?
    /// The tree row being renamed: a path in the shown copy.
    package internal(set) var renaming: String?
    /// The folder of the New file row in the shown copy, `""` for the root.
    package internal(set) var newFileFolder: String?
    /// The file or folder Delete… asks about.
    package internal(set) var deleteRequest: DeleteRequest?
    /// Find in files: query, scope and results.
    package let search: FileSearch
    /// Ignored folders per copy whose first read is slow enough for the tree to say Loading….
    package internal(set) var loadingFolders: [URL: Set<String>] = [:]
    /// Editor, Split or Preview of each Markdown file shown other than in Editor, while Drakkar runs.
    package internal(set) var markdownModes: [MarkdownModeKey: MarkdownViewMode] = [:]

    @ObservationIgnored let services: StoreServices
    @ObservationIgnored let filesServices: FilesServices
    @ObservationIgnored var watchTask: Task<Void, Never>?
    @ObservationIgnored var refreshTasks: [URL: Task<Void, Never>] = [:]
    /// Ignored folders per copy being read from disk now.
    @ObservationIgnored var readingFolders: [URL: Set<String>] = [:]
    @ObservationIgnored var languageServers: (any LanguageServerProvider)?
    @ObservationIgnored var languageEventsTask: Task<Void, Never>?
    /// Places before each Go to definition; ``navigate(back:)`` walks them.
    @ObservationIgnored var history: [EditorLocation] = []
    @ObservationIgnored var historyIndex = 0

    static let log = Logger(subsystem: "dev.drakkar", category: "files")
    /// Wait after the last change on disk before listing again: a checkout touches many files.
    static let refreshDelay = Duration.milliseconds(250)

    /// Creates the Files mode of `project`.
    package init(project: ProjectStore, services: FilesServices) {
        self.project = project
        self.services = project.services
        filesServices = services
        copyPath = project.activeTab.map(project.workspace(of:))?.path ?? project.main.path
        search = FileSearch(files: services.files)
        search.store = self
    }

    isolated deinit {
        watchTask?.cancel()
        languageEventsTask?.cancel()
        refreshTasks.values.forEach { $0.cancel() }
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

    /// The agent that works in a copy (`claude`), `nil` when none runs there.
    func agent(in copy: URL) -> String? {
        guard let project, let workspace = project.workspace(at: copy) else { return nil }
        let panes = project.tabs.filter { $0.workspacePath == workspace.path }.flatMap(\.orderedPanes)
        return panes.contains { $0.kind == .claude } ? AgentKind.claude.rawValue : nil
    }

    /// True when the project is a git repository.
    package var isRepository: Bool {
        project?.repository.isGit ?? false
    }

    /// Lists every copy not listed yet, for Open file's All copies.
    package func loadAllCopies() {
        for copy in copies.map(\.path) where listings[copy]?.isLoaded != true {
            Task { await refresh(copy) }
        }
    }

    private func revealActiveParents() {
        guard let document = active, document.copy == copyPath else { return }
        expandParents(of: document.path)
        treeReveal = TreeReveal(copy: copyPath, path: document.path)
    }

    /// Shows another copy in the tree.
    package func showCopy(_ copy: URL) {
        copyPath = copy
        Task { await refresh(copy) }
    }

    // MARK: - Lifecycle

    /// Lists the shown copy and starts following changes on disk; called when the mode appears.
    package func start() {
        if let project, project.workspace(at: copyPath) == nil { copyPath = project.main.path }
        if listings[copyPath]?.isLoaded != true { Task { await refresh(copyPath) } }
        guard watchTask == nil, let project else { return }
        // Workspaces live inside the project folder, so one stream covers every copy.
        let changes = services.fileWatcher.changes(under: project.project.root, latency: .milliseconds(200))
        watchTask = Task { [weak self] in
            for await events in changes {
                guard let self else { return }
                self.handle(events)
            }
        }
    }

    private func handle(_ events: [FileEvent]) {
        let documents = tabs.map { (id: $0.id, path: $0.url.path(percentEncoded: false)) }
        let copies = Array(listings.keys)
        // Resolving symlinks touches the disk: it runs off the main actor, once per batch.
        Task { [weak self] in
            let affected = await Self.affected(by: events, documents: documents, copies: copies)
            guard let self else { return }
            // Re-check after await: tabs may have closed; only the ones still open are read.
            for document in self.tabs where affected.documents.contains(document.id) {
                Task { await self.checkDisk(document) }
            }
            for copy in affected.copies { self.scheduleRefresh(copy) }
        }
    }

    /// The open files and listed copies a batch of events touches.
    @concurrent
    nonisolated static func affected(
        by events: [FileEvent],
        documents: [(id: UUID, path: String)],
        copies: [URL]
    ) async -> (documents: Set<UUID>, copies: Set<URL>) {
        let rescan = events.contains { $0.flags.contains(.mustRescan) }
        let paths = Set(events.map { normalized($0.path) })
        var touched = Set<UUID>()
        for document in documents where rescan || paths.contains(normalized(document.path)) {
            touched.insert(document.id)
        }
        var refreshed = Set<URL>()
        for copy in copies {
            let root = normalized(copy.path(percentEncoded: false)) + "/"
            if rescan || paths.contains(where: { $0.hasPrefix(root) }) { refreshed.insert(copy) }
        }
        return (touched, refreshed)
    }

    /// Paths as FSEvents reports them: symlinks resolved, `/private` kept, no trailing `/`.
    nonisolated static func normalized(_ path: String) -> String {
        let resolved = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
        return resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }

    private func scheduleRefresh(_ copy: URL) {
        refreshTasks[copy]?.cancel()
        refreshTasks[copy] = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled, let self else { return }
            await self.refresh(copy)
        }
    }

    /// Lists a copy's files and reads its git status.
    package func refresh(_ copy: URL) async {
        let isRepository = isRepository
        async let listed = filesServices.files.list(in: copy, isRepository: isRepository)
        async let status: StatusSnapshot? = isRepository ? services.git.status(in: copy) : nil
        do {
            let files = try await listed
            let snapshot = try? await status
            var listing = listings[copy] ?? Listing()
            listing.files = files.files
            listing.ignored = files.ignored
            listing.marks = Self.marks(snapshot)
            listing.isLoaded = true
            if listings[copy] != listing { listings[copy] = listing }
            await rereadIgnoredFolders(in: copy)
        } catch {
            Self.log.error("Listing \(copy.lastPathComponent) failed: \(String(describing: error))")
            if listings[copy] == nil { listings[copy] = Listing(isLoaded: true) }
        }
        for document in tabs where document.copy == copy && document.content == .text {
            await refreshChanges(document)
        }
    }

    private static func marks(_ snapshot: StatusSnapshot?) -> [String: GitMark] {
        guard let snapshot else { return [:] }
        var marks: [String: GitMark] = [:]
        for change in snapshot.changes where change.kind != .deleted {
            marks[change.path] = GitMark(change.kind)
        }
        for path in snapshot.ignored { marks[path] = .ignored }
        return marks
    }

    // MARK: - Tree

    /// Rows of the tree for the shown copy.
    package var rows: [FileTreeRow] {
        guard let tree else { return [] }
        let hideNoise = project?.app?.settings.hideNoiseInFileTree ?? true
        return tree.rows(
            filter: filter,
            expanded: (filter == .changes ? expandedChanges[copyPath] : expanded[copyPath]) ?? [],
            hideNoise: hideNoise
        )
    }

    /// The listing of the shown copy as a tree; `nil` before it is listed.
    private var tree: FileTree? {
        guard let listing = listings[copyPath] else { return nil }
        // The workspaces' folder holds the other copies; the copy picker shows them, not the tree.
        let worktrees = (project?.app?.settings.worktreesFolder ?? ".worktrees") + "/"
        return FileTree(
            files: listing.files.filter { !$0.hasPrefix(worktrees) },
            ignored: listing.ignored.filter { $0 != worktrees && !$0.hasPrefix(worktrees) },
            ignoredContents: listing.ignoredContents,
            marks: listing.marks
        )
    }

    /// Number of changed files in the shown copy, for the Changes hint.
    package var changeCount: Int {
        listings[copyPath]?.marks.values.count { $0.isChange } ?? 0
    }

    /// Opens or closes a folder row.
    package func toggle(_ row: FileTreeRow) {
        guard row.isFolder else { return }
        guard filter == .all else {
            var open = expandedChanges[copyPath] ?? []
            if open.remove(row.path) == nil { open.insert(row.path) }
            expandedChanges[copyPath] = open
            return
        }
        var open = expanded[copyPath] ?? []
        if open.contains(row.path) {
            open.remove(row.path)
        } else {
            open.insert(row.path)
        }
        expanded[copyPath] = open
        if row.mark == .ignored { readIgnoredFolders(in: copyPath) }
    }

    /// Opens the folders above `path` so its row shows, in both views (All and Changes).
    package func expandParents(of path: String) {
        var parents: [String] = []
        var folder = ""
        for part in path.split(separator: "/").dropLast() {
            folder += (folder.isEmpty ? "" : "/") + part
            parents.append(folder)
        }
        let openInChanges = expandedChanges[copyPath] ?? []
        let openedInChanges = openInChanges.union(parents)
        if openedInChanges != openInChanges { expandedChanges[copyPath] = openedInChanges }
        let open = expanded[copyPath] ?? []
        let opened = open.union(parents)
        if opened != open { expanded[copyPath] = opened }
        // Go to definition can land in `vendor`: the ignored folders above the file are read.
        readIgnoredFolders(in: copyPath)
    }

    /// Expand all of the tree's header: opens every listed folder of the shown view.
    ///
    /// In All it works on the listing already in memory: ignored and tool folders stay closed (folders
    /// opened by hand stay open), nothing is read from disk.
    package func expandAll() {
        guard filter == .all else {
            expandedChanges[copyPath] = tree?.folders(filter: .changes)
            return
        }
        guard let tree else { return }
        let folders = tree.folders(filter: .all).filter { !NoisePaths.isNoise($0 + "/") }
        expanded[copyPath] = (expanded[copyPath] ?? []).union(folders)
    }

    /// Collapse all of the tree's header: closes every folder of the shown view.
    package func collapseAll() {
        guard filter == .all else {
            expandedChanges[copyPath] = nil
            return
        }
        expanded[copyPath] = nil
    }

    /// What Expand all and Collapse all can do on `rows`, the rows the tree shows.
    package func folds(of rows: [FileTreeRow]) -> TreeFolds {
        // In Changes Expand all opens every folder; in All it leaves ignored and tool folders closed.
        let opens: (FileTreeRow) -> Bool = filter == .changes ? \.isFolder : \.opensWithExpandAll
        return TreeFolds(
            canExpand: rows.contains { opens($0) && !$0.isExpanded },
            canCollapse: rows.contains { $0.isFolder && $0.isExpanded }
        )
    }

    /// Select opened file: shows the active tab's file in the tree.
    ///
    /// Switches to the tab's copy, and to All when Changes leaves the file out, then opens the folders
    /// above it.
    /// - Returns: The file's path in its copy; `nil` without an active tab.
    package func revealActive() -> String? {
        guard let document = active else { return nil }
        if document.copy != copyPath { showCopy(document.copy) }
        if filter == .changes, listings[document.copy]?.marks[document.path]?.isChange != true { filter = .all }
        expandParents(of: document.path)
        treeReveal = TreeReveal(copy: copyPath, path: document.path)
        return document.path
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
        project?.show(.files)
        let existing = tabs.first { $0.copy == copy && $0.path == path }
        let wasShown = mode != .newTab && existing != nil && existing === active && copyPath == copy
        let document: EditorDocument
        if let existing, mode != .newTab {
            document = existing
        } else {
            document = EditorDocument(copy: copy, path: path)
            // A tab with edits not on disk yet is never replaced: they would be lost with it.
            if mode == .replacingActive, let active, !active.isDirty, active.conflict == nil,
                let index = tabs.firstIndex(where: { $0 === active })
            {
                tabs[index] = document
                close(active)
            } else if let active, let index = tabs.firstIndex(where: { $0 === active }) {
                tabs.insert(document, at: index + 1)
            } else {
                tabs.append(document)
            }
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
        let path = Self.normalized(url.path(percentEncoded: false))
        let containing = copies.map(\.path).sorted { $0.path.count > $1.path.count }.first { copy in
            path.hasPrefix(Self.normalized(copy.path(percentEncoded: false)) + "/")
        }
        guard let copy = containing else { return false }
        let relative = String(path.dropFirst(Self.normalized(copy.path(percentEncoded: false)).count + 1))
        open(relative, in: copy, at: place)
        return true
    }

    /// Shows a tab; the tree follows its copy.
    package func activate(_ document: EditorDocument) {
        if copyPath != document.copy { showCopy(document.copy) }
        activeID = document.id
    }

    /// Closes a tab (⌘W) once its edits are on disk.
    ///
    /// Unsaved edits are saved first; the tab closes only when that worked. A tab at the banner,
    /// in the comparison or whose save failed stays open and shows why.
    package func closeTab(_ document: EditorDocument) {
        guard document.conflict == nil, document.merge == nil else {
            activate(document)
            return
        }
        guard document.isDirty || document.saveState != .saved else {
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

    /// Takes a tab away without saving it.
    func removeTab(_ document: EditorDocument) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        tabs.remove(at: index)
        if activeID == document.id {
            let next = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
            if let next, next.copy != copyPath { showCopy(next.copy) }
            activeID = next?.id
        }
        close(document)
    }

    /// Stops following the disk and the language servers, as the project closes or the app
    /// quits; saving is the caller's, so a "Don't save" answer is kept.
    package func shutdown() async {
        watchTask?.cancel()
        watchTask = nil
        refreshTasks.values.forEach { $0.cancel() }
        await stopLanguageServers()
    }

    /// Shows the tab `offset` places from the active one.
    package func selectTab(by offset: Int) {
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex { $0.id == activeID } ?? 0
        activate(tabs[(index + offset + tabs.count) % tabs.count])
    }

    private func close(_ document: EditorDocument) {
        document.saveTask?.cancel()
        Task { await closeLanguageServer(of: document) }
    }
}

/// A request for the tree to scroll to a file's row; every request is a new value.
package struct TreeReveal: Sendable, Hashable {
    /// Root of the copy the file is in.
    package let copy: URL
    /// Path relative to the copy.
    package let path: String
    private let id = UUID()

    /// Creates a request for `path` in `copy`.
    package init(copy: URL, path: String) {
        self.copy = copy
        self.path = path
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
