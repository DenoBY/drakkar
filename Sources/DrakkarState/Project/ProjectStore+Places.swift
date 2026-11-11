import DrakkarModel
import Foundation

/// The places of a project in its one tab: the store of the tab reads this Mac's checkout, a store per server's
/// place reads that one, and the tab shows the one of the row picked in the sidebar.
extension ProjectStore {
    /// The store of the project's tab: this one, or the one whose tab shows this server's place.
    package var tabStore: ProjectStore {
        home ?? self
    }

    /// Every store of the project's tab: this Mac's first, then the servers' places in the order they came.
    package var placeGroup: [ProjectStore] {
        let tab = tabStore
        return [tab] + tab.placeStores
    }

    /// The store the project's tab shows: Review, Files, the Git log and the branch button follow it.
    package var shownStore: ProjectStore {
        shownPlace ?? self
    }

    /// What the screens of this store of a server's place call there; `nil` for this Mac's.
    package var placeScreens: PlaceScreens? {
        services.screens
    }

    /// True for the store of a place on a server.
    package var isServerPlace: Bool {
        services.server != nil
    }

    /// Shows `store`, one of the project's places, in the project's tab; the tab stays in its mode.
    package func showPlace(_ store: ProjectStore) {
        let tab = tabStore
        guard store === tab || tab.placeStores.contains(where: { $0 === store }) else { return }
        let wanted: ProjectStore? = store === tab ? nil : store
        guard tab.shownPlace !== wanted else { return }
        store.mode = tab.shownStore.mode
        tab.shownPlace = wanted
    }
}
