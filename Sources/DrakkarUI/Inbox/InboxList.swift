import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The left side of the Inbox: `Inbox | Archive`, the Project chip and the rows.
///
/// It keeps the keyboard while no terminal does: ↑↓ move the selection, ⇧↑↓ extend it, ⌘A selects every row, Esc
/// closes the Inbox. A click selects one row, ⌘-click adds or takes one away, ⇧-click selects the run from the last
/// row clicked.
final class InboxListColumn: Surface {
    private let store: AppStore
    /// Asks to select an item alone, which may bring back its terminal.
    var onSelect: ((UUID) -> Void)?
    /// Esc.
    var onClose: (() -> Void)?
    /// A right click on a row.
    var onMenu: ((UUID, NSEvent) -> Void)?
    /// Delete of the trees (⌘⌫, or what Settings › Keymap gives it) on the selected items, in the list's order.
    var onDelete: (([UUID]) -> Void)?
    private let head = Surface()
    private let segments = SegmentedControl([Segment("Inbox"), Segment("Archive")], selectedIndex: 0, size: .small)
    private let shown = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let chip = FilterChip(name: "Project")
    private var filterMenu: PopupMenu?
    /// Machine: the items of one machine; shown while they come from more than one.
    private let machineChip = FilterChip(name: "Machine")
    private var machineMenu: PopupMenu?
    /// The machines the items come from, their labels and the Machine filter; `nil` shows this Mac's alone.
    var machines: MachineMarks?
    /// The problems of the machines of the items, once each above the rows.
    private var banners: [MachineBannerView] = []
    /// Why no row is left over the filters.
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    /// `Loading dev-1's items…` over the rows.
    private let loadingLine = MachineLoadingLine()
    private let scroll = ChromeScrollView()
    private let rows = InboxRowsView()
    private var rowViews: [UUID: InboxRowView] = [:]
    private var headingViews: [InboxGroup.Heading: ListHeadingView] = [:]
    private var groups: [InboxGroup] = []
    private var order: [UUID] = []

    init(store: AppStore) {
        self.store = store
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        head.dividers = [.bottom]
        chip.emptyValue = "Any"
        chip.onClick = { [weak self] in self?.toggleMenu() }
        chip.onClear = { [weak store] in store?.inbox.setFilter(.any) }
        machineChip.emptyValue = "Any"
        machineChip.isHidden = true
        machineChip.onClick = { [weak self] in self?.toggleMachineMenu() }
        machineChip.onClear = { [weak self] in self?.machines?.setFilter(.inbox, to: nil) }
        note.isHidden = true
        rows.addSubview(note)
        rows.addSubview(loadingLine)
        segments.onChange = { [weak store] index in store?.inbox.setView(index == 0 ? .inbox : .archive) }
        [segments, shown, machineChip, chip].forEach(head.addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = rows
        rows.onKey = { [weak self] event in self?.key(event) ?? false }
        rows.onSelectAll = { [weak self] in
            guard let self else { return }
            store.inbox.selectAll(in: order)
        }
        rows.pressesDelete = { [weak self] event in self?.pressesDelete(event) ?? false }
        addSubview(head)
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The view that takes the keyboard.
    var keyView: NSView { rows }

    /// Shows the list as the store has it.
    func render() {
        let inbox = store.inbox
        segments.setCount(inbox.askingCount > 0 ? inbox.askingCount : nil, at: 0)
        segments.selectedIndex = inbox.view == .inbox ? 0 : 1
        renderChip()
        let items = machineItems(inbox.visibleItems)
        renderMachines(all: inbox.visibleItems, shown: items)
        let now = Date()
        groups = inbox.groups(of: items, now: now)
        var kept: [UUID: InboxRowView] = [:]
        for group in groups {
            let isUnderDay = if case .day? = group.heading { true } else { false }
            for item in group.items {
                let row = rowViews[item.id] ?? makeRow(of: item.id)
                row.show(
                    item,
                    look: InboxItemLook(item, store: store),
                    isAsking: inbox.isAsking(item),
                    project: placeName(of: item),
                    time: InboxFormat.rowTime(item.createdAt, now: now, isUnderDay: isUnderDay),
                    machine: machines?.machine(of: .inboxItem(item.id.uuidString))
                )
                row.isSelected = inbox.selection.ids.contains(item.id)
                kept[item.id] = row
            }
        }
        for (id, row) in rowViews where kept[id] == nil { row.removeFromSuperview() }
        rowViews = kept
        order = groups.flatMap(\.items).map(\.id)
        renderHeadings()
        needsLayout = true
    }

    private func makeRow(of id: UUID) -> InboxRowView {
        let row = InboxRowView()
        row.onSelect = { [weak self] modifiers in self?.click(id, holding: modifiers) }
        row.onMenu = { [weak self] event in self?.onMenu?(id, event) }
        rows.addSubview(row)
        return row
    }

    private func renderHeadings() {
        var kept: [InboxGroup.Heading: ListHeadingView] = [:]
        for heading in groups.compactMap(\.heading) {
            let view = headingViews[heading] ?? ListHeadingView(heading.title)
            if view.superview == nil { rows.addSubview(view) }
            kept[heading] = view
        }
        for (heading, view) in headingViews where kept[heading] == nil { view.removeFromSuperview() }
        headingViews = kept
    }

    /// Lights the row of `id` while its menu is open.
    func showsMenu(of id: UUID, _ isOpen: Bool) {
        rowViews[id]?.isMenuOpen = isOpen
    }

    /// The items selected among the rows, top to bottom.
    var selectedRows: [UUID] {
        order.filter(store.inbox.selection.ids.contains)
    }

    private func click(_ id: UUID, holding modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            store.inbox.toggleSelection(id, in: order)
        } else if modifiers.contains(.shift) {
            store.inbox.extendSelection(to: id, in: order)
        } else {
            onSelect?(id)
        }
        window?.makeFirstResponder(rows)
    }

    /// The items the Machine filter leaves.
    private func machineItems(_ items: [InboxItem]) -> [InboxItem] {
        guard let machines, let picked = machines.filter(.inbox) else { return items }
        return items.filter { machines.passes(.inboxItem($0.id.uuidString), filter: picked) }
    }

    /// The Machine chip, the banners of the machines that do not answer, the loading line and the empty filter.
    private func renderMachines(all: [InboxItem], shown items: [InboxItem]) {
        guard let machines else { return }
        let things = all.map { MarkedThing.inboxItem($0.id.uuidString) }
        let choices = machines.filterChoices(for: things)
        let picked = machines.filter(.inbox)
        machineChip.isHidden = choices.isEmpty && picked == nil
        machineChip.show(value: picked, isOpen: machineMenu != nil)
        if picked != nil { shown.stringValue = "\(items.count) of \(all.count)" }
        let wanted = machines.banners(for: items.map { .inboxItem($0.id.uuidString) }).filter(\.isOffline)
        if banners.map(\.banner) != wanted {
            banners.forEach { $0.removeFromSuperview() }
            banners = wanted.map { problem in
                let view = MachineBannerView()
                view.show(problem, text: problem.kind == .offline ? "\(problem.text). Its items as of then." : nil)
                view.onAction = { [weak machines] in machines?.machines.perform(problem.request) }
                rows.addSubview(view)
                return view
            }
        }
        let loading = (machines.loading[.inbox] ?? []).filter { name in picked == nil || picked == name }.sorted()
        loadingLine.text = loading.first.map { "Loading \($0)'s items…" }
        if !loading.isEmpty {
            note.stringValue = ""
        } else if items.isEmpty, let picked, !all.isEmpty {
            note.stringValue = "No items match. Nothing from \(picked) here."
        } else {
            note.stringValue = ""
        }
        note.isHidden = note.stringValue.isEmpty
    }

    private func toggleMachineMenu() {
        if let machineMenu {
            machineMenu.close()
            return
        }
        guard let window, let machines else { return }
        let things = store.inbox.visibleItems.map { MarkedThing.inboxItem($0.id.uuidString) }
        let menu = PopupMenu(
            MachineFilterMenu.entries(
                machines.filterChoices(for: things),
                selected: machines.filter(.inbox),
                allTitle: "Any"
            ) { [weak machines] name in machines?.setFilter(.inbox, to: name) },
            width: MachineMetrics.filterMenuWidth
        )
        machineMenu = menu
        let anchor = machineChip.convert(machineChip.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowTrailing) { [weak self] in
            self?.machineMenu = nil
            self?.render()
        }
        render()
    }

    private func placeName(of item: InboxItem) -> String {
        item.projectPath.map(store.inbox.projectName(atPath:)) ?? "no project"
    }

    private func renderChip() {
        let inbox = store.inbox
        chip.isHidden = !inbox.showsFilter
        let choices = inbox.filterChoices
        let current = choices.first { $0.filter == inbox.filter }
        switch inbox.filter {
        case .any:
            chip.showsName = true
            chip.show(value: nil, isOpen: filterMenu != nil)
            shown.stringValue = ""
        case .project, .noProject:
            let title = current?.title ?? ""
            // A long value takes the name's room, with the whole in the tooltip.
            chip.showsName = title.count <= 6
            chip.toolTip = title.count <= 6 ? nil : "Project: \(title)"
            var style = FilterChip.ValueStyle.strong
            if case .project = inbox.filter { style = .mono(Theme.Color.textBody) }
            chip.show(value: title, isOpen: filterMenu != nil, style: style)
            let total = choices.first { $0.filter == .any }?.count ?? 0
            shown.stringValue = "\(inbox.visibleItems.count) of \(total)"
        }
    }

    private func toggleMenu() {
        if let filterMenu {
            filterMenu.close()
            return
        }
        guard let window else { return }
        let view = PopupMenu(menuEntries(), width: InboxMetrics.filterMenuWidth)
        filterMenu = view
        view.show(in: window, anchor: chip.convert(chip.bounds, to: nil), placement: .belowTrailing) { [weak self] in
            self?.filterMenu = nil
            self?.render()
        }
        renderChip()
    }

    /// `Any`, then the projects with the one this window shows first, `No project` last; each with its number, the
    /// current one ticked, one nothing falls under pale.
    private func menuEntries() -> [MenuEntry] {
        let inbox = store.inbox
        let choices = inbox.filterChoices
        func entry(_ choice: InboxFilterChoice, mono: Bool) -> MenuEntry {
            let isOn = choice.filter == inbox.filter
            var item = MenuItem(choice.title) { [weak inbox] in inbox?.setFilter(choice.filter) }
            item.tick = isOn
            item.note = "\(choice.count)"
            item.noteColor = isOn ? Theme.Color.textBody : Theme.Color.textMuted
            item.titleLook.isMono = mono
            // swiftlint:disable:next empty_count
            let hasNone = choice.count == 0
            item.titleLook.color = hasNone && !isOn ? Theme.Color.textMuted : Theme.Color.textBody
            return .item(item)
        }
        let any = choices.filter { $0.filter == .any }.map { entry($0, mono: false) }
        let none = choices.filter { $0.filter == .noProject }.map { entry($0, mono: false) }
        let current = store.appWindows.windows.first { $0.id == store.appWindows.keyWindowID }?.selectedProject?.project
            .root
            .path(percentEncoded: false)
        let projects = choices.filter { choice in
            if case .project = choice.filter { return true }
            return false
        }
        let ordered =
            projects.filter { $0.filter == .project(current ?? "") }
            + projects.filter { $0.filter != .project(current ?? "") }
        return any + [.divider] + ordered.map { entry($0, mono: true) } + none
    }

    private func key(_ event: NSEvent) -> Bool {
        if pressesDelete(event) {
            deleteSelected()
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case BacklogKey.escape:
            onClose?()
        case BacklogKey.down where flags == .shift:
            extend(by: 1)
        case BacklogKey.up where flags == .shift:
            extend(by: -1)
        case BacklogKey.down:
            move(by: 1)
        case BacklogKey.up:
            move(by: -1)
        default:
            return false
        }
        return true
    }

    private func pressesDelete(_ event: NSEvent) -> Bool {
        Keymap.treeCommand(pressedBy: event, in: store.settings.keymap) == .delete
    }

    private func deleteSelected() {
        let selected = selectedRows
        guard !selected.isEmpty else { return }
        onDelete?(selected)
    }

    /// Moves to the next row, leaving it alone selected; past either end several become the one at the lead.
    private func move(by step: Int) {
        guard !order.isEmpty else { return }
        let current = order.firstIndex { $0 == store.inbox.selectedID }
        let next = current.map { min(max($0 + step, 0), order.count - 1) } ?? 0
        guard next != current || store.inbox.selection.isSeveral else { return }
        onSelect?(order[next])
        reveal(order[next])
    }

    private func extend(by step: Int) {
        store.inbox.extendSelection(by: step, in: order)
        if let lead = store.inbox.selectedID { reveal(lead) }
    }

    private func reveal(_ id: UUID) {
        guard let row = rowViews[id] else { return }
        rows.scrollToVisible(row.frame.insetBy(dx: 0, dy: -(ListHeading.height + InboxMetrics.rowGap)))
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let width = bounds.width - 1
        head.frame = NSRect(x: 0, y: 0, width: width, height: Dims.headHeight)
        // The band above the bottom divider: its middle is the tab strip's line.
        let line = Dims.headHeight - 1
        let segmentsSize = segments.fittingSize
        segments.frame = NSRect(
            x: Dims.headLeft,
            y: (line - segmentsSize.height) / 2,
            width: segmentsSize.width,
            height: segmentsSize.height
        )
        var right = width - Dims.headRight
        if !machineChip.isHidden {
            // A narrow column drops the chip's name first, keeping its value: `dev-1 ×`.
            let project = chip.isHidden ? 0 : chip.fittingSize.width + DesignTokens.Space.s8
            let room = right - project - segments.frame.maxX - DesignTokens.Space.s8
            machineChip.showsName = true
            if machineChip.fittingSize.width > room {
                machineChip.showsName = false
                machineChip.toolTip = "Machine: \(machines?.filter(.inbox) ?? "Any")"
            } else {
                machineChip.toolTip = nil
            }
        }
        for view in [machineChip, chip] where !view.isHidden {
            let chipSize = view.fittingSize
            right -= chipSize.width
            view.frame = NSRect(
                x: right,
                y: (line - chipSize.height) / 2,
                width: chipSize.width,
                height: chipSize.height
            )
            right -= DesignTokens.Space.s8
        }
        // The count goes before it would run into Inbox | Archive.
        let fitsShown = right - shown.fittingWidth >= segments.frame.maxX + DesignTokens.Space.s8
        let shownWidth = shown.stringValue.isEmpty || !fitsShown ? 0 : shown.fittingWidth
        head.place(shown, x: right - shownWidth, height: line, width: shownWidth)
        scroll.frame = NSRect(x: 0, y: Dims.headHeight, width: width, height: max(0, bounds.height - Dims.headHeight))
        let documentWidth = scroll.contentSize.width
        var y = Dims.rowsInset
        let inner = documentWidth - Dims.rowsInset * 2
        for banner in banners {
            let height = banner.height(forWidth: inner)
            banner.frame = NSRect(x: Dims.rowsInset, y: y, width: inner, height: height)
            y += height + MachineMetrics.bannerGap
        }
        if !loadingLine.isHidden {
            let height = MachineLoadingLine.height
            loadingLine.frame = NSRect(
                x: Dims.rowsInset + DesignTokens.Space.s8,
                y: y + DesignTokens.Space.s6,
                width: inner - DesignTokens.Space.s16,
                height: height
            )
            y += height + DesignTokens.Space.s12
        }
        if !note.isHidden {
            let height = note.fittingHeight(width: inner - DesignTokens.Space.s16)
            note.frame = NSRect(
                x: Dims.rowsInset + DesignTokens.Space.s8,
                y: y + DesignTokens.Space.s6,
                width: inner - DesignTokens.Space.s16,
                height: height
            )
            y += height + DesignTokens.Space.s12
        }
        y = layoutGroups(from: y, width: inner)
        rows.setFrameSize(NSSize(width: documentWidth, height: max(y + Dims.rowsInset, scroll.contentSize.height)))
    }

    private func layoutGroups(from top: CGFloat, width: CGFloat) -> CGFloat {
        typealias Dims = InboxMetrics
        let selected = store.inbox.selection.ids
        var y = top
        var highlights: [NSRect] = []
        for group in groups {
            if let view = group.heading.flatMap({ headingViews[$0] }) {
                view.frame = NSRect(
                    x: Dims.rowsInset + Dims.rowInset,
                    y: y,
                    width: width - Dims.rowInset * 2,
                    height: ListHeading.height
                )
                y += ListHeading.height + Dims.rowGap
            }
            var joinsAbove = false
            for item in group.items {
                let frame = NSRect(x: Dims.rowsInset, y: y, width: width, height: Dims.rowHeight)
                rowViews[item.id]?.frame = frame
                let isSelected = selected.contains(item.id)
                if isSelected, joinsAbove, let last = highlights.last {
                    highlights[highlights.count - 1] = last.union(frame)
                } else if isSelected {
                    highlights.append(frame)
                }
                joinsAbove = isSelected
                y += Dims.rowHeight + Dims.rowGap
            }
        }
        rows.highlights = highlights
        return y
    }
}

/// The document of the rows, which takes the keys of the list and lights the selected rows.
private final class InboxRowsView: FlippedView {
    var onKey: ((NSEvent) -> Bool)?
    /// Whether a key presses Delete as Settings › Keymap has it.
    var pressesDelete: ((NSEvent) -> Bool)?
    /// Select All of the menu bar (⌘A).
    var onSelectAll: (() -> Void)?
    /// The runs of selected rows, each lit as one: rows selected one under another have no gap and no round corners
    /// between them.
    var highlights: [NSRect] = [] {
        didSet { if highlights != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceSelected.nsColor.setFill()
        let radius = DesignTokens.Radius.sm
        for run in highlights where run.intersects(dirtyRect) {
            NSBezierPath(roundedRect: run, xRadius: radius, yRadius: radius).fill()
        }
    }

    override func selectAll(_ sender: Any?) {
        onSelectAll?()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    // Delete is a key equivalent: the menu's Delete of the trees would take it before `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, pressesDelete?(event) == true else {
            return super.performKeyEquivalent(with: event)
        }
        return onKey?(event) == true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }
}

/// A row of the list: the dot, the title and the time; under them the word, the automation and the project.
final class InboxRowView: PressControl {
    /// Lit by the list behind it, with the selected rows next to it.
    var isSelected = false {
        didSet { if isSelected != oldValue { restyle() } }
    }
    /// A click, with ⌘ and ⇧ as they were held.
    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    /// A right click, or ⌃-click.
    var onMenu: ((NSEvent) -> Void)?
    /// Lit while its menu is open, so the menu shows which row it is for; the pointer alone lights nothing:
    /// a second fill next to the chosen row reads as a second choice.
    var isMenuOpen = false {
        didSet { needsDisplay = true }
    }
    /// A ⌃-click opened the menu: its release is no click.
    private var swallowsMouseUp = false
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    private let time = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let sub = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    /// The server the item comes from, after its title: the title gives way first, then the label.
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
    private var isFaint = false
    private var isNew = false
    private var look: InboxItemLook?
    private var origin = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        [dot, title, time, sub, machineLabel].forEach(addSubview)
        machineLabel.isHidden = true
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(
        _ item: InboxItem,
        look: InboxItemLook,
        isAsking: Bool,
        project: String,
        time shownTime: String,
        machine: MachineSummary? = nil
    ) {
        title.stringValue = item.title
        machineLabel.isHidden = machine == nil
        if let machine {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
        }
        isFaint = machine.map { !$0.health.isReachable } ?? false
        time.stringValue = shownTime
        isNew = !item.isSeen
        self.look = look
        origin = "\(item.automationName) · \(project)"
        dot.style = look.rowDot(isAsking: isAsking)
        dot.showsHalo = look.isLive
        dot.unseenRing = isNew ? look.dot : nil
        setAccessibilityLabel(item.title)
        setAccessibilityValue("\(look.word) · \(origin)")
        restyle()
    }

    private func restyle() {
        guard let look else { return }
        title.use(isNew ? DesignTokens.Text.bodyStrong : DesignTokens.Text.body)
        title.color = isFaint ? Theme.Color.textMuted : (isNew ? Theme.Color.textPrimary : Theme.Color.textBody)
        time.color = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        let rest = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        // A word that carries no state of its own reads as the rest of the line.
        let wordColor = look.color == Theme.Color.textMuted ? rest : look.color
        let font = DesignTokens.Text.small.nsFont
        let line = NSMutableAttributedString(
            string: look.word,
            attributes: [.font: font, .foregroundColor: wordColor.nsColor]
        )
        line.append(
            NSAttributedString(
                string: " · \(origin)",
                attributes: [.font: font, .foregroundColor: rest.nsColor]
            )
        )
        sub.attributedStringValue = line
        setAccessibilitySelected(isSelected)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        swallowsMouseUp = event.modifierFlags.contains(.control)
        if swallowsMouseUp { rightMouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if swallowsMouseUp {
            swallowsMouseUp = false
            return
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onSelect?(event.modifierFlags.intersection([.command, .shift]))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?([])
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let window else { return false }
        let point = convert(NSPoint(x: bounds.midX, y: bounds.maxY), to: nil)
        guard
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        else { return false }
        onMenu?(event)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isMenuOpen, !isSelected else { return }
        Theme.Color.surfaceSelectedInactive.nsColor.setFill()
        let radius = DesignTokens.Radius.sm
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func layout() {
        super.layout()
        typealias Dims = InboxMetrics
        let side = Metrics.dotLarge
        dot.frame = NSRect(x: Dims.rowInset, y: (bounds.height - side) / 2, width: side, height: side)
        let x = Dims.rowInset + side + DesignTokens.Space.s10
        let right = bounds.width - Dims.rowInset
        let timeWidth = time.fittingWidth
        place(time, x: right - timeWidth, top: Dims.rowTop, height: Dims.rowTitle, width: timeWidth)
        let titleRoom = max(0, right - timeWidth - DesignTokens.Space.s10 - x)
        let labelWidth = machineLabel.isHidden ? 0 : min(machineLabel.fittingWidth, titleRoom)
        let labelRoom = labelWidth == 0 ? 0 : labelWidth + DesignTokens.Space.s6
        let titleWidth = min(title.fittingWidth, max(0, titleRoom - labelRoom))
        place(title, x: x, top: Dims.rowTop, height: Dims.rowTitle, width: titleWidth)
        if !machineLabel.isHidden {
            let height = MachineLabelView.height
            machineLabel.frame = NSRect(
                x: x + titleWidth + DesignTokens.Space.s6,
                y: Dims.rowTop + (Dims.rowTitle - height) / 2,
                width: labelWidth,
                height: height
            )
        }
        place(
            sub,
            x: x,
            top: Dims.rowTop + Dims.rowTitle + DesignTokens.Space.s2,
            height: Dims.rowSub,
            width: right - x
        )
    }
}

/// The right-click menu of a row: in the Inbox `Continue in terminal` for an item with a session and `Archive`, in
/// Archive `Restore to Inbox`; then `Delete` with the trees' key (⌘⌫), which goes to the Trash with Undo.
enum InboxRowMenu {
    /// What its items do.
    struct Actions {
        var openTerminal: () -> Void
        var archive: () -> Void
        var restore: () -> Void
        var delete: () -> Void
    }

    /// Returns the items of the menu of `item`.
    ///
    /// - Parameters:
    ///   - item: The row's item.
    ///   - hasSession: Its session is open in the Inbox.
    ///   - actions: What the items do.
    ///   - keymap: Settings › Keymap, for the key of `Delete`.
    /// - Returns: The items, a divider before `Delete`.
    static func entries(
        for item: InboxItem,
        hasSession: Bool,
        actions: Actions,
        keymap: [String: String] = [:]
    ) -> [MenuEntry] {
        func row(_ title: String, _ icon: Icon, key: String? = nil, _ action: @escaping () -> Void) -> MenuEntry {
            var row = MenuItem(title, icon: icon, key: key, action: action)
            row.iconColor = Theme.Color.textMuted
            return .item(row)
        }
        var entries: [MenuEntry] = []
        if item.archivedAt != nil {
            entries.append(row("Restore to Inbox", .rollback, actions.restore))
        } else {
            if !InboxCardView.isWithoutSession(item) {
                let title = hasSession ? "Back to terminal" : "Continue in terminal"
                entries.append(row(title, .terminal, actions.openTerminal))
            }
            entries.append(row("Archive", .archive, actions.archive))
        }
        let delete = row("Delete", .trash, key: Keymap.keys(of: .delete, in: keymap), actions.delete)
        return entries + [.divider, delete]
    }

    /// Returns the items of the menu of several selected items: `Archive 3 items`, in Archive `Restore 3 items to
    /// Inbox`; then `Delete 3 items` with the trees' key.
    ///
    /// - Parameters:
    ///   - count: How many are selected.
    ///   - inArchive: They are in Archive.
    ///   - actions: What the items do; `openTerminal` is not offered.
    ///   - keymap: Settings › Keymap, for the key of `Delete`.
    /// - Returns: The items, a divider before `Delete`.
    static func entries(
        forSeveral count: Int,
        inArchive: Bool,
        actions: Actions,
        keymap: [String: String] = [:]
    ) -> [MenuEntry] {
        func row(_ title: String, _ icon: Icon, key: String? = nil, _ action: @escaping () -> Void) -> MenuEntry {
            var row = MenuItem(title, icon: icon, key: key, action: action)
            row.iconColor = Theme.Color.textMuted
            return .item(row)
        }
        let first =
            inArchive
            ? row("Restore \(count) items to Inbox", .rollback, actions.restore)
            : row("Archive \(count) items", .archive, actions.archive)
        let delete = row("Delete \(count) items", .trash, key: Keymap.keys(of: .delete, in: keymap), actions.delete)
        return [first, .divider, delete]
    }

    /// Returns the menu of `item`.
    static func menu(
        for item: InboxItem,
        hasSession: Bool,
        actions: Actions,
        keymap: [String: String]
    ) -> PopupMenu {
        PopupMenu(
            entries(for: item, hasSession: hasSession, actions: actions, keymap: keymap),
            width: InboxMetrics.rowMenuWidth
        )
    }
}
