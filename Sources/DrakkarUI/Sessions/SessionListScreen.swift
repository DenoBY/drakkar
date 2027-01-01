import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Sessions list: filters row on top, sessions by day under it.
final class SessionListScreen: Panel {
    private let store: SessionsStore
    private let project: ProjectStore
    private let filters: SessionFiltersBar
    private let list: SessionListView
    private let empty: EmptyResult
    /// `Loading sessions from dev-1…` over the rows of the other machines.
    private let loadingLine = MachineLoadingLine()
    private var rendering: VisibleRendering?
    /// The selection last scrolled into view, so a re-render does not fight the reader's scrolling.
    private var revealedID: String?
    /// The store's ``SessionsStore/revealRequests`` last answered.
    private var answeredReveals = 0
    /// The list had the keyboard when an empty result hid it.
    private var listLostKeyboard = false
    /// The machines of the sessions; `nil` lists this Mac's without labels.
    private let machines: MachineMarks?

    init(store: SessionsStore, project: ProjectStore, machines: MachineMarks? = nil) {
        self.store = store
        self.project = project
        self.machines = machines
        filters = SessionFiltersBar(store: store)
        filters.machines = machines
        var actions = SessionRowActions(
            view: { [weak store] row in store?.view(row.summary) },
            goToTab: { [weak store] row in store?.goToTab(of: row) },
            continueSession: { [weak store] row in Task { await store?.continueSession(row) } },
            fork: { [weak store] row in Task { await store?.fork(row) } },
            beginRename: { [weak store] row in store?.beginRename(row.id) },
            rename: { [weak store] row, title in
                Task { await store?.rename(row.id, to: title) }
            },
            cancelRename: { [weak store] in store?.cancelRename() },
            select: { [weak store] row in store?.select(row.id) },
            open: { [weak store] row in store?.open(row) },
            toggleFavourite: { [weak store] row in store?.toggleFavourite(row.id) },
            mainName: { [weak project] in project?.mainName ?? "" },
        )
        actions.machine = { [weak machines] row in machines?.machine(of: .session(row.id)) }
        actions.reconnect = { [weak machines] machine in machines?.machines.perform(.reconnect(machine.name)) }
        list = SessionListView(actions: actions)
        empty = EmptyResult()
        empty.isHidden = true
        super.init(fill: Theme.Color.surfaceTerminal)
        empty.onClear = { [weak store] in store?.clearFilters() }
        empty.onShowAll = { [weak store] in store?.filter.favouritesOnly = false }
        [list, empty, filters, loadingLine].forEach(addSubview)
        list.onKey = { [weak self] event in self?.handle(event) ?? false }
        filters.onListKey = { [weak self] key in self?.handle(key) }
        rendering = VisibleRendering(self) { [weak self] in self?.render() }
    }

    /// Puts the cursor in the text filter (⌘F).
    func focusQuery() {
        filters.focusQuery()
    }

    /// Gives the list the keyboard, as the mode comes on screen.
    func focusList() {
        list.focus()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        rendering?.viewDidUnhide()
    }

    private func render() {
        // Read before the list is there too: a change of any of them draws the screen again.
        let isLoadingShown = store.isLoadingShown
        let filter = store.filter
        let hasBranches = project.repository.isGit
        filters.show(store.listed, mainName: project.mainName, hasBranches: hasBranches)
        // Worked out off the main actor; until the first one is ready, the list stays empty and keeps the keyboard.
        guard let listing = store.listed else {
            empty.isHidden = !isLoadingShown
            if isLoadingShown { empty.showLoading() }
            return
        }
        let picked = machines?.filter(.sessions)
        // The rows draw their labels from the machines: a change there draws them again.
        _ = machines.map { ($0.places, $0.machines.servers) }
        let groups = Self.groups(of: listing, on: picked, machines: machines)
        let rows = groups.flatMap(\.rows)
        let selected = store.selectedRow(in: rows)
        if let machines {
            filters.showMachines(
                machines.filterChoices(for: listing.rows.map { .session($0.id) }),
                shown: rows.count,
                of: listing.searched
            )
        }
        list.show(groups, selectedID: selected?.id, renamingID: store.renamingID, query: filter.query)
        let roots = project.placeGroup.map(\.project.root.path)
        let loadingNames = (machines?.sessionsLoading(atPlaces: roots) ?? []).filter { picked == nil || picked == $0 }
            .sorted()
        let loading = picked.map { loadingNames.contains($0) } ?? false
        let isEmpty = store.isLoaded && rows.isEmpty
        let line = isEmpty ? nil : loadingNames.first.map { "Loading sessions from \($0)…" }
        if loadingLine.text != line {
            loadingLine.text = line
            needsLayout = true
        }
        // Hiding the list takes the keyboard to the window; it comes back with the rows.
        if isEmpty, list.hasKeyboard { listLostKeyboard = true }
        empty.isHidden = !isEmpty
        list.isHidden = isEmpty
        if !isEmpty, listLostKeyboard {
            listLostKeyboard = false
            if window?.firstResponder === window { list.focus() }
        }
        if isEmpty { showEmpty(filter, listing: listing, machine: picked, loading: loading) }
        // Asked for a row the list may not hold yet: its turn comes with the listing that has it.
        let isAsked = store.revealRequests != answeredReveals && selected?.id == store.selectedID
        if isAsked { answeredReveals = store.revealRequests }
        if selected?.id != revealedID || isAsked {
            revealedID = selected?.id
            list.revealSelection()
        }
    }

    /// Shows why nothing is listed: the sessions of `machine` on their way or none there, or what the filters left.
    private func showEmpty(_ filter: SessionFilter, listing: SessionListing, machine: String?, loading: Bool) {
        if let machine, !filter.narrows {
            empty.showMachine(machine, loading: loading)
        } else {
            empty.show(
                filter,
                searched: listing.searched,
                hiddenSDK: filter.sdk == .without ? listing.sdk : 0,
                hasFavourites: !store.favourites.isEmpty
            )
        }
    }

    /// The groups of `listing` with only the sessions of `machine`; every session for `nil`.
    static func groups(of listing: SessionListing, on machine: String?, machines: MachineMarks?) -> [SessionGroup] {
        guard let machine, let machines else { return listing.groups }
        return listing.groups.compactMap { group in
            var group = group
            group.rows = group.rows.filter { machines.passes(.session($0.id), filter: machine) }
            return group.rows.isEmpty ? nil : group
        }
    }

    // MARK: - Keys

    private func handle(_ key: SessionFiltersBar.ListKey) {
        let rows =
            store.listed.map {
                Self.groups(of: $0, on: machines?.filter(.sessions), machines: machines).flatMap(\.rows)
            } ?? []
        switch key {
        case .up: store.moveSelection(by: -1, in: rows)
        case .down: store.moveSelection(by: 1, in: rows)
        case .open: store.selectedRow(in: rows).map(store.open)
        case .leave: list.focus()
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let rows =
            store.listed.map {
                Self.groups(of: $0, on: machines?.filter(.sessions), machines: machines).flatMap(\.rows)
            } ?? []
        switch event.keyCode {
        case SessionKey.upArrow:
            store.moveSelection(by: -1, in: rows)
        case SessionKey.downArrow:
            store.moveSelection(by: 1, in: rows)
        case SessionKey.returnKey, SessionKey.enter:
            store.selectedRow(in: rows).map(store.open)
        case SessionKey.rightArrow where !SessionKey.hasModifiers(event):
            // Always the transcript, even for a session live in a tab: → reads, ↵ goes to the tab.
            store.selectedRow(in: rows).map { store.view($0.summary) }
        case SessionKey.escape:
            if store.renamingID != nil {
                store.cancelRename()
            } else {
                store.clearFilters()
            }
        default:
            return false
        }
        return true
    }

    override func layout() {
        super.layout()
        let barHeight = SessionListMetrics.filtersHeight
        filters.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        var top = barHeight
        if !loadingLine.isHidden {
            typealias Dims = SessionListMetrics
            let height = MachineLoadingLine.height + Dims.loadingPadding * 2
            loadingLine.frame = NSRect(
                x: Dims.loadingInset,
                y: top + Dims.listTop,
                width: max(0, bounds.width - Dims.loadingInset * 2),
                height: height
            )
            top += Dims.listTop + height
        }
        let body = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        list.frame = body
        empty.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
    }
}

/// Key codes of the keys the Sessions screens handle.
enum SessionKey {
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let escape: UInt16 = 53
    static let upArrow: UInt16 = 126
    static let downArrow: UInt16 = 125
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124

    /// Whether ⌘, ⌃ or ⌥ is held: ← and → alone move between the list and a session.
    static func hasModifiers(_ event: NSEvent) -> Bool {
        !event.modifierFlags.isDisjoint(with: [.command, .control, .option])
    }
}

/// The empty list of sessions: an ``EmptyStateView`` in the middle of the area.
///
/// Nothing left after the filters: what was searched, and Clear filters; with Favourites on and nothing starred,
/// how to star a session and Show all sessions; with no filter on, where sessions come from; while the first list
/// is read, that it is loading, quietly.
private final class EmptyResult: NSView {
    var onClear: (() -> Void)?
    var onShowAll: (() -> Void)?
    private let place = EmptyStatePlace()
    private var shown: Shown?

    /// What the state says, to build its view only when that changes.
    private struct Shown: Equatable {
        var icon: Icon
        var title: String
        var message: String?
        var button: Action?
        var isLoading = false
    }

    private enum Action: Equatable {
        case clearFilters, showAll
    }

    init() {
        super.init(frame: .zero)
        addSubview(place)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The sessions of `machine`, still on their way or none yet.
    func showMachine(_ machine: String, loading: Bool) {
        show(
            Shown(
                icon: .server,
                title: loading ? "Loading sessions from \(machine)…" : "No sessions on \(machine) yet",
                message: loading
                    ? "The list comes as \(machine) answers." : "Agents' sessions on \(machine) show up here.",
                isLoading: loading
            )
        )
    }

    /// The first list, still being read after the loading delay.
    func showLoading() {
        show(Shown(icon: .sessions, title: "Loading sessions…", isLoading: true))
    }

    func show(_ filter: SessionFilter, searched: Int, hiddenSDK: Int, hasFavourites: Bool) {
        if filter.favouritesOnly && !hasFavourites {
            show(
                Shown(
                    icon: .star,
                    title: "No favourite sessions yet",
                    message:
                        "Star a session to keep it here: ☆ on the selected row, Add to favourites in its right-click menu.",
                    button: .showAll
                )
            )
            return
        }
        let names = Self.filterNames(filter, hiddenSDK: hiddenSDK)
        if names.isEmpty {
            show(
                Shown(
                    icon: .sessions,
                    title: "No sessions yet",
                    message: "Agents' sessions in this project show up here."
                )
            )
            return
        }
        let sessions = plural(searched, "session")
        show(
            Shown(
                icon: .search,
                title: "No sessions match " + names.joined(separator: ", "),
                message: "Searched \(sessions)" + (filter.sdk == .without ? ", sdk sessions hidden" : ""),
                button: filter.narrows ? .clearFilters : nil
            )
        )
    }

    private static func filterNames(_ filter: SessionFilter, hiddenSDK: Int) -> [String] {
        var parts: [String] = []
        if !filter.query.isEmpty { parts.append("“\(filter.query)”") }
        switch filter.branch {
        case .all: break
        case .workspaces: parts.append("workspaces")
        case .branch(let name): parts.append(name)
        }
        if let agent = filter.agent { parts.append(agent.menuTitle) }
        if filter.favouritesOnly { parts.append("favourites") }
        if filter.liveOnly { parts.append("live only") }
        if filter.sdk == .only { parts.append("only sdk") }
        let onlySDKHidingLeftNothing = parts.isEmpty && hiddenSDK > 0
        if onlySDKHidingLeftNothing { parts.append("without sdk") }
        return parts
    }

    private func show(_ next: Shown) {
        guard next != shown else { return }
        shown = next
        place.show(view(of: next))
    }

    private func view(of shown: Shown) -> EmptyStateView {
        if shown.isLoading {
            return EmptyStateView(loading: shown.title, icon: shown.icon, message: shown.message)
        }
        var actions: [NSView] = []
        if let action = shown.button {
            let button = ChromeButton(action == .showAll ? "Show all sessions" : "Clear filters", style: .secondary)
            button.onPress = { [weak self] in
                if action == .showAll { self?.onShowAll?() } else { self?.onClear?() }
            }
            actions.append(button)
        }
        return EmptyStateView(icon: shown.icon, title: shown.title, message: shown.message, actions: actions)
    }

    override func layout() {
        super.layout()
        place.frame = bounds
    }
}
