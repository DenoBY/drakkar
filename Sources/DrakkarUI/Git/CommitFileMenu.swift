import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The right-click menu and the tree commands of a file of the Git log's selected commit: Copy path and Copy @path
/// for agent, as in the other trees; the file may be gone since the commit, so there is no Reveal in Finder.
enum CommitFileMenu {
    /// The menu of the file or folder `scope` of the log of `store`; its copies are told over `window`.
    static func entries(_ scope: ReviewScope, of store: GitLogStore, in window: NSWindow?) -> [MenuEntry] {
        guard let (path, isFolder) = row(of: scope), let root = store.project?.main.path else { return [] }
        let keymap = store.project?.windowApp?.settings.keymap ?? [:]
        func item(_ command: TreeCommand, _ icon: Icon, hint: String) -> MenuEntry {
            let key = Keymap.keys(of: command, in: keymap)
            return .item(
                MenuItem(command.command.name, icon: icon, key: key, hint: hint) { [weak window] in
                    perform(command, scope, of: store, in: window)
                }
            )
        }
        let reference = TreeActions.reference(path, isFolder: isFolder)
        return [
            item(.copyPath, .copy, hint: root.appending(path: path).path(percentEncoded: false)),
            item(.copyReference, .at, hint: "Copies \(reference) for an agent prompt"),
        ]
    }

    /// Runs `command` of the menu or its key on the file or folder `scope`.
    static func perform(_ command: TreeCommand, _ scope: ReviewScope, of store: GitLogStore, in window: NSWindow?) {
        guard let (path, isFolder) = row(of: scope), let root = store.project?.main.path else { return }
        switch command {
        case .copyPath:
            let absolute = root.appending(path: path).path(percentEncoded: false)
            CopyNotice.copy(absolute, as: isFolder ? .folderPath : .path, in: window)
        case .copyReference:
            CopyNotice.copy(TreeActions.reference(path, isFolder: isFolder), as: .reference, in: window)
        case .reveal, .rename, .delete:
            break
        }
    }

    private static func row(of scope: ReviewScope) -> (path: String, isFolder: Bool)? {
        switch scope {
        case .file(let path): (path, false)
        case .folder(let path), .unversionedFolder(let path): (path, true)
        case .unversioned, .projectUnversioned, .project, .all: nil
        }
    }
}
