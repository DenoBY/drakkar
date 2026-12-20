import DrakkarModel
import Foundation

extension AppStore {
    /// Takes the ring off the tab the user now sees in front.
    func markVisibleSeen() {
        for project in shownStores {
            if let tab = project.activeTab, isVisible(tab, in: project) { project.markSeen(tab) }
        }
    }

    /// The store each window shows in front: its project's own, or the store of the server's place its tab shows.
    var shownStores: [ProjectStore] {
        windows.compactMap { $0.selectedProject?.shownStore }
    }
}
