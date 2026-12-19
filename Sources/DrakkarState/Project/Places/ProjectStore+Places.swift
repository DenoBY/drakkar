import DrakkarModel
import Foundation

/// The panels of a project's tab, the same whichever of its places is in front.
///
/// The tree in Files and the log in the Git log are those of the place in front. None is saved: a launch shows the
/// side panel, Files, Ask and the Git log hidden.
struct TabPanels: Equatable {
    var isSidebarHidden = false
    /// The side panel went to make room for Ask: Ask's closing brings it back.
    var isSidebarHiddenForAsk = false
    /// The panel in the slot right of the work area: Files or Ask, one at a time.
    var rightPanel: RightPanel?
    var isGitLogOpen = false
    /// `Project | Changes` of Files.
    var filesFilter: TreeFilter = .project
}

/// A panel of the slot right of the work area.
enum RightPanel: Equatable {
    /// The tree of the copy in front, in Workspaces only.
    case files
    /// The conversation about the copy's code, in Workspaces and Review.
    case ask
}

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

    /// The panels the project's tab shows: one value for all its places, so picking another place's row or tab
    /// leaves them as they were.
    var panels: TabPanels {
        get { tabStore.places.panels }
        set { tabStore.places.panels = newValue }
    }

    /// The side panel hidden with ⌘B; a switch of mode shows it again.
    package var isSidebarHidden: Bool {
        get { panels.isSidebarHidden }
        set {
            var panels = panels
            panels.isSidebarHidden = newValue
            panels.isSidebarHiddenForAsk = false
            self.panels = panels
        }
    }

    /// Hides the side panel to make room for the Ask panel beside the work area; closing Ask shows it again, unless
    /// the side panel was shown or hidden meanwhile.
    package func hideSidebarForAsk() {
        guard isAskPanelShown, mode.hasPanel, !isSidebarHidden else { return }
        var panels = panels
        panels.isSidebarHidden = true
        panels.isSidebarHiddenForAsk = true
        self.panels = panels
    }

    /// The Files panel right of the Workspaces work area (⇧⌘E); hidden at launch, and only ⇧⌘E and its button change it.
    ///
    /// Shown, it takes the slot from Ask.
    package var isFilesPanelShown: Bool {
        get { panels.rightPanel == .files }
        set { show(.files, newValue) }
    }

    /// The Ask panel right of the Workspaces or Review work area; hidden at launch.
    ///
    /// Shown, it takes the slot from Files.
    package var isAskPanelShown: Bool {
        get { panels.rightPanel == .ask }
        set { show(.ask, newValue) }
    }

    private func show(_ panel: RightPanel, _ isShown: Bool) {
        var panels = panels
        if isShown {
            panels.rightPanel = panel
        } else if panels.rightPanel == panel {
            panels.rightPanel = nil
        }
        if panels.rightPanel != .ask, panels.isSidebarHiddenForAsk {
            panels.isSidebarHidden = false
            panels.isSidebarHiddenForAsk = false
        }
        if panels != self.panels { self.panels = panels }
    }

    /// The Git log panel at the bottom of the work area (⌘9).
    package var isGitLogOpen: Bool {
        get { panels.isGitLogOpen }
        set { panels.isGitLogOpen = newValue }
    }

    /// What the screens of this store of a server's place call there; `nil` for this Mac's.
    package var placeScreens: PlaceScreens? {
        services.screens
    }

    /// The shell the store's shell panes run: the login shell of its server's user for a place there, else the one
    /// of the settings; `nil` for the user's own on this Mac.
    package var paneShell: String? {
        guard let (id, _) = services.server else { return app?.settings.shell }
        return app?.machines.serverName(of: id).flatMap { app?.machines.reached[$0]?.shell }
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
        store.mode = tab.shownStore.mode
        tab.places.shown = wanted
        // The tab in front of the place now shown is seen.
        app?.visibilityChanged()
    }

    /// Reads the place's workspaces again whenever its server tells that their list changed, and has the app answer the
    /// server's Deletes (``AppStore/followServerDeletes(of:client:)``).
    func followPlaceList() {
        guard let (host, client) = services.server else { return }
        app?.followServerDeletes(of: host, client: client)
        app?.followAgentSettings(of: host, client: client)
        app?.followServerStarts(of: host, client: client)
        places.followList(through: client)
    }
}
