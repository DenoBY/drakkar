import AppKit
import DrakkarModel
import DrakkarState

/// The right-click menus of CHANGED FILES: a file, a folder (its changed files, counted), the
/// UNVERSIONED group and the header.
@MainActor
enum ReviewTreeMenu {
    /// What the menu leads to outside the review store.
    struct Links {
        /// Opens a file in its file tab.
        var openFile: (URL) -> Void
        /// The window the "Copied …" notice goes to.
        var window: () -> NSWindow?
        /// Opens the Ask panel about a file of the copy, by its path from the root.
        var askAbout: (String) -> Void = { _ in }
    }

    static func entries(
        _ scope: ReviewScope,
        store: ReviewStore,
        links: Links,
        keymap: [String: String] = [:],
        rollbackRefusal: String? = nil
    ) -> [MenuEntry] {
        let files = store.files(in: scope)
        guard let first = files.first else { return [] }
        if store.shownCommit != nil { return commitEntries(scope, store: store, links: links, keymap: keymap) }
        let untracked = ReviewFileActions.untracked(files)
        var rollback = rollbackItem(scope, store: store, files: files)
        if let rollbackRefusal {
            rollback.isEnabled = false
            rollback.hint = rollbackRefusal
        }
        let addToGit = addItem(scope, store: store, count: untracked.count)
        switch scope {
        case .all, .project:
            // Add to git lives on the UNVERSIONED group.
            return [.item(rollback)]
        case .unversioned, .projectUnversioned:
            // The group is no folder: nothing to copy or reveal.
            return [.item(addToGit), .item(deleteItem(scope, files: files, store: store, keymap: keymap))]
        case .file, .folder, .unversionedFolder:
            break
        }
        var entries: [MenuEntry] = []
        if case .file(let path) = scope, first.kind != .deleted, let url = store.url(of: path) {
            let open = MenuItem("Open in editor", icon: .file, key: "i") { links.openFile(url) }
            let ask = MenuItem(AskPanelText.askAbout(nil), icon: .ask) { links.askAbout(path) }
            entries += [.item(open), .item(ask), .divider]
        }
        if !untracked.isEmpty { entries.append(.item(addToGit)) }
        entries.append(.item(rollback))
        entries += [.item(deleteItem(scope, files: files, store: store, keymap: keymap)), .divider]
        guard let path = scope.path, let url = store.url(of: path) else { return entries }
        func item(_ command: TreeCommand, _ title: String, _ icon: Icon, hint: String?) -> MenuEntry {
            .item(
                MenuItem(title, icon: icon, key: Keymap.keys(of: command, in: keymap), hint: hint) { [weak store] in
                    guard let store else { return }
                    perform(command, scope, store: store, window: links.window())
                }
            )
        }
        let reference = TreeActions.reference(path, isFolder: isFolder(scope))
        entries += [
            item(.copyPath, "Copy path", .copy, hint: url.path(percentEncoded: false)),
            item(
                .copyReference,
                TreeCommand.copyReference.command.name,
                .at,
                hint: "Copies \(reference) for an agent prompt"
            ),
        ]
        if store.reviewedProject?.isServerPlace == false {
            entries.append(item(.reveal, "Reveal in Finder", .reveal, hint: nil))
        }
        return entries
    }

    /// The menu of a row of a commit shown, read-only as the Git log's files are: Copy path and Copy @path; the file
    /// may be gone since the commit, so there is no Reveal in Finder.
    private static func commitEntries(
        _ scope: ReviewScope,
        store: ReviewStore,
        links: Links,
        keymap: [String: String]
    ) -> [MenuEntry] {
        guard let path = scope.path, let url = store.url(of: path) else { return [] }
        func item(_ command: TreeCommand, _ icon: Icon, hint: String) -> MenuEntry {
            let key = Keymap.keys(of: command, in: keymap)
            return .item(
                MenuItem(command.command.name, icon: icon, key: key, hint: hint) { [weak store] in
                    guard let store else { return }
                    perform(command, scope, store: store, window: links.window())
                }
            )
        }
        let reference = TreeActions.reference(path, isFolder: isFolder(scope))
        return [
            item(.copyPath, .copy, hint: url.path(percentEncoded: false)),
            item(.copyReference, .at, hint: "Copies \(reference) for an agent prompt"),
        ]
    }

    /// A tree command on the row of `scope`, from its menu or its shortcut; Rename… has no place here, and a commit
    /// shown is only copied from.
    static func perform(_ command: TreeCommand, _ scope: ReviewScope, store: ReviewStore, window: NSWindow?) {
        if store.shownCommit != nil, command != .copyPath, command != .copyReference { return }
        if command == .delete {
            if store.files(in: scope).contains(where: { $0.kind != .deleted }) { store.beginTrash(scope) }
            return
        }
        guard let path = scope.path, let url = store.url(of: path) else { return }
        let absolute = url.path(percentEncoded: false)
        switch command {
        case .copyPath:
            let file = store.reviewedProject?.isServerPlace == false ? url : nil
            CopyNotice.copy(absolute, as: isFolder(scope) ? .folderPath : .path, in: window, file: file)
        case .copyReference:
            CopyNotice.copy(TreeActions.reference(path, isFolder: isFolder(scope)), as: .reference, in: window)
        case .reveal:
            // A server's file is not on this Mac: Finder has nothing to show.
            if store.reviewedProject?.isServerPlace == false { TreeActions.reveal(absolute) }
        case .delete, .rename: break
        }
    }

    /// Delete… of the files of `scope`, counted for more than one file.
    ///
    /// The group's shows its count where the shortcut would be, as its Add to git does; ⌫ works on it all the same.
    private static func deleteItem(
        _ scope: ReviewScope,
        files: [ReviewFile],
        store: ReviewStore,
        keymap: [String: String]
    ) -> MenuItem {
        var delete = MenuItem(
            "Delete…",
            icon: .trash,
            key: scope.isUnversionedGroup ? nil : Keymap.keys(of: .delete, in: keymap)
        ) { [weak store] in
            guard let store else { return }
            perform(.delete, scope, store: store, window: nil)
        }
        delete.isDestructive = true
        delete.isEnabled = files.contains { $0.kind != .deleted }
        if files.count > 1 || scope.isUnversionedGroup {
            delete.note = plural(files.count, "file", "files")
        }
        return delete
    }

    /// Rollback… of `files`: only uncommitted changes go back, so files changed only in commits have nothing to roll back.
    private static func rollbackItem(_ scope: ReviewScope, store: ReviewStore, files: [ReviewFile]) -> MenuItem {
        let title: String
        if case .all = scope { title = "Rollback all…" } else { title = "Rollback…" }
        var item = MenuItem(title, icon: .rollback, key: "⌥⌘Z") { [weak store] in
            guard let store else { return }
            Task { await store.beginRollback(scope) }
        }
        item.isEnabled = !store.rollbackable(files).isEmpty
        if item.isEnabled {
            item.hint = "Undo the changes: a dialog with the files to check"
        } else if ReviewFileActions.untracked(files).count == files.count {
            item.hint = "Not in git yet: nothing to go back to. Delete… removes it."
        } else {
            item.hint = "Only committed changes here — nothing to roll back"
        }
        return item
    }

    private static func addItem(_ scope: ReviewScope, store: ReviewStore, count: Int) -> MenuItem {
        var item = MenuItem("Add to git", icon: .plus) { [weak store] in
            guard let store else { return }
            Task { await store.addToGit(scope) }
        }
        if case .file = scope {} else { item.note = plural(count, "file", "files") }
        return item
    }

    private static func isFolder(_ scope: ReviewScope) -> Bool {
        switch scope {
        case .folder, .unversionedFolder: true
        case .file, .unversioned, .projectUnversioned, .project, .all: false
        }
    }
}
