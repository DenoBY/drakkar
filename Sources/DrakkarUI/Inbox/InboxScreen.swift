import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Inbox of a project window: the list on the left and, on the right, a card or the terminal of its session; with
/// several items selected, what they are and what to do with all of them.
///
/// It covers the side panel and the work area, which stay as they were under it: the mode does not change.
final class InboxScreen: FlippedView, InboxCardActions {
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private let project: ProjectStore
    private let list: InboxListColumn
    private let scroll = ChromeScrollView()
    private lazy var card = InboxCardView(actions: self)
    private let pane: InboxTerminalPane
    private var empty: InboxEmptyState?
    private var emptyKind: InboxEmptyState.Kind?
    private var loop: ObservationLoop?
    /// Why the last action on an item did nothing, until the action works.
    private var blocks: [UUID: InboxResumeBlock] = [:] {
        didSet { loop?.renderNow() }
    }
    /// Why taking a point of an item's plan last did nothing, by item and point.
    private var refusals: [UUID: [Int: String]] = [:] {
        didSet { loop?.renderNow() }
    }
    /// The item whose terminal has the keyboard.
    private var terminalItem: UUID?
    /// The bar under the screen, which spans the rail too.
    let statusBar: InboxStatusBar

    init(store: AppStore, project: ProjectStore, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.project = project
        self.pool = pool
        self.hooks = hooks
        list = InboxListColumn(store: store)
        list.machines = hooks.machines
        pane = InboxTerminalPane(store: store, pool: pool, hooks: hooks)
        statusBar = InboxStatusBar(activities: store.activities)
        super.init(frame: .zero)
        list.onSelect = { [weak self] id in self?.select(id) }
        list.onMenu = { [weak self] id, event in self?.showRowMenu(of: id, at: event) }
        list.onDelete = { [weak self] ids in self?.delete(ids) }
        list.onClose = { [weak project] in project?.closeInbox() }
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.tracksContentWidth = true
        scroll.documentView = card
        card.onHeightChange = { [weak self] in self?.needsLayout = true }
        pane.onBackToCard = { [weak self] id in
            self?.store.inboxPanes.showCard(ofItem: id)
            self?.takeKeyboard()
        }
        [list, scroll, pane].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Gives the keyboard to the terminal on show, else to the list.
    func takeKeyboard() {
        guard let window, !isHiddenOrHasHiddenAncestor else { return }
        window.makeFirstResponder(pane.shownTerminal ?? list.keyView)
    }

    // MARK: - Render

    private func render() {
        let inbox = store.inbox
        let panes = store.inboxPanes
        list.render()
        if inbox.selection.isSeveral {
            statusBar.render(showsHints: true, several: true)
            showSeveral()
            needsLayout = true
            return
        }
        let selected = inbox.visibleItems.first { $0.id == inbox.selectedID }
        statusBar.render(showsHints: selected.map { !panes.showsTerminal(ofItem: $0.id) } ?? true, several: false)
        if let selected, panes.showsTerminal(ofItem: selected.id), let session = panes.pane(ofItem: selected.id) {
            showTerminal(of: selected, session: session)
        } else if let selected {
            showCard(of: selected)
        } else {
            showEmpty()
        }
        needsLayout = true
    }

    private func showTerminal(of item: InboxItem, session: PaneModel) {
        scroll.isHidden = true
        pane.isHidden = false
        removeEmpty()
        pane.show(session, ofItem: item.id)
        if terminalItem != item.id, pane.shownTerminal != nil {
            terminalItem = item.id
            takeKeyboard()
        }
    }

    private func showCard(of item: InboxItem) {
        pane.isHidden = true
        pane.letGo()
        scroll.isHidden = false
        removeEmpty()
        let inbox = store.inbox
        let hadTerminal = terminalItem != nil
        terminalItem = nil
        card.show(
            InboxCardContent(
                item: item,
                look: InboxItemLook(item, store: store),
                project: item.projectPath.map(inbox.projectName(atPath:)),
                pendingAnswer: inbox.pendingAnswers[item.id],
                isRerunning: inbox.rerunning.contains(item.id),
                isRunning: !store.automations.runningRuns(of: item.automationID).isEmpty,
                block: inbox.resumeBlock(of: item) ?? blocks[item.id],
                hasSession: store.inboxPanes.pane(ofItem: item.id) != nil,
                sentBy: store.automations.entry(id: item.automationID)?.automation?.runAfter,
                hasProjects: !inbox.projectChoices.isEmpty,
                pointsBeingTaken: Set(inbox.pointsBeingTaken.filter { $0.item == item.id }.map(\.point)),
                refusals: refusals[item.id] ?? [:],
                links: links(of: item),
                explanation: store.automations.failureExplanation(of: item),
                output: store.automations.readableOutput(of: item),
                queueWait: inbox.queueWait(of: item),
                machine: hooks.machines?.machine(of: .inboxItem(item.id.uuidString))?.name,
                offline: offline(of: item)
            )
        )
        if hadTerminal { takeKeyboard() }
    }

    /// The server of `item` while it does not answer, `nil` for this Mac's item and one that answers.
    private func offline(of item: InboxItem) -> OfflineMachine? {
        guard let machine = hooks.machines?.machine(of: .inboxItem(item.id.uuidString)),
            case .offline(let since) = machine.health
        else { return nil }
        return OfflineMachine(name: machine.name, since: since)
    }

    /// Where the links of the points of `item` lead now, read here so that the screen renders again as tabs close.
    private func links(of item: InboxItem) -> [Int: InboxPlanPoint.Taken.Link] {
        guard case .report(let plan, _) = item.kind else { return [:] }
        var links: [Int: InboxPlanPoint.Taken.Link] = [:]
        for (index, point) in plan.enumerated() {
            if let taken = point.taken { links[index] = store.inbox.link(of: taken) }
        }
        return links
    }

    private func showEmpty() {
        let inbox = store.inbox
        if inbox.filter != .any {
            showState(.noMatch)
        } else if inbox.view == .archive {
            showState(.archive)
        } else if store.automations.entries.isEmpty {
            showState(.noAutomations)
        } else {
            showState(.nothing(nextRun: nextRunLine()))
        }
    }

    /// Several items selected: their terminals go on out of sight, and the right side says what they are.
    private func showSeveral() {
        let inbox = store.inbox
        showState(
            .several(
                count: list.selectedRows.count,
                summary: inbox.selectionSummary,
                inArchive: inbox.view == .archive
            )
        )
    }

    private func showState(_ kind: InboxEmptyState.Kind) {
        pane.isHidden = true
        pane.letGo()
        scroll.isHidden = true
        let hadTerminal = terminalItem != nil
        terminalItem = nil
        if kind != emptyKind {
            removeEmpty()
            let state = InboxEmptyState(kind: kind)
            let inbox = store.inbox
            state.onClearFilter = { [weak inbox] in inbox?.setFilter(.any) }
            state.onAutomations = { [weak hooks] in hooks?.perform(.openSettings(page: InboxScreen.automationsPage)) }
            state.onArchive = { [weak self] in
                guard let self else { return }
                archive(list.selectedRows)
            }
            state.onRestore = { [weak self] in
                guard let self else { return }
                restore(list.selectedRows)
            }
            state.onDelete = { [weak self] in
                guard let self else { return }
                delete(list.selectedRows)
            }
            addSubview(state)
            empty = state
            emptyKind = kind
        }
        if hadTerminal { takeKeyboard() }
    }

    private func removeEmpty() {
        empty?.removeFromSuperview()
        empty = nil
        emptyKind = nil
    }

    /// `Next run: Morning logs, tomorrow at 08:00.`, `nil` when nothing runs on its own.
    private func nextRunLine() -> String? {
        let now = Date()
        let next = store.automations.entries.compactMap { entry -> (String, Date)? in
            guard entry.isEnabled, let automation = entry.automation,
                let date = automation.schedule.nextFiring(after: now, calendar: .current, timeZone: TimeZone.current)
            else { return nil }
            return (automation.name, date)
        }
        guard let first = next.min(by: { $0.1 < $1.1 }) else { return nil }
        return "Next run: \(first.0), \(InboxFormat.nextRun(first.1, now: now))."
    }

    // A click nothing here takes would reach what the screen covers: the rows of the side panel, with their menus.
    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let listWidth = InboxMetrics.listWidth
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: bounds.height)
        let right = NSRect(x: listWidth, y: 0, width: max(0, bounds.width - listWidth), height: bounds.height)
        scroll.frame = right
        pane.frame = right
        empty?.frame = right
        let width = scroll.contentSize.width
        let height = max(card.contentHeight(width: width), scroll.contentSize.height)
        if card.frame.size != NSSize(width: width, height: height) {
            card.setFrameSize(NSSize(width: width, height: height))
        }
    }

    // MARK: - Selecting

    private func select(_ id: UUID) {
        store.inbox.select(id)
        store.inboxPanes.returnToTerminal(ofItem: id)
        window?.makeFirstResponder(list.keyView)
    }

    // MARK: - InboxCardActions

    func archive(_ item: InboxItem) {
        archive([item.id])
    }

    /// `Archive` of the items, one notice for all; working sessions among them ask first, once.
    private func archive(_ ids: [UUID]) {
        guard store.inbox.archive(ids) == .asksFirst else { return }
        askBeforeStopping(ids, deleting: false)
    }

    /// `Delete`: to the Trash with Undo, one notice for all; a working session or task asks first, as Archive does.
    private func delete(_ ids: [UUID]) {
        guard store.inbox.delete(ids) == .asksFirst else { return }
        askBeforeStopping(ids, deleting: true)
    }

    private func restore(_ ids: [UUID]) {
        store.inbox.restore(ids)
    }

    /// One question for every agent that would stop: `Delete 3 items and stop 2 agents?`.
    private func askBeforeStopping(_ chosen: [UUID], deleting: Bool) {
        let inbox = store.inbox
        // Those of a server that does not answer stay as they are: the question names only what goes.
        let ids = inbox.reachable(chosen)
        let places = ids.filter { deleting ? inbox.deleteStopsAgent($0) : inbox.archiveStopsAgent($0) }
            .compactMap { inbox.item($0).flatMap(busyPlace(of:)) }
        guard let window, !places.isEmpty else { return }
        let verb = deleting ? "Delete" : "Archive"
        let several = places.count > 1
        let agents = several ? "\(places.count) agents" : "the agent"
        let stops = several ? "These agents stop" : "This agent stops"
        let consequence =
            deleting
            ? "\(stops), and the \(ids.count > 1 ? "items go" : "item goes") to the Trash."
            : "\(stops). You can continue \(several ? "their sessions" : "its session") in the terminal from Archive."
        let confirmation = BusyAgentsDialog(
            title: ids.count > 1 ? "\(verb) \(ids.count) items and stop \(agents)?" : "\(verb) and stop \(agents)?",
            consequence: consequence,
            places: [],
            action: verb,
            extra: places
        )
        let dialog = confirmation.dialog
        let cancel: () -> Void = { [weak dialog] in dialog?.close() }
        let accept: () -> Void = { [weak dialog, weak self] in
            dialog?.close()
            if deleting {
                self?.store.inbox.delete(chosen, confirmed: true)
            } else {
                self?.store.inbox.archive(chosen, confirmed: true)
            }
        }
        confirmation.cancel.onPress = cancel
        dialog.onCancel = cancel
        confirmation.confirm.onPress = accept
        dialog.onDefault = accept
        dialog.show(in: window)
    }

    /// The line of the agent that would stop: the item's session, or the agent of its running task.
    private func busyPlace(of item: InboxItem) -> PlaceLine? {
        if let session = store.inboxPanes.pane(ofItem: item.id) {
            return PlaceLine(
                agent: session.kind,
                name: item.title,
                kind: .inbox,
                status: session.displayStatus,
                word: session.statusWord
            )
        }
        guard case .started(let task) = item.kind, task.status == .working || task.status == .needsYou else {
            return nil
        }
        return PlaceLine(
            agent: store.automations.agent(of: item),
            name: task.workspace ?? item.title,
            kind: .workspace,
            status: task.status == .needsYou ? .needsYou : .working
        )
    }

    func restore(_ item: InboxItem) {
        store.inbox.restore(item.id)
    }

    // MARK: - Row menu

    /// The menu of the row: of all the items selected when it is one of several, else of its own item, which leaves the
    /// selection as it is.
    private func showRowMenu(of id: UUID, at event: NSEvent) {
        guard let window, let item = store.inbox.item(id) else { return }
        let selection = store.inbox.selection
        if selection.isSeveral, selection.ids.contains(id) {
            showSeveralMenu(at: event, in: window)
            return
        }
        let menu = InboxRowMenu.menu(
            for: item,
            hasSession: store.inboxPanes.pane(ofItem: id) != nil,
            actions: InboxRowMenu.Actions(
                openTerminal: { [weak self] in
                    self?.select(id)
                    self?.openTerminal(of: item)
                },
                archive: { [weak self] in self?.archive(item) },
                restore: { [weak self] in self?.restore(item) },
                delete: { [weak self] in self?.delete([id]) }
            ),
            keymap: store.settings.keymap
        )
        list.showsMenu(of: id, true)
        menu.show(in: window, anchor: nil, placement: .at(event.locationInWindow)) { [weak self] in
            self?.list.showsMenu(of: id, false)
        }
    }

    private func showSeveralMenu(at event: NSEvent, in window: NSWindow) {
        let ids = list.selectedRows
        let entries = InboxRowMenu.entries(
            forSeveral: ids.count,
            inArchive: store.inbox.view == .archive,
            actions: InboxRowMenu.Actions(
                openTerminal: {},
                archive: { [weak self] in self?.archive(ids) },
                restore: { [weak self] in self?.restore(ids) },
                delete: { [weak self] in self?.delete(ids) }
            ),
            keymap: store.settings.keymap
        )
        PopupMenu(entries, width: InboxMetrics.rowMenuWidth)
            .show(in: window, anchor: nil, placement: .at(event.locationInWindow)) {}
    }

    func openTerminal(of item: InboxItem) {
        Task { [weak self] in
            guard let self else { return }
            let block = await store.inboxPanes.open(item.id)
            blocks[item.id] = block
        }
    }

    func answer(_ item: InboxItem, label: String) {
        Task { [weak self] in
            guard let self else { return }
            switch await store.inbox.answer(item.id, label: label) {
            case .sent: blocks[item.id] = nil
            case .blocked(let block): blocks[item.id] = block
            }
        }
    }

    func notATask(_ item: InboxItem) {
        store.inbox.notATask(item.id)
    }

    func runAgain(_ item: InboxItem) {
        Task { [weak self] in
            guard let self else { return }
            switch await store.inbox.runAgain(item.id) {
            case .sent: blocks[item.id] = nil
            case .blocked(let block): blocks[item.id] = block
            }
        }
    }

    func openWorkspace(of item: InboxItem) {
        store.inbox.openWorkspace(ofItem: item.id)
    }

    func goToAgent(of item: InboxItem, point: Int) {
        take(item, point: point) { try await self.store.inbox.goToAgent(ofItem: item.id, point: point) }
    }

    func add(_ item: InboxItem, point: Int, from button: ChromeButton) {
        guard item.projectPath == nil else {
            take(item, point: point) { try await self.store.inbox.addToBacklog(item.id, point: point) }
            return
        }
        chooseProject(for: planPoint(point, of: item), from: button, placement: .belowTrailing) { [weak self] choices in
            var entries: [MenuEntry] = [.header("ADD TO BACKLOG OF")]
            for choice in choices {
                var row = MenuItem(choice.project.name) {
                    self?.take(item, point: point) {
                        try await self?.store.inbox.addToBacklog(item.id, point: point, project: choice.project.root)
                    }
                }
                row.note = choice.note?.rawValue
                entries.append(.item(row))
            }
            return PopupMenu(entries, width: InboxMetrics.projectMenuWidth)
        }
    }

    func start(_ item: InboxItem, point: Int, from button: ChromeButton, placement: PopupMenu.Placement) {
        let start: (URL?, InboxStartPlace) -> Void = { [weak self] project, place in
            self?.take(item, point: point) {
                try await self?.store.inbox.startAgent(item.id, point: point, project: project, in: place)
            }
        }
        guard let path = item.projectPath else {
            chooseProject(for: planPoint(point, of: item), from: button, placement: placement) { [weak self] choices in
                InboxStartMenu.projects(choices, branch: { self?.mainBranch(of: $0) }, pick: start)
            }
            return
        }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let menu = InboxStartMenu.places(
            in: store.inbox.projectName(atPath: path),
            branch: mainBranch(of: root)
        ) { start(nil, $0) }
        show(menu, from: button, placement: placement)
    }

    /// What the main checkout of the project at `root` has checked out, `nil` when that is not one branch or the
    /// project is not open.
    private func mainBranch(of root: URL) -> String? {
        guard let project = store.project(at: root), !project.repository.isMultiRepo else { return nil }
        return project.main.branch
    }

    /// Shows `menu` under `button`, which stays lit while it is open.
    private func show(_ menu: PopupMenu, from button: ChromeButton, placement: PopupMenu.Placement) {
        guard let window else { return }
        button.isOn = true
        menu.show(in: window, anchor: button.convert(button.bounds, to: nil), placement: placement) { [weak button] in
            button?.isOn = false
        }
    }

    func undoAdd(_ item: InboxItem, point: Int) {
        take(item, point: point) { try await self.store.inbox.undoAddToBacklog(item.id, point: point) }
    }

    /// Runs what takes a point of the plan; what it refused stands at the point, where the click was.
    private func take(_ item: InboxItem, point: Int, _ action: @escaping () async throws -> Void) {
        Task { [weak self] in
            do {
                try await action()
                self?.refusals[item.id]?[point] = nil
            } catch {
                self?.refusals[item.id, default: [:]][point] = ErrorText.of(error)
            }
        }
    }

    /// An automation with no project asks each time: nothing goes anywhere on its own, what the agent suggests neither.
    private func chooseProject(
        for point: InboxPlanPoint?,
        from button: ChromeButton,
        placement: PopupMenu.Placement,
        menu: @escaping ([InboxProjectChoice]) -> PopupMenu
    ) {
        guard let point else { return }
        Task { [weak self, weak button] in
            guard let self else { return }
            let choices = await store.inbox.projectChoices(for: point)
            // Re-check after await: the card may have gone with its button.
            guard let window, let button, button.window === window else { return }
            show(menu(choices), from: button, placement: placement)
        }
    }

    private func planPoint(_ index: Int, of item: InboxItem) -> InboxPlanPoint? {
        guard case .report(let plan, _) = item.kind, plan.indices.contains(index) else { return nil }
        return plan[index]
    }

    func showTools(of item: InboxItem) {
        store.inbox.showTools(of: item)
    }

    func showTaskLimit(of item: InboxItem) {
        store.inbox.showTaskLimit(of: item)
    }

    func canTurnOn(_ reason: InboxReasonRow) -> Bool {
        store.inbox.canTurnOn(reason)
    }

    func showAllow(of block: InboxResumeBlock) {
        store.inbox.showAllow(of: block)
    }

    func openSetup(atPath path: String) {
        guard let target = store.project(at: URL(filePath: path, directoryHint: .isDirectory)) else { return }
        project.closeInbox()
        store.select(target)
        hooks.perform(.openWorkspaceSettings(target))
    }

    func opens(_ target: MarkdownLinkTarget) {
        if case .external(let url) = target { NSWorkspace.shared.open(url) }
    }

    func cancelled() {
        project.closeInbox()
    }

    /// The pages of Settings the Inbox leads to.
    static let automationsPage = "automations"
}

/// The menus of `Start agent`: where the agent runs, each place with what it means on a second line, and, for an
/// item with no project, first which project's.
enum InboxStartMenu {
    private static func placeEntries(
        project: String,
        branch: String?,
        pick: @escaping (InboxStartPlace) -> Void
    ) -> [MenuEntry] {
        var workspace = MenuItem("New workspace", icon: .workspaces) { pick(.newWorkspace) }
        workspace.subtitle = "Own copy and branch — merge when it's done"
        workspace.iconColor = Theme.Color.textMuted
        var main = MenuItem("Main checkout", icon: .branch) { pick(.mainCheckout) }
        main.subtitle = "Works right in \(project), on your current branch"
        main.note = branch
        main.iconColor = Theme.Color.textMuted
        return [.item(workspace), .item(main)]
    }

    /// Returns the menu of an item with a project: the title of the button says what it is for, so no header.
    ///
    /// - Parameters:
    ///   - project: The project's name.
    ///   - branch: What its main checkout has checked out, `nil` when that is not known.
    ///   - pick: Takes the place picked.
    /// - Returns: The menu, `New workspace` and `Main checkout`.
    static func places(
        in project: String,
        branch: String?,
        pick: @escaping (InboxStartPlace) -> Void
    ) -> PopupMenu {
        PopupMenu(placeEntries(project: project, branch: branch, pick: pick), width: InboxMetrics.placeMenuWidth)
    }

    /// Returns the menu of an item with no project: without one there is no telling whose main checkout it would be.
    ///
    /// - Parameters:
    ///   - choices: The projects.
    ///   - branch: What the main checkout of the project at a root has checked out, `nil` when not known.
    ///   - pick: Takes the project and place picked.
    /// - Returns: The menu, a row for each project with its places in a submenu.
    static func projects(
        _ choices: [InboxProjectChoice],
        branch: @escaping (URL) -> String?,
        pick: @escaping (URL, InboxStartPlace) -> Void
    ) -> PopupMenu {
        var entries: [MenuEntry] = [.header("START AGENT IN")]
        for choice in choices {
            let root = choice.project.root
            let name = choice.project.name
            var row = MenuItem(name)
            row.note = choice.note?.rawValue
            row.showsMore = true
            row.submenu = {
                places(in: name, branch: branch(root)) { pick(root, $0) }
            }
            entries.append(.item(row))
        }
        let menu = PopupMenu(entries, width: InboxMetrics.projectMenuWidth)
        menu.submenuPlacement = SubmenuPlacement(side: .right, gap: DesignTokens.Space.s2)
        return menu
    }
}

/// What the right side says with nothing to show.
final class InboxEmptyState: FlippedView {
    /// Which of them.
    enum Kind: Equatable {
        case noMatch
        case archive
        case noAutomations
        case nothing(nextRun: String?)
        /// Several items selected: how many, what they are, and whether they are in Archive.
        case several(count: Int, summary: String, inArchive: Bool)
    }

    var onClearFilter: (() -> Void)?
    var onAutomations: (() -> Void)?
    /// `Archive` of the items selected.
    var onArchive: (() -> Void)?
    /// `Restore to Inbox` of the items selected.
    var onRestore: (() -> Void)?
    /// `Delete` of the items selected.
    var onDelete: (() -> Void)?
    private let icon: IconView
    private let title: TextLabel
    private let detail: TextLabel?
    /// The buttons, side by side under the words.
    private var actions: [ChromeButton] = []

    init(kind: Kind) {
        let icon = kind == .noMatch ? Icon.search : .inbox
        self.icon = IconView(icon, size: InboxMetrics.emptyIcon, color: Theme.Color.borderControl)
        var words: String?
        var titleText = ""
        switch kind {
        case .noMatch:
            titleText = "No items match"
        case .archive:
            titleText = "Archive is empty"
        case .noAutomations:
            titleText = "No automations yet"
            words = "An automation runs a prompt on a schedule and leaves its result here."
        case .nothing(let nextRun):
            titleText = "Nothing in the Inbox"
            words = ["Reports, questions and failed runs land here.", nextRun].compactMap(\.self).joined(
                separator: "\n"
            )
        case .several(let count, let summary, _):
            titleText = "\(count) items selected"
            words = summary
        }
        title = TextLabel(titleText, style: DesignTokens.Text.title, color: Theme.Color.textPrimary)
        detail = words.map { TextLabel($0, style: DesignTokens.Text.body, color: Theme.Color.textMuted).wraps() }
        super.init(frame: .zero)
        detail?.alignment = .center
        title.alignment = .center
        [self.icon, title].forEach(addSubview)
        if let detail { addSubview(detail) }
        actions = buttons(of: kind)
        actions.forEach(addSubview)
    }

    private func buttons(of kind: Kind) -> [ChromeButton] {
        func button(_ title: String, _ style: ChromeButton.Style, _ action: @escaping (InboxEmptyState) -> Void)
            -> ChromeButton
        {
            let button = ChromeButton(title, style: style)
            button.onPress = { [weak self] in if let self { action(self) } }
            return button
        }
        switch kind {
        case .noMatch:
            return [button("Clear filters", .secondary) { $0.onClearFilter?() }]
        case .archive:
            return []
        case .noAutomations, .nothing:
            return [button("Automations", .link) { $0.onAutomations?() }]
        case .several(_, _, let inArchive):
            let first =
                inArchive
                ? button("Restore to Inbox", .secondary) { $0.onRestore?() }
                : button("Archive", .secondary) { $0.onArchive?() }
            return [first, button("Delete", .secondary) { $0.onDelete?() }]
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let textWidth = min(Dims.emptyTextWidth, bounds.width - Dims.cardSide * 2)
        let side = Dims.emptyIcon
        let titleHeight = title.fittingSize.height
        let detailHeight = detail?.fittingHeight(width: textWidth) ?? 0
        let actionHeight = actions.isEmpty ? 0 : Metrics.dialogButtonHeight
        let gap = DesignTokens.Space.s6
        let total =
            side + DesignTokens.Space.s8 + titleHeight + (detail == nil ? 0 : gap + detailHeight)
            + (actions.isEmpty ? 0 : DesignTokens.Space.s8 + actionHeight)
        var y = ((bounds.height - total) / 2).rounded()
        icon.frame = NSRect(x: (bounds.width - side) / 2, y: y, width: side, height: side)
        y += side + DesignTokens.Space.s8
        title.frame = NSRect(x: (bounds.width - textWidth) / 2, y: y, width: textWidth, height: titleHeight)
        y += titleHeight
        if let detail {
            y += gap
            detail.frame = NSRect(x: (bounds.width - textWidth) / 2, y: y, width: textWidth, height: detailHeight)
            y += detailHeight
        }
        guard !actions.isEmpty else { return }
        y += DesignTokens.Space.s8
        let buttonGap = DesignTokens.Space.s8
        let widths = actions.map(\.intrinsicContentSize.width)
        var x = ((bounds.width - widths.reduce(0, +) - buttonGap * CGFloat(actions.count - 1)) / 2).rounded()
        for (button, width) in zip(actions, widths) {
            button.frame = NSRect(x: x, y: y, width: width, height: actionHeight)
            x += width + buttonGap
        }
    }
}

/// The status bar while the Inbox is open: where it is, its keys and the corner of background activities.
final class InboxStatusBar: Surface {
    private static let oneHints = [KeyHint("↑↓", "select"), KeyHint("Esc", "close")]
    private static let severalHints = [KeyHint("↑↓", "select"), KeyHint("⇧↑↓", "extend"), KeyHint("Esc", "close")]
    private let location = TextLabel(
        "This Mac · Inbox",
        style: DesignTokens.Text.monoSmall,
        color: Theme.Color.textMuted
    )
    private let hints = KeyHintLine(InboxStatusBar.oneHints)
    private var showsSeveral = false
    private let tasks: ActivityCorner

    init(activities: ActivityCenter) {
        tasks = ActivityCorner(center: activities)
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        [location, hints, tasks].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// While a terminal holds the keyboard, the keys of the list don't apply; with several items selected ⇧↑↓ joins
    /// them.
    func render(showsHints: Bool, several: Bool) {
        hints.isHidden = !showsHints
        if several != showsSeveral {
            showsSeveral = several
            hints.show(several ? Self.severalHints : Self.oneHints)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let height = bounds.height
        place(location, x: Dims.barSide, height: height, width: location.fittingWidth)
        let barRight = bounds.width - Dims.barSide
        let tasksStart = tasks.place(atRight: barRight, height: height)
        let right = tasksStart < barRight ? tasksStart - Metrics.statusBarGap : barRight
        let hintsWidth = hints.fittingWidth
        hints.frame = NSRect(x: right - hintsWidth, y: 0, width: hintsWidth, height: height)
    }
}
