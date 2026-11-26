import AppKit
import DrakkarModel
import DrakkarState

/// Git › of a tree row's menu: Add to .gitignore, Add to .git/info/exclude and Rollback….
extension FilesSidebarView {
    /// Git › in a group of its own; none outside git, where neither ignoring nor Rollback… means anything.
    func gitEntries(_ row: FileTreeRow) -> [MenuEntry] {
        guard let ignore = store.ignore(of: row.path, isFolder: row.isFolder), let rollback = rollbackItem(row) else {
            return []
        }
        var item = MenuItem("Git", icon: .branch)
        item.showsMore = true
        item.submenu = { [weak self] in
            let items = [
                self?.ignoreItem(row, file: .gitignore, state: ignore),
                self?.ignoreItem(row, file: .exclude, state: ignore),
            ].compactMap(\.self)
            let entries = items.map(MenuEntry.item) + [.divider, .item(rollback)]
            let width = PopupMenu.width(fitting: items + [rollback], in: FilesMetrics.gitMenuWidths)
            return PopupMenu(entries, width: width)
        }
        return [.divider, .item(item)]
    }

    /// Add to .gitignore or Add to .git/info/exclude: what it writes where in its tooltip, or greyed with why not.
    private func ignoreItem(_ row: FileTreeRow, file: IgnoreFile, state: TreeIgnore) -> MenuItem {
        var item = MenuItem("Add to \(file.name)", icon: .eyeOff) { [store] in
            Task { await store.addToIgnore(row.path, isFolder: row.isFolder, file: file) }
        }
        item.note = file == .gitignore ? "committed" : "only you"
        switch state {
        case .available:
            item.hint = store.ignoreLine(of: row.path, isFolder: row.isFolder).map { ignoreHint($0, file: file) }
        case .tracked:
            item.isEnabled = false
            item.hint = IgnoreWords.tracked
        case .ignored:
            item.isEnabled = false
            let rule = menuIgnoreRule?.row == row.id ? menuIgnoreRule?.rule : nil
            item.hint = IgnoreWords.ignored(by: rule)
        }
        // Nothing is written on a place whose server does not answer.
        if let offline = store.project.flatMap({ actions.offline($0) }) {
            item.isEnabled = false
            item.hint = offline.refusal
        }
        return item
    }

    /// The tooltip of an Add that can go: the line and the file it goes to, and who it ignores for.
    private func ignoreHint(_ line: String, file: IgnoreFile) -> String {
        switch file {
        case .gitignore:
            "Adds \(line) to .gitignore at the repository root: ignored for everyone once committed"
        case .exclude:
            "Adds \(line) to .git/info/exclude: ignored only on \(store.serverName ?? "this Mac"), in this project "
                + "and its workspaces; never committed"
        }
    }

    /// Asks git which rule ignores the row the menu opened on, for Git › to name it by the time it opens.
    func askIgnoreRule(of row: FileTreeRow) {
        menuIgnoreRule = nil
        guard store.ignore(of: row.path, isFolder: row.isFolder) == .ignored else { return }
        Task { [weak self, store] in
            let rule = await store.ignoreRule(of: row.path)
            self?.menuIgnoreRule = (row.id, rule)
        }
    }
}
