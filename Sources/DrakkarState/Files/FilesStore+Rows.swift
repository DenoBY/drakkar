import DrakkarCore
import Foundation

/// The rows of the Files tree, its folds, the eye button and the ignored files Open file can add.
extension FilesStore {
    /// Files inside ignored folders Open file reads at most: `node_modules` can hold far more.
    static let ignoredFileLimit = 20_000

    /// The view the tree shows: Changes needs git, so a plain folder shows Project.
    package var shownFilter: TreeFilter {
        isRepository ? filter : .project
    }

    /// True when the shown copy's tree lists ignored files (the eye button released).
    package var showsIgnored: Bool {
        showsIgnored(in: copyPath)
    }

    func showsIgnored(in copy: URL) -> Bool {
        ignoredShown.contains(copy)
    }

    /// The eye button: shows or hides ignored files in the shown copy's tree, until Drakkar quits; hidden by default.
    package func toggleIgnoredShown() {
        let copy = copyPath
        if ignoredShown.remove(copy) == nil { ignoredShown.insert(copy) }
    }

    /// Rows of the tree for the shown copy.
    package var rows: [FileTreeRow] {
        guard let tree = tree(of: copyPath) else { return [] }
        let filter = shownFilter
        return tree.rows(
            filter: filter,
            expanded: (filter == .changes ? expandedChanges[copyPath] : expanded[copyPath]) ?? [],
            showsIgnored: showsIgnored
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
            hidden: hiddenPaths(of: copy),
            isListed: listing.isListed
        )
    }

    /// Folders of `copy` the tree and Open file leave out: worktrees nested in it (the other copies are
    /// shown by the copy picker, not the tree) and, in the main checkout, the in-repository workspaces folder.
    func hiddenPaths(of copy: URL) -> Set<String> {
        guard let project else { return [] }
        var hidden = Set(project.inventory.map { project.nested(in: $0, of: copy) } ?? [])
        if PathKey.normalized(copy) == PathKey.normalized(project.main.path) {
            hidden.insert(project.app?.settings.inRepositoryWorktreesFolder ?? Settings.oldDefaultWorktreesFolder)
        }
        return hidden.subtracting([""])
    }

    /// Number of changed files in the shown copy, for the Changes hint.
    package var changeCount: Int {
        listings[copyPath]?.marks.values.count { $0.isChange } ?? 0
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
        if !unread.isEmpty { Task { await readFolders(unread, in: copy) } }
    }

    /// Expand all of the tree's header: opens every listed folder of the shown view.
    ///
    /// In Project it opens the folders git lists: ignored and tool folders stay closed (folders opened by
    /// hand stay open); the newly shown folders are read from disk.
    package func expandAll() {
        guard let tree = tree(of: copyPath) else { return }
        guard shownFilter == .project else {
            expandedChanges[copyPath] = tree.folders(filter: .changes)
            return
        }
        let folders = tree.folders(filter: .project).filter { !NoisePaths.isNoise($0 + "/") }
        expanded[copyPath] = (expanded[copyPath] ?? []).union(folders)
        readShown(under: "", in: copyPath)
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
        // In Changes Expand all opens every folder; in Project it leaves ignored and tool folders closed.
        let opens: (FileTreeRow) -> Bool = shownFilter == .changes ? \.isFolder : \.opensWithExpandAll
        return TreeFolds(
            canExpand: rows.contains { opens($0) && !$0.isExpanded },
            canCollapse: rows.contains { $0.isFolder && $0.isExpanded }
        )
    }

    /// Select opened file: shows the active tab's file in the tree.
    ///
    /// Switches to the tab's copy, and to Project when Changes leaves the file out, then opens the
    /// folders above it; an ignored file shows the ignored files again.
    /// - Returns: The file's path in its copy; `nil` without an active tab.
    package func revealActive() -> String? {
        guard let document = active else { return nil }
        if document.copy != copyPath { showCopy(document.copy) }
        if filter == .changes, listings[document.copy]?.marks[document.path]?.isChange != true { filter = .project }
        if !showsIgnored, tree(of: document.copy)?.ignored.contains(document.path) == true {
            ignoredShown.insert(document.copy)
        }
        expandParents(of: document.path)
        treeReveal = TreeReveal(copy: copyPath, path: document.path)
        return document.path
    }

    // MARK: - Ignored files for Open file

    /// Whether a path of `copy` is ignored by git, or lies in a tool folder of a plain folder.
    package func isIgnored(_ path: String, in copy: URL) -> Bool {
        tree(of: copy)?.ignored.contains(path) ?? false
    }

    /// Ticks or clears Open file's Include ignored; ticking reads the ignored files of `copy` again.
    package func setQuickOpenIncludesIgnored(_ on: Bool, in copy: URL) {
        quickOpenIncludesIgnored = on
        if on { loadIgnoredFiles(in: copy) }
    }

    /// Reads the files inside the ignored folders of `copy` from disk, for Open file's Include ignored.
    ///
    /// The list is capped at ``ignoredFileLimit``; a newer call for the same copy replaces a read still
    /// running, one for another copy leaves it be.
    package func loadIgnoredFiles(in copy: URL) {
        guard let listing = listings[copy], listing.isLoaded, let tree = tree(of: copy) else { return }
        let entries = listing.ignored.filter { entry in
            !tree.hidden.contains(entry.hasSuffix("/") ? String(entry.dropLast()) : entry)
        }
        let files = filesServices.files
        ignoredFilesTasks[copy]?.cancel()
        ignoredFilesTasks[copy] = Task { [weak self] in
            let found = (try? await files.ignoredFiles(entries, in: copy, limit: Self.ignoredFileLimit)) ?? []
            guard !Task.isCancelled, let self else { return }
            if self.ignoredFiles[copy] != found { self.ignoredFiles[copy] = found }
        }
    }
}
