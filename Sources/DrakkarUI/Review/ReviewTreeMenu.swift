import AppKit
import DrakkarCore
import DrakkarState

/// The right-click menus of CHANGED FILES, as on `ReviewRollback.dc.html`: a file, a folder (its changed
/// files, counted) and the header.
@MainActor
enum ReviewTreeMenu {
    /// What the menu leads to outside the review store.
    struct Links {
        /// Shows a file in the diff.
        var showDiff: (String) -> Void
        /// Opens a file in the Files mode.
        var openFile: (URL) -> Void
    }

    static func entries(_ scope: ReviewScope, store: ReviewStore, links: Links) -> [MenuEntry] {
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
        var entries: [MenuEntry] = [
            .item(MenuItem("Show diff", icon: .review) { links.showDiff(first.path) })
        ]
        if case .file(let path) = scope, first.kind != .deleted, let url = store.url(of: path) {
            var open = MenuItem("Open in editor", icon: .file, key: "i") { links.openFile(url) }
            open.hint = "The file in Files, on this copy"
            entries.append(.item(open))
        }
        entries.append(.divider)
        if !untracked.isEmpty { entries.append(.item(addToGit)) }
        entries.append(.item(rollback))
        let trashable = files.contains { $0.kind != .deleted }
        let trash: () -> Void = { [weak store] in store?.beginTrash(scope) }
        var delete = MenuItem(
            "Delete…",
            icon: .trash,
            hint: "Moves it to the Trash after a confirmation",
            action: trash
        )
        delete.isDestructive = true
        delete.isEnabled = trashable
        delete.note = count
        entries += [.item(delete), .divider]
        if let url = store.url(of: path(of: scope)) {
            let absolute = url.path(percentEncoded: false)
            entries.append(.item(MenuItem("Copy path", icon: .copy, hint: absolute) { copy(absolute) }))
        }
        return entries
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

    private static func path(of scope: ReviewScope) -> String {
        switch scope {
        case .file(let path), .folder(let path): path
        case .all: ""
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
