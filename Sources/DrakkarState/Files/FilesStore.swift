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
    /// Folders opened in Project per copy, paths without the trailing `/`; everything starts closed.
    package internal(set) var expanded: [URL: Set<String>] = [:]
    /// Copies whose tree lists excluded folders (the eye button); excluded folders are hidden by default.
    package internal(set) var excludedShown: Set<URL> = []
    /// Open file's Include excluded box, kept while Drakkar runs.
    package internal(set) var quickOpenIncludesExcluded = false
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
    /// The language servers of the file tabs and of the file Review shows.
    package let languages: FileLanguageServers
    /// What the tree knows of each copy, and the watch on the disk that keeps it current.
    package let treeListings: TreeListings
    /// Editor, Split or Preview of each file with a preview switched from where it starts, while Drakkar runs.
    package internal(set) var markdownModes: [MarkdownModeKey: MarkdownViewMode] = [:]
    /// The delimiter picked in the status bar for each CSV or TSV file, in place of the one found, while Drakkar runs.
    package internal(set) var tableDelimiters: [MarkdownModeKey: CSVDelimiter] = [:]
    /// Column widths dragged in each CSV or TSV file's table, by column, while Drakkar runs.
    @ObservationIgnored package internal(set) var tableWidths: [MarkdownModeKey: [Int: Double]] = [:]

    @ObservationIgnored private(set) var services: StoreServices
    @ObservationIgnored private(set) var filesServices: FilesServices
    /// How long a write runs before the file counts as saving; a quick write would only flicker.
    @ObservationIgnored var savingIndicatorDelay = Duration.milliseconds(500)

    nonisolated static let log = DrakkarLog(.editor)

    /// Creates the files of `project`.
    package init(project: ProjectStore, services: FilesServices) {
        var services = services
        services.files = services.files.serving(project: project.project.root)
        self.project = project
        self.services = project.services
        filesServices = services
        copyPath = project.activeTab.map(project.workspace(of:))?.path ?? project.main.path
        search = FileSearch(files: services.files)
        languages = FileLanguageServers(services: services)
        treeListings = TreeListings(services: project.services, files: services.files)
        search.store = self
        languages.store = self
        treeListings.store = self
        project.files = self
    }

    /// Goes on over the services of `project`, its place's over the new client of its server
    /// (``ProjectStore/take(_:)``): reads, saves, the tree and the language servers go through it.
    func takeServices(of project: ProjectStore) {
        guard let files = project.placeScreens?.files else { return }
        services = project.services
        filesServices = files
        search.files = files.files
        treeListings.take(project.services, files: files.files)
        let languages = languages
        Task { await languages.take(files) }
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
        treeListings.watch()
    }

    /// What the tree knows of each copy, by its root.
    package var listings: [URL: Listing] { treeListings.listings }

    /// Files inside ignored entries per copy, for Open file and Expand all.
    package var ignoredFiles: [URL: [String]] { treeListings.ignoredFiles }

    /// Lists a copy's files, reads its git status and reads its shown folders from disk again.
    ///
    /// - Parameters:
    ///   - copy: Root of the copy.
    ///   - change: The folders changed on disk; only the shown ones among them are read.
    ///   - names: False when the files on disk were only rewritten: git's lists of them stay, and only
    ///     its status is read again.
    package func refresh(_ copy: URL, change: FolderChange = .all, names: Bool = true) async {
        await treeListings.refresh(copy, change: change, names: names)
    }

    /// Reads the files inside the ignored entries of `copy` from disk, for Open file and Expand all.
    package func loadIgnoredFiles(in copy: URL) {
        treeListings.loadIgnoredFiles(in: copy)
    }

    /// Paths as the place's machine reports them, no trailing `/`: on this Mac as FSEvents does, links resolved as far
    /// as the path exists, so a removed file keeps the `/private/var` of its folder; on a server as written, `.` and
    /// `..` taken out: its host tells paths as it was asked of them, and this Mac's disk knows nothing of the server's
    /// links.
    nonisolated static func normalized(_ path: String, onThisMac: Bool) -> String {
        onThisMac ? PathKey.real(path) : PathKey.standard(URL(filePath: path))
    }

    /// ``normalized(_:onThisMac:)`` on the machine of the store's place.
    func normalized(_ path: String) -> String {
        Self.normalized(path, onThisMac: !isServerPlace)
    }

    /// True when the project's place is on a server.
    var isServerPlace: Bool { project?.isServerPlace ?? false }

    /// Reads the change bases of the workspaces' tabs again after the main checkout's commit moved:
    /// a workspace refresh that ran before the main one compared with the old commit.
    func refreshWorkspaceChangeBases() async {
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
    func refreshChangeBases(in copy: URL) async {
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
        for copy in copies.map(\.path).sorted(by: { $0.path.count > $1.path.count }) {
            let root = normalized(copy.path(percentEncoded: false))
            guard let relative = PathKey.relative(path, to: root), !relative.isEmpty else { continue }
            open(relative, in: copy, at: place)
            return true
        }
        return false
    }

    /// The copy and relative path of an absolute file URL inside the project.
    func locate(_ url: URL) -> (copy: URL, path: String)? {
        let path = normalized(url.path(percentEncoded: false))
        let copies = copies.map(\.path).sorted { $0.path.count > $1.path.count }
        for copy in copies {
            let root = normalized(copy.path(percentEncoded: false))
            if let inner = PathKey.relative(path, to: root), !inner.isEmpty { return (copy, inner) }
        }
        return nil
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
        Task { _ = await languages.liveServer(of: document, restartingFailed: true) }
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
        if copyPath != copy { showCopy(copy) }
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
        treeListings.stopWatching()
        await languages.stopLanguageServers()
    }

    private func close(_ document: EditorDocument) {
        document.saveTask?.cancel()
        Task { await languages.closeLanguageServer(of: document) }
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
