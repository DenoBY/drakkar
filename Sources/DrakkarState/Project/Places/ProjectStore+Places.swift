import DrakkarModel
import Foundation

/// The places of a project in its one tab: the store of the tab reads this Mac's checkout, a store per server's
/// place reads that one, and the tab shows the one of the row picked in the sidebar or the tab picked in the strip.
extension ProjectStore {
    /// The store of the project's tab: this one, or the one whose tab shows this server's place.
    package var tabStore: ProjectStore {
        places.home ?? self
    }

    /// Every store of the project's tab: this Mac's first, then the servers' places in the order they came.
    package var placeGroup: [ProjectStore] {
        let tab = tabStore
        return [tab] + tab.places.stores
    }

    /// The store the project's tab shows: Review, Files, the Git log and the branch button follow it.
    package var shownStore: ProjectStore {
        places.shown ?? self
    }

    /// What the screens of this store of a server's place call there; `nil` for this Mac's.
    package var placeScreens: PlaceScreens? {
        services.screens
    }

    /// The shell the store's shell panes run: the login shell of its server's user for a place there, else the one
    /// of the settings; `nil` for the user's own on this Mac.
    package var paneShell: String? {
        guard let (id, _) = services.server else { return app?.settings.shell }
        let machines = app?.machinesApp.machines
        return machines?.serverName(of: id).flatMap { machines?.reached[$0]?.shell }
    }

    /// True for the store of a place on a server.
    package var isServerPlace: Bool {
        services.server != nil
    }

    /// The home folder of the machine of the store's place: this Mac's, or its server's.
    package var machineHome: URL? {
        isServerPlace ? services.serverHome : .homeDirectory
    }

    /// `path` as people read it on the machine of the store's place, `~` for that machine's home.
    package func shownPath(_ path: URL) -> String {
        PathKey.tilde(path, home: machineHome)
    }

    /// Shows `store`, one of the project's places, in the project's tab; the tab stays in its mode.
    package func showPlace(_ store: ProjectStore) {
        let tab = tabStore
        guard store === tab || tab.places.stores.contains(where: { $0 === store }) else { return }
        let wanted: ProjectStore? = store === tab ? nil : store
        // The user picked: the place shown when Drakkar quit no longer comes back.
        tab.places.toShow = nil
        guard tab.places.shown !== wanted else { return }
        store.viewState.mode = tab.shownStore.viewState.mode
        tab.places.shown = wanted
        // The tab in front of the place now shown is seen.
        app?.visibilityChanged()
    }

    /// The place's server answers again and its place was read: the Review notes held for it go there, and the
    /// waiting ones to their agents, its Review opened for them when the last run held them; the edits of Files
    /// that waited are saved; Ask's conversations the server could not give before are read.
    func placeAnswers() async {
        if review == nil, places.cachedHeldNotes != nil { _ = app?.reviews?.store(for: self) }
        askStore?.placeAnswers()
        await review?.notebook.placeAnswers()
        await files?.placeAnswers()
    }
}
