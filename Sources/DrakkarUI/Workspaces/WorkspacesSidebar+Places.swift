import AppKit
import DrakkarModel
import DrakkarState

/// The rows of the project's other places in the Workspaces sidebar: the main checkout of each machine under YOUR
/// BRANCH and the workspaces of every machine under WORKSPACES, each with its tabs and agents' copies, in the same
/// order in each place's sidebar, so a click that shows another place moves no row and opens or closes none.
///
/// A row of another place shows what it shows in that place's sidebar, none of them lit: its tab is not in front. A
/// click on one with a tab, or on a tab's row, shows that place with the tab in front; a click on one without tabs, or
/// a right click, shows the row's menu here, over this place, and only a pick that acts in that place shows it.
extension WorkspacesSidebar {
    /// The stores whose rows the sidebar of `project` lists, in order: every place of the project's tab, this Mac's
    /// first; `project` alone when it is no place of a tab.
    func listedPlaces(of project: ProjectStore) -> [ProjectStore] {
        let group = project.placeGroup
        return group.contains { $0 === project } ? group : [project]
    }

    /// The tab of `store` in front: its active tab for this sidebar's place, none for another place's, which is
    /// not on screen.
    func frontTab(of store: ProjectStore) -> TabModel? {
        store === project ? store.activeTab : nil
    }

    /// YOUR BRANCH's row of `store`: this sidebar's own, or one of another place's.
    func mainRow(of store: ProjectStore) -> WorkspaceRowView {
        guard store !== project else { return mainRow }
        return placeRows.row(for: store, at: store.main.path) { [weak self] in self?.makePlaceRow(store) }
    }

    /// The row of `workspace` of `store`: one of this sidebar's own, or of another place's.
    func workspaceRow(_ workspace: WorkspaceModel, of store: ProjectStore) -> WorkspaceRowView {
        guard store !== project else { return rows[workspace.path] ?? makeRow(workspace) }
        return placeRows.row(for: store, at: workspace.path) { [weak self] in self?.makePlaceRow(store) }
    }

    /// The label of the machine of the main checkout of `project`, for its row; `nil` for this Mac's.
    func placeMachine(of project: ProjectStore) -> MachineSummary? {
        guard project.isServerPlace else { return nil }
        return hooks.machines?.machine(of: .branch(project.project.root.path))
    }

    /// Drops the rows of other places that the last render did not place.
    func prunePlaceRows(keeping order: [Slot]) {
        placeRows.prune(keeping: Set(order.map { ObjectIdentifier($0.view) }))
    }

    private func makePlaceRow(_ store: ProjectStore) -> WorkspaceRowView {
        let row = WorkspaceRowView()
        addSubview(row)
        return row
    }

    /// Wires the clicks of the row of another place's copy at `path`.
    func wirePlaceRow(_ row: WorkspaceRowView, of store: ProjectStore, at path: URL) {
        row.onOpen = { [weak self, weak store] in
            guard let self, let store, let workspace = Self.placeCopy(at: path, in: store) else { return }
            self.clickRow(workspace, project: store)
        }
        row.onReview = { [weak self, weak store] in
            guard let self, let store, let workspace = Self.placeCopy(at: path, in: store) else { return }
            self.showPlace(store) { $0.hooks.perform(.reviewChanges(store, workspace)) }
        }
        row.onMenu = { [weak self, weak store] point in
            guard let self, let store, let workspace = Self.placeCopy(at: path, in: store) else { return }
            if workspace.isMain {
                self.showMainMenu(of: store, at: point)
            } else {
                self.showMenu(for: workspace, in: store, at: point)
            }
        }
        row.onStopSetup = { [weak store] in
            guard let store else { return }
            Task { await store.setups.stopSetup(at: path) }
        }
    }

    /// The row of `workspace` of `project` in this sidebar: its own or another place's.
    func row(of workspace: WorkspaceModel, in project: ProjectStore) -> WorkspaceRowView? {
        guard project === self.project else { return placeRows.existingRow(for: project, at: workspace.path) }
        return workspace.isMain ? mainRow : rows[workspace.path]
    }

    /// `action` of a row menu's item that acts in the place of `project`, such as opening a tab or Review: that place
    /// shown first when the menu is another place's row's here.
    func inPlace(of project: ProjectStore, _ action: @escaping () -> Void) -> () -> Void {
        { [weak self, weak project] in
            guard let self, let project, project.tabStore.shownStore !== project else {
                action()
                return
            }
            self.showPlace(project) { _ in action() }
        }
    }

    /// The copy listed at `path` in `store` now: its main checkout or one of its workspaces.
    private static func placeCopy(at path: URL, in store: ProjectStore) -> WorkspaceModel? {
        store.main.path == path ? store.main : store.workspaces.first { $0.path == path }
    }

    /// Shows `store` in the project's tab, then hands its sidebar `action` once it is on screen.
    func showPlace(_ store: ProjectStore, then action: @escaping (WorkspacesSidebar) -> Void) {
        store.showPlace(store)
        guard let root = window?.contentView else { return }
        // The window shows the place's view as it lays out: at once when it can, else on one of its next passes.
        root.layoutSubtreeIfNeeded()
        if let sidebar = Self.shownSidebar(of: store, in: root) {
            action(sidebar)
            return
        }
        Task { @MainActor [weak root, weak store] in
            for _ in 0..<Self.placePasses {
                try? await Task.sleep(for: .milliseconds(16))
                guard let root, let store else { return }
                if let sidebar = Self.shownSidebar(of: store, in: root) {
                    action(sidebar)
                    return
                }
            }
        }
    }

    /// How many passes of the window a click on another place's row waits for its sidebar.
    private static let placePasses = 30

    /// The sidebar of `store` under `view` once it is on screen.
    private static func shownSidebar(of store: ProjectStore, in view: NSView) -> WorkspacesSidebar? {
        guard let sidebar = sidebar(of: store, in: view), !sidebar.isHiddenOrHasHiddenAncestor else { return nil }
        return sidebar
    }

    private static func sidebar(of store: ProjectStore, in view: NSView) -> WorkspacesSidebar? {
        if let sidebar = view as? WorkspacesSidebar, sidebar.project === store { return sidebar }
        for subview in view.subviews {
            if let found = sidebar(of: store, in: subview) { return found }
        }
        return nil
    }
}

/// The rows of other places' copies in one sidebar, by store and path, and the rows of their agents' copies.
final class PlaceRowCache {
    private var rows: [ObjectIdentifier: [URL: WorkspaceRowView]] = [:]
    /// The rows of each place's agents' copies: two machines may hold a copy at the same path.
    private var copies: [ObjectIdentifier: WorktreeRowCache] = [:]
    /// Wires a new row's clicks; the sidebar sets it.
    var wire: ((WorkspaceRowView, ProjectStore, URL) -> Void)?

    /// The row of the copy of `store` at `path`, made by `make` the first time.
    func row(for store: ProjectStore, at path: URL, make: () -> WorkspaceRowView?) -> WorkspaceRowView {
        let key = ObjectIdentifier(store)
        if let row = rows[key]?[path] { return row }
        let row = make() ?? WorkspaceRowView()
        wire?(row, store, path)
        rows[key, default: [:]][path] = row
        return row
    }

    /// The rows of the agents' copies of `store`.
    func copyRows(of store: ProjectStore) -> WorktreeRowCache {
        let key = ObjectIdentifier(store)
        if let rows = copies[key] { return rows }
        let rows = WorktreeRowCache()
        copies[key] = rows
        return rows
    }

    /// The row of the copy of `store` at `path`, if the sidebar lists it.
    func existingRow(for store: ProjectStore, at path: URL) -> WorkspaceRowView? {
        rows[ObjectIdentifier(store)]?[path]
    }

    /// Removes the rows whose views are not in `kept`.
    func prune(keeping kept: Set<ObjectIdentifier>) {
        for (key, byPath) in rows {
            for (path, row) in byPath where !kept.contains(ObjectIdentifier(row)) {
                row.removeFromSuperview()
                rows[key]?[path] = nil
            }
            if rows[key]?.isEmpty == true { rows[key] = nil }
        }
        for (key, cache) in copies {
            cache.prune(keeping: kept)
            if cache.isEmpty { copies[key] = nil }
        }
    }
}
