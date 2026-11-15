import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Sessions list: filters row on top, sessions by day under it.
final class SessionListScreen: Panel {
    private let store: SessionsStore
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

    init(store: SessionsStore, machines: MachineMarks? = nil) {
        self.store = store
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
            mainName: { [weak store] in store?.project.mainName ?? "" },
            renameNote: { [weak store] in store?.renameNote ?? "" },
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
        let project = store.project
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
        let roots = store.project.placeGroup.map(\.project.root.path)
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
        if isEmpty { showEmpty(filter, searched: listing.searched, machine: picked, loading: loading) }
        // Asked for a row the list may not hold yet: its turn comes with the listing that has it.
        let isAsked = store.revealRequests != answeredReveals && selected?.id == store.selectedID
        if isAsked { answeredReveals = store.revealRequests }
        if selected?.id != revealedID || isAsked {
            revealedID = selected?.id
            list.revealSelection()
        }
    }

    /// Shows why nothing is listed: the sessions of `machine` on their way or none there, or what the filters left.
    private func showEmpty(_ filter: SessionFilter, searched: Int, machine: String?, loading: Bool) {
        if let machine, !filter.narrows {
            empty.showMachine(machine, loading: loading)
        } else {
            empty.show(filter, searched: searched, hasFavourites: !store.favourites.isEmpty)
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

/// Nothing left after the filters: what was searched, and Clear filters; with Favourites on and
/// nothing starred, how to star a session and Show all sessions; with no filter on, where sessions
/// come from; while the first list is read, that it is loading, quietly.
///
/// The block sits in the middle of the area.
private final class EmptyResult: NSView {
    var onClear: (() -> Void)?
    var onShowAll: (() -> Void)?
    private let icon = GlyphView(SessionGlyph.search, color: Theme.Color.textMuted)
    private let title = TextLabel("", style: DesignTokens.Text.heading, color: Theme.Color.textPrimary)
    private let hint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let clear = SessionButton("Clear filters", padding: SessionListMetrics.clearButtonPadding)
    private var isNoFavourites = false
    private var titleHeight = SessionListMetrics.emptyTitleHeight

    init() {
        super.init(frame: .zero)
        title.alignment = .center
        hint.alignment = .center
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        clear.onPress = { [weak self] in
            guard let self else { return }
            if self.isNoFavourites { self.onShowAll?() } else { self.onClear?() }
        }
        [icon, title, hint, clear].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The sessions of `machine`, still on their way or none yet.
    func showMachine(_ machine: String, loading: Bool) {
        isNoFavourites = false
        icon.data = Icon.server.pathData
        icon.lineWidth = Icon.server.strokeWidth
        showTitle(loading ? "Loading sessions from \(machine)…" : "No sessions on \(machine) yet", loading: loading)
        hint.attributedStringValue = Self.wrapped(
            loading ? "The list comes as \(machine) answers." : "Sessions of claude on \(machine) show up here."
        )
        clear.isHidden = true
        needsLayout = true
    }

    /// The first list, still being read after the loading delay.
    func showLoading() {
        isNoFavourites = false
        icon.data = Icon.sessions.pathData
        icon.lineWidth = Icon.sessions.strokeWidth
        showTitle("Loading sessions…", loading: true)
        hint.attributedStringValue = NSAttributedString()
        clear.isHidden = true
        needsLayout = true
    }

    func show(_ filter: SessionFilter, searched: Int, hasFavourites: Bool) {
        isNoFavourites = filter.favouritesOnly && !hasFavourites
        if isNoFavourites {
            icon.data = Icon.star.pathData
            icon.lineWidth = Icon.star.strokeWidth
            showTitle("No favourite sessions yet", loading: false)
            hint.attributedStringValue = Self.wrapped(
                "Star a session to keep it here: ☆ on the selected row, Add to favourites in its right-click menu."
            )
            clear.title = "Show all sessions"
            clear.isHidden = false
            needsLayout = true
            return
        }
        var parts: [String] = []
        if !filter.query.isEmpty { parts.append("“\(filter.query)”") }
        switch filter.branch {
        case .all: break
        case .workspaces: parts.append("workspaces")
        case .branch(let name): parts.append(name)
        }
        if filter.favouritesOnly { parts.append("favourites") }
        if filter.liveOnly { parts.append("live only") }
        if parts.isEmpty {
            icon.data = Icon.sessions.pathData
            icon.lineWidth = Icon.sessions.strokeWidth
            showTitle("No sessions yet", loading: false)
            hint.attributedStringValue = Self.wrapped(
                "Sessions of \(AgentKind.defaultAgent.name) in this project show up here."
            )
            clear.isHidden = true
            needsLayout = true
            return
        }
        icon.data = SessionGlyph.search
        icon.lineWidth = SessionGlyph.lineWidth
        showTitle("No sessions match " + parts.joined(separator: ", "), loading: false)
        let sessions = searched == 1 ? "1 session" : "\(searched) sessions"
        hint.attributedStringValue = Self.wrapped(
            "Searched \(sessions)" + (filter.showsSDK ? "" : ", sdk sessions hidden")
        )
        clear.title = "Clear filters"
        clear.isHidden = !filter.narrows
        needsLayout = true
    }

    /// Shows `text` as the heading of the state, or as the quiet body line of a list still being read: loading is no
    /// news.
    private func showTitle(_ text: String, loading: Bool) {
        title.stringValue = text
        title.use(loading ? DesignTokens.Text.body : DesignTokens.Text.heading)
        title.color = loading ? Theme.Color.textMuted : Theme.Color.textPrimary
        titleHeight = loading ? CGFloat(DesignTokens.Text.body.lineHeight) : SessionListMetrics.emptyTitleHeight
    }

    private static func wrapped(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.minimumLineHeight = SessionListMetrics.emptyHintLine
        style.maximumLineHeight = SessionListMetrics.emptyHintLine
        return NSAttributedString(
            string: text,
            attributes: [
                .font: DesignTokens.Text.small.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .paragraphStyle: style,
            ]
        )
    }

    override func layout() {
        super.layout()
        typealias Dims = SessionListMetrics
        let hintWidth = min(Dims.emptyHintWidth, bounds.width)
        let hintHeight =
            hint.attributedStringValue.length == 0
            ? 0
            : ceil(
                hint.attributedStringValue.boundingRect(
                    with: NSSize(width: hintWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin]
                ).height
            )
        // Icon, title, hint and button with a gap between those shown; the block in the middle of the area.
        let heights = [Dims.emptyIcon, titleHeight, hintHeight, clear.isHidden ? 0 : Dims.clearButtonHeight]
        let shown = heights.filter { $0 > 0 }
        let total = shown.reduce(0, +) + Dims.emptyGap * CGFloat(max(0, shown.count - 1))
        var y = max(Dims.emptyMinTop, ((bounds.height - total) / 2).rounded())
        icon.frame = NSRect(x: (bounds.width - Dims.emptyIcon) / 2, y: y, width: Dims.emptyIcon, height: Dims.emptyIcon)
        y += Dims.emptyIcon + Dims.emptyGap
        title.frame = NSRect(x: 0, y: y, width: bounds.width, height: titleHeight)
        y += titleHeight + Dims.emptyGap
        hint.frame = NSRect(x: (bounds.width - hintWidth) / 2, y: y, width: hintWidth, height: hintHeight)
        if hintHeight > 0 { y += hintHeight + Dims.emptyGap }
        let width = clear.fittingWidth
        clear.frame = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: Dims.clearButtonHeight)
    }
}
