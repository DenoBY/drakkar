import DrakkarCore
import DrakkarModel
import Foundation

/// The rows of the Files tree, its folds, the eye button and the ignored files Open file and Expand all read.
extension FilesStore {
    /// The view the tree shows: Changes needs git, so a plain folder shows Project.
    package var shownFilter: TreeFilter {
        isRepository ? filter : .project
    }

    /// True when the shown copy's tree lists excluded folders (the eye button pressed).
    package var showsExcluded: Bool {
        showsExcluded(in: copyPath)
    }

    func showsExcluded(in copy: URL) -> Bool {
        excludedShown.contains(copy)
    }

    /// The eye button: shows or hides excluded folders in the shown copy's tree, until Drakkar quits; hidden by
    /// default.
    package func toggleExcludedShown() {
        let copy = copyPath
        if excludedShown.remove(copy) == nil { excludedShown.insert(copy) }
    }

    /// Rows of the tree for the shown copy.
    package var rows: [FileTreeRow] {
        guard let tree = tree(of: copyPath) else { return [] }
        let filter = shownFilter
        return tree.rows(
            filter: filter,
            expanded: (filter == .changes ? expandedChanges[copyPath] : expanded[copyPath]) ?? [],
            showsExcluded: showsExcluded
        )
    }

    /// The listing of `copy` as a tree; `nil` before anything of it was read.
    func tree(of copy: URL) -> FileTree? {
        guard let listing = listings[copy] else { return nil }
        return FileTree(
            contents: listing.contents,
            files: listing.files,
            ignored: listing.ignored,
            marks: listing.marks,
            deletions: listing.deletions,
            hidden: hiddenPaths(of: copy),
            isListed: listing.isListed,
            roots: nestedRoots(of: copy),
            excluded: excludedFolders
        )
    }

    /// The folders the project leaves out of its copies: every project's with its own marks.
    package var excludedFolders: ExcludedFolders {
        project?.excludedFolders ?? .standard
    }

    /// Folders of `copy` the tree and Open file leave out: worktrees nested in it (the other copies are
    /// shown by the copy picker, not the tree) and, in the main checkout, the in-repository workspaces folder.
    func hiddenPaths(of copy: URL) -> Set<String> {
        guard let project else { return [] }
        var hidden = Set(project.inventory.map { project.nested(in: $0, of: copy) } ?? [])
        if PathKey.normalized(copy) == PathKey.normalized(project.main.path) {
            hidden.insert(
                project.app?.settings.inRepositoryWorktreesFolder ?? Settings.inRepositoryDefaultWorktreesFolder
            )
        }
        return hidden.subtracting([""])
    }

    /// Opens or closes a folder row; an opened folder is read from disk again.
    package func toggle(_ row: FileTreeRow) {
        guard row.isFolder, !row.isLoop else { return }
        guard shownFilter == .project else {
            var open = expandedChanges[copyPath] ?? []
            if open.remove(row.path) == nil { open.insert(row.path) }
            expandedChanges[copyPath] = open
            return
        }
        var open = expanded[copyPath] ?? []
        // A joined row (`Sources/Drakkar`) opens and closes every folder it stands for.
        let chain = row.chain
        if open.contains(row.path) {
            open.subtract(chain)
            expanded[copyPath] = open
            return
        }
        open.formUnion(chain)
        expanded[copyPath] = open
        readShown(under: chain.last ?? row.path, in: copyPath)
    }

    /// Opens the folders above `path` so its row shows, in both views (Project and Changes).
    package func expandParents(of path: String) {
        let parents = Self.parents(of: path)
        let openInChanges = expandedChanges[copyPath] ?? []
        let openedInChanges = openInChanges.union(parents)
        if openedInChanges != openInChanges { expandedChanges[copyPath] = openedInChanges }
        let open = expanded[copyPath] ?? []
        let opened = open.union(parents)
        if opened != open { expanded[copyPath] = opened }
        // Go to definition can land in `vendor`: the folders above the file are read, ignored or not.
        let copy = copyPath
        let unread = shownFolders(in: copy).filter { listings[copy]?.contents[$0] == nil }
        if !unread.isEmpty { Task { await treeListings.readFolders(unread, in: copy) } }
    }

    /// Expand all of the tree's header: opens every listed folder of the shown view.
    ///
    /// In Project it opens the folders git lists and the ignored ones with the subfolders the list of ignored
    /// files holds; excluded folders stay closed (folders opened by hand stay open). The newly shown folders
    /// are read from disk. Without the list of ignored files yet, it is read, and its subfolders open once it arrives.
    package func expandAll() {
        let copy = copyPath
        guard let tree = tree(of: copy) else { return }
        guard shownFilter == .project else {
            expandedChanges[copy] = tree.folders(filter: .changes)
            return
        }
        let folders = tree.expandableFolders(ignoredFiles: ignoredFiles[copy] ?? [])
        expanded[copy] = (expanded[copy] ?? []).union(folders)
        readShown(under: "", in: copy)
        let ignoredFolders = listings[copy]?.ignored.filter { $0.hasSuffix("/") && !tree.isExcluded($0) } ?? []
        guard ignoredFiles[copy] == nil, !ignoredFolders.isEmpty else { return }
        // The list is read once the listing arrives; a read still running is waited for, not started again.
        if treeListings.ignoredFilesTasks[copy] == nil { loadIgnoredFiles(in: copy) }
        let loading = treeListings.ignoredFilesTasks[copy]
        Task { [weak self] in
            // A newer listing or Include excluded replaces the read: wait for the latest one, not the cancelled one.
            var waited = loading
            while let task = waited {
                await task.value
                guard let self else { return }
                let latest = self.treeListings.ignoredFilesTasks[copy]
                waited = self.ignoredFiles[copy] == nil && latest != task ? latest : nil
            }
            // Re-check after await: a fold since the click, or the copy gone, leaves the tree as it is.
            guard let self, let opened = self.expanded[copy], opened.isSuperset(of: folders),
                let tree = self.tree(of: copy)
            else { return }
            let more = tree.expandableFolders(ignoredFiles: self.ignoredFiles[copy] ?? []).subtracting(opened)
            guard !more.isEmpty else { return }
            self.expanded[copy] = opened.union(more)
            self.readShown(under: "", in: copy)
        }
    }

    /// Collapse all of the tree's header: closes every folder of the shown view.
    package func collapseAll() {
        guard shownFilter == .project else {
            expandedChanges[copyPath] = nil
            return
        }
        expanded[copyPath] = nil
    }

    /// What Expand all and Collapse all can do on `rows`, the rows the tree shows.
    package func folds(of rows: [FileTreeRow]) -> TreeFolds {
        let canCollapse = rows.contains { $0.isFolder && $0.isExpanded }
        // In Changes Expand all opens every folder.
        guard shownFilter == .project else {
            return TreeFolds(canExpand: rows.contains { $0.isFolder && !$0.isExpanded }, canCollapse: canCollapse)
        }
        // In Project only the folders Expand all would open count: once they are open, the button goes off.
        let closed = rows.filter { $0.opensWithExpandAll && !$0.isExpanded }
        guard !closed.isEmpty, let tree = tree(of: copyPath) else {
            return TreeFolds(canExpand: false, canCollapse: canCollapse)
        }
        let opens = tree.expandableFolders(ignoredFiles: ignoredFiles[copyPath] ?? [])
        return TreeFolds(canExpand: closed.contains { opens.contains($0.path) }, canCollapse: canCollapse)
    }

    /// Select opened file: shows the active tab's file in the tree.
    ///
    /// Switches to the tab's copy, and to Project when Changes leaves the file out, then opens the
    /// folders above it; a file in an excluded folder shows the excluded folders again.
    /// - Returns: The file's path in its copy; `nil` without an active tab.
    package func revealActive() -> String? {
        guard let document = active else { return nil }
        if document.copy != copyPath { showCopy(document.copy) }
        if filter == .changes, listings[document.copy]?.marks[document.path]?.isChange != true { filter = .project }
        if !showsExcluded, tree(of: document.copy)?.isExcluded(document.path) == true {
            excludedShown.insert(document.copy)
        }
        expandParents(of: document.path)
        treeReveal = TreeReveal(copy: copyPath, path: document.path)
        return document.path
    }

    /// Open file's ↵ on a folder: shows the Files panel with the folder of `copy` open and selected in its tree, the
    /// keyboard in the tree.
    ///
    /// Switches the tree to `copy` and to Project, and shows the excluded folders when the folder lies in one.
    package func revealFolder(_ path: String, in copy: URL) {
        project?.showFilesPanel()
        if copy != copyPath { showCopy(copy) }
        if filter != .project { filter = .project }
        if !showsExcluded(in: copy), tree(of: copy)?.isExcluded(path + "/") == true { excludedShown.insert(copy) }
        // The folder opens first: opening the folders above reads every folder shown, its own too.
        expanded[copy, default: []].insert(path)
        expandParents(of: path)
        treeReveal = TreeReveal(copy: copy, path: path, isFolder: true, takesKeyboard: true)
    }

    /// Whether the tree has read what the row of `reveal` comes from.
    ///
    /// That is git's listing of the copy, the folders above the path and a folder's own: a row still missing then
    /// shows only after what the user does next.
    package func hasListed(_ reveal: TreeReveal) -> Bool {
        guard let listing = listings[reveal.copy], listing.isLoaded else { return false }
        let folders = [""] + Self.parents(of: reveal.path) + (reveal.isFolder ? [reveal.path] : [])
        return folders.allSatisfy { listing.contents[$0] != nil }
    }

    // MARK: - Ignored files for Open file

    /// Git's ignored entries of `copy`, for the folders Open file lists: those the tree never shows left out.
    package func quickOpenIgnored(in copy: URL) -> [String] {
        guard let listing = listings[copy] else { return [] }
        let hidden = hiddenPaths(of: copy)
        return listing.ignored.filter { !hidden.contains(PathKey.plain($0)) }
    }

    /// Whether a path of `copy` is ignored by git, or lies in a tool folder of a plain folder.
    package func isIgnored(_ path: String, in copy: URL) -> Bool {
        tree(of: copy)?.ignored.contains(path) ?? false
    }

    /// Ticks or clears Open file's Include excluded, and reads the ignored files of `copy` again with or
    /// without the excluded folders.
    package func setQuickOpenIncludesExcluded(_ on: Bool, in copy: URL) {
        quickOpenIncludesExcluded = on
        loadIgnoredFiles(in: copy)
    }

    // MARK: - Folders shown

    /// The folders of `copy` Project shows: the root (`""`) and every open folder whose parents are open.
    func shownFolders(in copy: URL) -> Set<String> {
        let open = expanded[copy] ?? []
        var shown: Set<String> = [""]
        for folder in open where Self.parents(of: folder).allSatisfy(open.contains) {
            shown.insert(folder)
        }
        return shown
    }

    /// The folders above a path, outermost first: `a/b/c` → `a`, `a/b`.
    static func parents(of path: String) -> [String] {
        var parents: [String] = []
        var folder = ""
        for part in path.split(separator: "/").dropLast() {
            folder += (folder.isEmpty ? "" : "/") + part
            parents.append(folder)
        }
        return parents
    }

    /// Reads shown folders of `copy` that are inside `top` (or are `top`), as a folder opens.
    func readShown(under top: String, in copy: URL) {
        let folders = shownFolders(in: copy).filter { top.isEmpty || PathKey.isWithin($0, top) }
        guard !folders.isEmpty else { return }
        Task { await treeListings.readFolders(folders, in: copy) }
    }

    /// An open folder that turns out to hold one folder only opens it too: the row shows both, `Sources/Drakkar`.
    func openChains(_ folders: Set<String>, in copy: URL) async {
        guard let tree = tree(of: copy) else { return }
        var open = expanded[copy] ?? []
        var next: Set<String> = []
        for folder in folders where open.contains(folder) {
            guard let only = tree.onlyFolder(in: folder, showsExcluded: showsExcluded(in: copy)) else { continue }
            if open.insert(only).inserted { next.insert(only) }
        }
        guard !next.isEmpty else { return }
        expanded[copy] = open
        await treeListings.readFolders(next, in: copy)
    }
}
