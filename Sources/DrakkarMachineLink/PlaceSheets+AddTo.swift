import AppKit
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The buttons of Add to <server> that lead elsewhere in the app: the server's git access, New workspace there once
/// the project is, and git init of a folder without git.
extension PlaceSheets {
    /// How long New workspace on <server> waits for the new place to show in the project's tab.
    static let placeShowWait: Duration = .seconds(15)

    /// The actions of the Add to sheet of the project at `root` on `server`.
    func actions(ofProjectAt root: URL, on server: String, hostId: HostID) -> PlaceAdder.Actions {
        var actions = PlaceAdder.Actions()
        actions.setUpGitAccess = { [weak self] in self?.showGitAccess(of: server) }
        actions.newWorkspace = { [weak self] in self?.newWorkspace(inProjectAt: root, on: hostId) }
        actions.initializeGit = { [weak self] in self?.initializeGit(ofProjectAt: root) }
        return actions
    }

    /// Settings › Machines on `server`, where its key for the hostings and Check access are.
    private func showGitAccess(of server: String) {
        machines?.model.selected = server
        hooks?.openSettings?(SettingsPage.machines.rawValue)
    }

    /// New workspace in the project's tab on the place just added on the server `hostId`, once the tab shows it; a
    /// project without an open tab only logs.
    private func newWorkspace(inProjectAt root: URL, on hostId: HostID) {
        guard let app, let tab = app.projects.first(where: { $0.project.root == root }) else {
            Self.log.notice("New workspace after Add to: the project has no tab open")
            return
        }
        Task { @MainActor in
            let clock = ContinuousClock()
            let deadline = clock.now + Self.placeShowWait
            var place = tab.placeStore(on: hostId)
            while place == nil, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                place = tab.placeStore(on: hostId)
            }
            guard let place else {
                Self.log.error("New workspace after Add to: the new place did not show in the tab")
                return
            }
            app.select(tab)
            tab.showPlace(place)
            // The window of the project's tab, whichever is in front, opens the form on the place it now shows.
            let controller = NSApp.windows.lazy.compactMap { $0.windowController as? ProjectWindowController }
                .first { $0.project === place }
            guard let controller else {
                Self.log.error("New workspace after Add to: no window shows the project")
                return
            }
            controller.window?.makeKeyAndOrderFront(nil)
            controller.newWorkspaceWithOptions(nil)
        }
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
