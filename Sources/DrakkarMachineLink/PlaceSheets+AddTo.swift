import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The buttons of Add to <server> that lead elsewhere in the app: the server's git access, the picker of its
/// folders, and git init of a folder without git.
extension PlaceSheets {
    /// The actions of the Add to sheet of the project at `root` on `server`.
    func actions(ofProjectAt root: URL, on server: String) -> PlaceAdder.Actions {
        var actions = PlaceAdder.Actions()
        actions.setUpGitAccess = { [weak self] in self?.showGitAccess(of: server) }
        actions.initializeGit = { [weak self] in self?.initializeGit(ofProjectAt: root) }
        actions.chooseFolder = { [weak self] in self?.chooseFolder(on: server) }
        return actions
    }

    /// Choose… of Use a folder: the picker of the server's folders over the sheet, its Choose filling the Folder
    /// field, from the folder of the path typed or the nearest above it that exists.
    private func chooseFolder(on server: String) {
        guard let app, let machines, let sheet = open?.model,
            let summary = machines.model.servers.first(where: { $0.name == server })
        else { return }
        let browser = RemoteFolders(app: app, machines: machines)
        let picker = RemoteFolderModel(
            servers: [summary],
            machine: server,
            path: Self.folder(holding: sheet.path),
            browser: browser,
            choosesPlace: true
        ) { [weak sheet] path in
            guard let sheet else { return }
            sheet.path = path
            sheet.pathChanged()
        }
        browser.model = picker
        let card = MachineSheets.card(of: picker)
        // The card holds the picker, the picker its browser.
        let close = picker.onClose
        picker.onClose = { [browser] in
            close()
            _ = browser
        }
        machines.kit.show(card)
        picker.load()
    }

    /// `~/projects/` of `~/projects/drakkar`: where the picker starts; the home for a path without a folder above.
    static func folder(holding path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/"), trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") else {
            return "~/"
        }
        return String(trimmed[...slash])
    }

    /// Settings › Machines on `server`, where its key for the hostings and Check access are.
    private func showGitAccess(of server: String) {
        machines?.model.selected = server
        hooks?.perform(.openSettings(page: SettingsPage.machines.rawValue))
    }

    /// git init in the project's folder on this Mac, as YOUR FOLDER's git init does.
    private func initializeGit(ofProjectAt root: URL) {
        guard let store = app?.projects.first(where: { $0.project.root == root }) else {
            Self.log.notice("git init after Add to: the project has no tab open")
            return
        }
        Task { await store.initializeGit() }
    }
}

extension PlaceSheets {
    /// Open folder on a server…: the picker over every server.
    ///
    /// It opens on `machine` when named, else on the first that answers; its Open opens the folder picked
    /// (``RemoteFolders``). The picker holds its browser.
    package func openFolder(on machine: String?) -> RemoteFolderModel? {
        guard let app, let machines, !machines.model.servers.isEmpty else { return nil }
        let browser = RemoteFolders(app: app, machines: machines)
        let picker = RemoteFolderModel(servers: machines.model.servers, machine: machine, browser: browser)
        browser.model = picker
        picker.load()
        return picker
    }
}
