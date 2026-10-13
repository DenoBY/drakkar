import AppKit
import DrakkarCore
import DrakkarState

/// The right-click menus of CHANGED FILES, as on `ReviewRollback.dc.html`: a file, a folder (its changed
/// files, counted) and the header.
@MainActor
enum ReviewTreeMenu {
    /// What the menu leads to outside the review store.
    struct Links {
        /// Opens a file in the Files mode.
        var openFile: (URL) -> Void
        /// The window the "Copied …" notice goes to.
        var window: () -> NSWindow?
    }

    static func entries(
        _ scope: ReviewScope,
        store: ReviewStore,
        links: Links,
        keymap: [String: String] = [:]
    ) -> [MenuEntry] {
        let files = store.files(in: scope)
        guard let first = files.first else { return [] }
        let untracked = ReviewFileActions.untracked(files)
        let canRollBack = !ReviewFileActions.rollbackable(files).isEmpty
        let count = files.count > 1 ? ReviewNaming.plural(files.count, "file", "files") : nil
        let rollback = rollbackItem(scope, store: store, isEnabled: canRollBack)
        let addToGit = addItem(scope, store: store, count: untracked.count)
        if case .all = scope {
            var items: [MenuEntry] = [.item(rollback)]
            if !untracked.isEmpty { items.append(.item(addToGit)) }
            return items
        }
        var entries: [MenuEntry] = []
        if case .file(let path) = scope, first.kind != .deleted, let url = store.url(of: path) {
            var open = MenuItem("Open in editor", icon: .file, key: "i") { links.openFile(url) }
            open.hint = "The file in Files, on this copy"
            entries += [.item(open), .divider]
        }
        if !untracked.isEmpty { entries.append(.item(addToGit)) }
        entries.append(.item(rollback))
        let trashable = files.contains { $0.kind != .deleted }
        var delete = MenuItem(
            "Delete…",
            icon: .trash,
            key: Keymap.keys(of: .delete, in: keymap),
            hint: "Moves it to the Trash after a confirmation"
        ) { [weak store] in
            guard let store else { return }
            perform(.delete, scope, store: store, window: nil)
        }
        delete.isDestructive = true
        delete.isEnabled = trashable
        delete.note = count
        entries += [.item(delete), .divider]
        guard let url = store.url(of: path(of: scope)) else { return entries }
        func item(_ command: TreeCommand, _ title: String, _ icon: Icon, hint: String?) -> MenuEntry {
            .item(
                MenuItem(title, icon: icon, key: Keymap.keys(of: command, in: keymap), hint: hint) { [weak store] in
                    guard let store else { return }
                    perform(command, scope, store: store, window: links.window())
                }
            )
        }
        let reference = TreeActions.reference(path(of: scope), isFolder: isFolder(scope))
        entries += [
            item(.copyPath, "Copy path", .copy, hint: url.path(percentEncoded: false)),
            item(
                .copyReference,
                TreeCommand.copyReference.command.name,
                .at,
                hint: "Copies \(reference) for an agent prompt"
            ),
            item(.reveal, "Reveal in Finder", .reveal, hint: nil),
        ]
        return entries
    }

    /// A tree command on the row of `scope`, from its menu or its shortcut; Rename… has no place here.
    static func perform(_ command: TreeCommand, _ scope: ReviewScope, store: ReviewStore, window: NSWindow?) {
        let path = path(of: scope)
        guard !path.isEmpty, let url = store.url(of: path) else { return }
        let absolute = url.path(percentEncoded: false)
        switch command {
        case .copyPath: CopyNotice.copy(absolute, as: isFolder(scope) ? .folderPath : .path, in: window)
        case .copyReference:
            CopyNotice.copy(TreeActions.reference(path, isFolder: isFolder(scope)), as: .reference, in: window)
        case .reveal: TreeActions.reveal(absolute)
        case .delete:
            if store.files(in: scope).contains(where: { $0.kind != .deleted }) { store.beginTrash(scope) }
        case .rename: break
        }
    }

    private static func rollbackItem(_ scope: ReviewScope, store: ReviewStore, isEnabled: Bool) -> MenuItem {
        let title: String
        if case .all = scope { title = "Rollback all…" } else { title = "Rollback…" }
        var item = MenuItem(title, icon: .rollback, key: "⌥⌘Z") { [weak store] in
            guard let store else { return }
            Task { await store.beginRollback(scope) }
        }
        item.isEnabled = isEnabled
        item.hint =
            isEnabled
            ? "Undo the changes: a dialog with the files to check"
            : "Not in git yet: nothing to go back to. Delete… removes it."
        return item
    }

    private static func addItem(_ scope: ReviewScope, store: ReviewStore, count: Int) -> MenuItem {
        let title: String
        if case .all = scope { title = "Add untracked to git" } else { title = "Add to git" }
        var item = MenuItem(title, icon: .plus, hint: "git add") { [weak store] in
            guard let store else { return }
            Task { await store.addToGit(scope) }
        }
        if case .file = scope {} else { item.note = ReviewNaming.plural(count, "file", "files") }
        return item
    }

    private static func isFolder(_ scope: ReviewScope) -> Bool {
        if case .folder = scope { true } else { false }
    }

    private static func path(of scope: ReviewScope) -> String {
        switch scope {
        case .file(let path), .folder(let path): path
        case .all: ""
        }
    }
}
