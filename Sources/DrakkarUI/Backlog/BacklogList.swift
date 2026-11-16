import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The list screen of the Backlog: the bar with Filter, the filter chips and New task, the tasks by status, and
/// the card of the selected task beside them, its left edge dragged from 300 to 640.
final class BacklogListScreen: Panel, NSTextFieldDelegate {
    private let controller: BacklogController
    private let toolbar = Panel(fill: Theme.Color.surfaceChrome, edges: [.bottom])
    private let queryBox = Panel(
        fill: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        radius: DesignTokens.Radius.sm
    )
    private let queryIcon = IconView(.search, size: BacklogMetrics.filterIcon, color: Theme.Color.textMuted)
    private let query = PlainField(font: Typography.row, placeholder: "Filter by title or #number")
    private let queryKey = TextLabel("⌘F", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let filters: BacklogFilterChips
    private let shown = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let newTask = ChromeButton("New task", icon: .plus, style: .outline)
    private let scroll = ChromeScrollView()
    private let rows: BacklogRows
    private let empty: BacklogEmptyView
    /// The card of the selected task.
    let taskView: BacklogCard
    private let cardEdge = DividerHandle(.horizontal)
    private var dragStartWidth: CGFloat = 0
    /// The width the edge is dragged to, before it is kept with the project.
    private var draggedWidth: CGFloat?
    private var loop: ObservationLoop?

    init(controller: BacklogController) {
        self.controller = controller
        rows = BacklogRows(controller: controller)
        empty = BacklogEmptyView(controller: controller)
        taskView = BacklogCard(controller: controller)
        filters = BacklogFilterChips(controller: controller)
        super.init(fill: Theme.Color.surfaceTerminal)
        query.delegate = self
        query.setAccessibilityLabel("Filter by title or #number")
        [queryIcon, query, queryKey].forEach(queryBox.addSubview)
        newTask.onPress = { [weak self] in self?.showAddDialog() }
        // A narrow bar leaves New task its icon alone.
        newTask.setAccessibilityLabel("New task")
        shown.alignment = .right
        ([queryBox] + filters.all + [shown, newTask]).forEach(toolbar.addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = rows
        rows.onResize = { [weak self] in self?.needsLayout = true }
        rows.onTakesKeys = { [weak self] in self?.taskView.clearTextSelection() }
        [toolbar, scroll, empty, taskView, cardEdge].forEach(addSubview)
        cardEdge.onBegin = { [weak self] in
            guard let self else { return }
            dragStartWidth = taskView.frame.width
        }
        cardEdge.onDrag = { [weak self] offset in
            guard let self else { return }
            draggedWidth = dragStartWidth - offset
            needsLayout = true
        }
        cardEdge.onEnd = { [weak self] in
            guard let self, let width = draggedWidth else { return }
            draggedWidth = nil
            controller.project?.resizeBacklogCard(to: Double(Self.cardWidth(width, total: bounds.width)))
        }
        cardEdge.onReset = { [weak self] in
            self?.draggedWidth = nil
            self?.controller.project?.resizeBacklogCard(to: nil)
        }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// The card's width within 300–640, leaving the list its narrowest.
    static func cardWidth(_ wanted: CGFloat?, total: CGFloat) -> CGFloat {
        let range = BacklogMetrics.cardWidthRange
        let width = min(max(wanted ?? BacklogMetrics.cardWidth, range.lowerBound), range.upperBound)
        return max(range.lowerBound, min(width, total - BacklogMetrics.listMinWidth))
    }

    private func render() {
        let screen = controller.screen
        let tasks = controller.tasks
        if query.stringValue != screen.query, query.currentEditor() == nil { query.stringValue = screen.query }
        queryBox.border = screen.query.isEmpty ? Theme.Color.borderControl : Theme.Color.accent
        let visible = screen.visible(tasks)
        shown.stringValue = screen.isFiltered ? "\(visible.count) of \(tasks.count)" : ""
        filters.show()
        newTask.toolTip = Keymap.tip("New task", command: "addToBacklog", in: controller.keymap)
        // Until the backlog is read the area stays empty, and after the loading delay says it is loading.
        let isReading = controller.isReading
        let state: BacklogEmptyView.State? =
            if isReading {
                controller.backlog?.isLoadingShown == true ? .loading : nil
            } else {
                tasks.isEmpty ? .noTasks : (visible.isEmpty ? .noMatch : nil)
            }
        empty.show(state)
        let wasHidden = scroll.isHidden
        scroll.isHidden = isReading || state != nil
        // A dialog closed over the empty list leaves the keyboard to the window; the list takes it with its rows.
        if wasHidden, !scroll.isHidden, window?.firstResponder === window, !isHiddenOrHasHiddenAncestor {
            focusList()
        }
        let selected = controller.task(screen.selected)
        taskView.isHidden = selected == nil
        cardEdge.isHidden = selected == nil
        _ = controller.project?.backlogCardWidth
        needsLayout = true
    }

    /// Gives the list the keyboard.
    func focusList() {
        if let editing = controller.screen.editing, controller.screen.selected == editing { return }
        window?.makeFirstResponder(rows)
    }

    /// Puts the cursor in Filter (⌘F).
    func focusQuery() {
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    private func showAddDialog() {
        guard let project = controller.project, let window else { return }
        BacklogAddDialog.show(for: project, in: window, screen: controller.screen)
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let width = bounds.width
        layoutToolbar(width: width)
        let barHeight = Dims.toolbarHeight
        let body = NSRect(x: 0, y: barHeight, width: width, height: max(0, bounds.height - barHeight))
        var listWidth = width
        if !taskView.isHidden {
            let wanted = draggedWidth ?? controller.project?.backlogCardWidth.map { CGFloat($0) }
            let cardWidth = Self.cardWidth(wanted, total: width)
            listWidth = width - cardWidth
            taskView.frame = NSRect(x: listWidth, y: body.minY, width: cardWidth, height: body.height)
            let thickness = Metrics.resizeHandleThickness
            cardEdge.frame = NSRect(
                x: listWidth - (thickness - 1) / 2,
                y: body.minY,
                width: thickness,
                height: body.height
            )
        }
        let listFrame = NSRect(x: 0, y: body.minY, width: listWidth, height: body.height)
        scroll.frame = listFrame
        empty.frame = listFrame
        let documentWidth = scroll.contentSize.width
        let documentHeight = max(rows.contentHeight(width: documentWidth), scroll.contentSize.height)
        if rows.frame.size != NSSize(width: documentWidth, height: documentHeight) {
            rows.setFrameSize(NSSize(width: documentWidth, height: documentHeight))
        }
    }

    /// The width of New task with its name.
    private lazy var newTaskWidth = ChromeButton("New task", icon: .plus, style: .outline).intrinsicContentSize.width

    /// Lays out the bar over the list, giving up room in a narrow one as ``BacklogToolbarFit`` says.
    private func layoutToolbar(width: CGFloat) {
        typealias Dims = BacklogMetrics
        let barHeight = Dims.toolbarHeight
        toolbar.frame = NSRect(x: 0, y: 0, width: width, height: barHeight)
        let chips = filters.shown
        let parts = BacklogToolbarFit.Parts(
            chips: chips.map { chip in
                BacklogToolbarFit.Chip(
                    named: chip.fittingWidth(showingName: true),
                    nameless: chip.fittingWidth(showingName: false),
                    narrowest: chip.fittingWidth(showingName: false, cuttingValue: true)
                )
            },
            count: shown.stringValue.isEmpty ? nil : shown.fittingWidth,
            newTask: newTaskWidth,
            plus: Dims.filterHeight
        )
        let fit = BacklogToolbarFit.fit(width: width, parts: parts)
        // The band above the bottom divider: its middle is the tab strip's line.
        let line = barHeight - SessionLine.width
        let controlY = (line - Dims.filterHeight) / 2
        queryBox.frame = NSRect(x: Dims.toolbarPadding, y: controlY, width: fit.fieldWidth, height: Dims.filterHeight)
        layoutQuery()
        var x = queryBox.frame.maxX + Dims.toolbarGap
        for (chip, chipWidth) in zip(chips, fit.chipWidths) {
            chip.showsName = fit.stage.showsChipNames
            let height = chip.fittingSize.height
            chip.frame = NSRect(x: x, y: (line - height) / 2, width: chipWidth, height: height)
            x += chipWidth + Dims.toolbarGap
        }
        // Only on a change: a new title re-lays the button out, and this runs on every layout pass.
        let title = fit.stage.showsPlus ? "" : "New task"
        if newTask.title != title { newTask.title = title }
        let buttonWidth = fit.stage.showsPlus ? parts.plus : newTaskWidth
        newTask.frame = NSRect(
            x: width - Dims.toolbarPadding - buttonWidth,
            y: controlY,
            width: buttonWidth,
            height: Dims.filterHeight
        )
        let shownWidth = shown.fittingWidth
        toolbar.place(shown, x: newTask.frame.minX - Dims.toolbarGap - shownWidth, height: line, width: shownWidth)
    }

    /// Lays out the search icon, the text and ⌘F inside Filter.
    private func layoutQuery() {
        typealias Dims = BacklogMetrics
        let iconSize = Dims.filterIcon
        queryIcon.frame = NSRect(
            x: Dims.filterInset,
            y: (Dims.filterHeight - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        let keyWidth = queryKey.fittingWidth
        queryBox.place(queryKey, x: queryBox.bounds.width - Dims.filterInset - keyWidth, height: Dims.filterHeight)
        let fieldX = Dims.filterInset + iconSize + Dims.filterInset
        queryBox.place(
            query,
            x: fieldX,
            height: Dims.filterHeight,
            width: max(0, queryBox.bounds.width - fieldX - keyWidth - Dims.filterInset * 2)
        )
    }

    // MARK: - Filter

    func controlTextDidChange(_ notification: Notification) {
        controller.screen.query = query.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            rows.moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            rows.moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            if !controller.screen.isSeveral, let number = controller.screen.selected { controller.open(number) }
        case #selector(NSResponder.cancelOperation(_:)):
            if query.stringValue.isEmpty {
                focusList()
            } else {
                query.stringValue = ""
                controller.screen.query = ""
            }
        default:
            return false
        }
        return true
    }
}

/// The groups and rows of the Backlog's list, and its keys: ↑↓ select, ⇧↑↓ extend, ↵ open, ⌘C copy, ⌘A select all,
/// ⌘⌫ delete; Esc leaves one task of several, else clears the filters.
private final class BacklogRows: NSView {
    var onResize: (() -> Void)?
    /// Runs as the list takes the keyboard.
    var onTakesKeys: (() -> Void)?
    private let controller: BacklogController
    private var headings: [BacklogStatus: GroupHeading] = [:]
    private var rowViews: [Int: BacklogRowView] = [:]
    private var groups: [BacklogGroup] = []
    private var loop: ObservationLoop?
    private var revealsSelection = false
    private var hasKeys = false {
        didSet { showKeys() }
    }
    /// While its menu is open the menu has the keys, and the rows it acts on stay lit.
    private var isMenuOpen = false {
        didSet { showKeys() }
    }

    init(controller: BacklogController) {
        self.controller = controller
        super.init(frame: .zero)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            hasKeys = true
            onTakesKeys?()
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { hasKeys = false }
        return resigned
    }

    private func showKeys() {
        for row in rowViews.values { row.hasKeys = hasKeys || isMenuOpen }
    }

    private var lastSelected: Int?

    private func render() {
        let screen = controller.screen
        groups = screen.groups(controller.tasks)
        let shown = Set(groups.filter { !$0.isFolded }.flatMap(\.tasks).map(\.number))
        let selection = screen.selection
        for (number, row) in rowViews where !shown.contains(number) {
            row.removeFromSuperview()
            rowViews[number] = nil
        }
        let groupStatuses = Set(groups.map(\.status))
        let root = controller.backlog?.root ?? ""
        for (status, heading) in headings where !groupStatuses.contains(status) {
            heading.removeFromSuperview()
            headings[status] = nil
        }
        for group in groups {
            let heading = headings[group.status] ?? makeHeading(group.status)
            heading.show(name: group.status.name.uppercased(), count: group.tasks.count, isFolded: group.isFolded)
            guard !group.isFolded else { continue }
            for (index, task) in group.tasks.enumerated() {
                let row = rowViews[task.number] ?? makeRow(task.number)
                let isSelected = selection.contains(task.number)
                let above = index > 0 && selection.contains(group.tasks[index - 1].number)
                let below = index + 1 < group.tasks.count && selection.contains(group.tasks[index + 1].number)
                row.show(
                    task,
                    look: look(of: task),
                    isSelected: isSelected,
                    joinsAbove: isSelected && above,
                    joinsBelow: isSelected && below,
                    machine: controller.machines?.machine(of: .backlogTask(task.number, root: root))
                )
            }
        }
        if screen.selected != lastSelected {
            lastSelected = screen.selected
            revealsSelection = true
        }
        onResize?()
        needsLayout = true
    }

    private func look(of task: BacklogTask) -> BacklogRowLook {
        let status = controller.agentStatus(of: task)
        let isMain: Bool
        if case .mainSession? = task.link { isMain = true } else { isMain = false }
        return BacklogRowLook(
            place: task.status == .todo ? nil : controller.placeName(of: task),
            status: task.status == .inProgress ? status : nil,
            unseen: task.status == .inProgress ? controller.unseenEvent(of: task) : nil,
            doneWord: task.status == .done ? (isMain ? "committed" : "merged") : nil,
            when: BacklogDates.when(task.doneAt ?? task.createdAt, now: Date(), calendar: .current)
        )
    }

    private func makeHeading(_ status: BacklogStatus) -> GroupHeading {
        let heading = GroupHeading()
        heading.onPick = { [weak controller] in controller?.screen.toggleFold(status) }
        headings[status] = heading
        addSubview(heading)
        return heading
    }

    private func makeRow(_ number: Int) -> BacklogRowView {
        let row = BacklogRowView()
        row.hasKeys = hasKeys || isMenuOpen
        row.onSelect = { [weak self] modifiers in
            guard let self else { return }
            if modifiers.contains(.command) {
                controller.screen.toggle(number, in: controller.tasks)
            } else if modifiers.contains(.shift) {
                controller.screen.extend(to: number, in: controller.tasks)
            } else {
                controller.select(number)
            }
            window?.makeFirstResponder(self)
        }
        row.onOpen = { [weak controller] in controller?.open(number) }
        row.onMenu = { [weak self] event in self?.showMenu(for: number, at: event) }
        rowViews[number] = row
        addSubview(row)
        return row
    }

    private func showMenu(for number: Int, at event: NSEvent) {
        guard let window, controller.task(number) != nil else { return }
        // Inside the selection the menu acts on all of it; outside, on that row alone.
        if !controller.screen.selection.contains(number) { controller.select(number) }
        window.makeFirstResponder(self)
        let row = rowViews[number]
        row?.isMenuOpen = true
        isMenuOpen = true
        BacklogMenus.rowMenu(for: controller.selectedTasks, controller: controller, window: window)
            .show(in: window, anchor: nil, placement: .at(event.locationInWindow)) { [weak self] in
                row?.isMenuOpen = false
                self?.isMenuOpen = false
            }
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        typealias Dims = BacklogMetrics
        var y = Dims.listTop
        for (index, group) in groups.enumerated() {
            if index > 0 { y += Dims.headingGap }
            y += Dims.headingHeight
            if !group.isFolded { y += Dims.rowHeight * CGFloat(group.tasks.count) }
        }
        return y + Dims.listBottom
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let width = max(0, bounds.width - Dims.listSide * 2)
        var y = Dims.listTop
        for (index, group) in groups.enumerated() {
            if index > 0 { y += Dims.headingGap }
            headings[group.status]?.frame = NSRect(x: Dims.listSide, y: y, width: width, height: Dims.headingHeight)
            y += Dims.headingHeight
            guard !group.isFolded else { continue }
            for task in group.tasks {
                rowViews[task.number]?.frame = NSRect(x: Dims.listSide, y: y, width: width, height: Dims.rowHeight)
                y += Dims.rowHeight
            }
        }
        if revealsSelection, let number = controller.screen.selected, let row = rowViews[number] {
            revealsSelection = false
            scrollToVisible(row.frame.insetBy(dx: 0, dy: -Dims.headingHeight))
        }
    }

    // MARK: - Keys

    /// Moves to the next row, leaving one task; past either end several become the one at that end.
    func moveSelection(by offset: Int) {
        let screen = controller.screen
        guard let next = screen.task(after: offset, in: controller.tasks) else {
            if screen.isSeveral { screen.collapse() }
            return
        }
        controller.select(next)
    }

    private func arrow(_ offset: Int, flags: NSEvent.ModifierFlags) {
        if flags == .shift {
            controller.screen.extendSelection(by: offset, in: controller.tasks)
        } else {
            moveSelection(by: offset)
        }
    }

    private func escape() {
        if controller.screen.isSeveral {
            controller.screen.collapse()
        } else {
            controller.screen.clearFilters()
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case BacklogKey.down:
            arrow(1, flags: flags)
        case BacklogKey.up:
            arrow(-1, flags: flags)
        case BacklogKey.enter, BacklogKey.keypadEnter:
            guard flags.isEmpty else { return super.keyDown(with: event) }
            if !controller.screen.isSeveral, let number = controller.screen.selected { controller.open(number) }
        case BacklogKey.escape:
            escape()
        case _ where pressesDelete(event):
            deleteSelected()
        default:
            super.keyDown(with: event)
        }
    }

    // Delete is a key equivalent: the menu's Delete of the trees would take it before `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, pressesDelete(event) else {
            return super.performKeyEquivalent(with: event)
        }
        deleteSelected()
        return true
    }

    /// Whether `event` presses Delete of the trees, ⌘⌫ or what Settings › Keymap gives it.
    private func pressesDelete(_ event: NSEvent) -> Bool {
        Keymap.treeCommand(pressedBy: event, in: controller.project?.app?.settings.keymap ?? [:]) == .delete
    }

    private func deleteSelected() {
        controller.delete(controller.selectedTasks.map(\.number), in: window)
    }

    // The task stays selected, its card beside the list.
    override func cancelOperation(_ sender: Any?) {
        escape()
    }

    // Copy and Select All of the menu bar reach the list when it has the keys.
    @objc func copy(_ sender: Any?) {
        controller.copySelected(in: window)
    }

    override func selectAll(_ sender: Any?) {
        controller.screen.selectAll(in: controller.tasks)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }
}

/// What a row shows besides its task: where the task is worked on and the agent's status there.
struct BacklogRowLook {
    /// The workspace, or `main`; `nil` for a task in Todo.
    var place: String?
    /// The agent's status, for a task in progress.
    var status: AgentStatus?
    var unseen: AgentStatus?
    /// `merged` or `committed`, for a done task.
    var doneWord: String?
    var when: String
}

/// The heading of a status group: chevron, `TODO`, count; a click folds it.
private final class GroupHeading: NSView {
    var onPick: (() -> Void)?
    private let chevron = IconView(.chevronDown, size: BacklogMetrics.chevron, color: Theme.Color.textMuted)
    private let name = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        [chevron, name, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(name text: String, count value: Int, isFolded: Bool) {
        name.stringValue = text
        count.stringValue = "\(value)"
        chevron.icon = isFolded ? .chevronRight : .chevronDown
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let size = Dims.chevron
        chevron.frame = NSRect(x: Dims.rowPadding, y: (bounds.height - size) / 2, width: size, height: size)
        var x = Dims.rowPadding + size + DesignTokens.Space.s6
        name.frame = centered(name, x: x)
        x += name.fittingWidth + DesignTokens.Space.s6 - 4
        count.frame = centered(count, x: x)
    }

    private func centered(_ label: TextLabel, x: CGFloat) -> NSRect {
        let size = label.fittingSize
        return NSRect(x: x, y: (bounds.height - size.height) / 2, width: label.fittingWidth, height: size.height)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        onPick?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .disclosureTriangle }
    override func accessibilityLabel() -> String? { name.stringValue }

    override func accessibilityPerformPress() -> Bool {
        onPick?()
        return true
    }
}

/// One task of the list: `#31`, its label, its projects, its title, its workspace with the agent's dot, its time.
final class BacklogRowView: NSView {
    /// Runs on a click with the modifiers held: ⌘ and ⇧ add to the selection.
    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    var onOpen: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    var isMenuOpen = false {
        didSet { needsDisplay = true }
    }
    /// True while the list has the keys: its selected rows are lit, else dimmed.
    var hasKeys = true {
        didSet { if hasKeys != oldValue { needsDisplay = true } }
    }
    private var isSelected = false
    private var joinsAbove = false
    private var joinsBelow = false
    private let number = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let label = BacklogChip()
    private var projectChips: [BacklogChip] = []
    private let more = BacklogChip()
    private let title = TextLabel("", font: BacklogType.rowTitle, color: Theme.Color.textPrimary)
    private let branchMark = TextLabel("⎇", font: BacklogType.workspace, color: Theme.Color.statusRemote)
    private let placeLabel = TextLabel("", font: BacklogType.workspace, color: Theme.Color.textBody)
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let word = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let time = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    /// The server of the task's workspace or agent, after its title.
    private let machineLabel = MachineLabelView(name: "", tone: .normal)
    private var task: BacklogTask?
    private var look: BacklogRowLook?

    override init(frame: NSRect) {
        super.init(frame: frame)
        time.alignment = .right
        title.lineBreakMode = .byTruncatingTail
        placeLabel.lineBreakMode = .byTruncatingTail
        [number, label, more, title, machineLabel, branchMark, placeLabel, dot, word, time].forEach(addSubview)
        machineLabel.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Shows `task`; a row that joins the selected one above or below has no round corners there.
    func show(
        _ task: BacklogTask,
        look: BacklogRowLook,
        isSelected: Bool,
        joinsAbove: Bool = false,
        joinsBelow: Bool = false,
        machine: MachineSummary? = nil
    ) {
        self.task = task
        machineLabel.isHidden = machine == nil
        if let machine {
            machineLabel.name = machine.name
            machineLabel.tone = machine.health.tone
        }
        self.look = look
        self.isSelected = isSelected
        self.joinsAbove = joinsAbove
        self.joinsBelow = joinsBelow
        let quiet = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        number.stringValue = "#\(task.number)"
        number.color = quiet
        label.isHidden = task.label == nil
        if let value = task.label { label.show(value.rawValue, color: value.color) }
        if projectChips.map(\.text) != task.projects {
            projectChips.forEach { $0.removeFromSuperview() }
            projectChips = task.projects.map { BacklogChip($0) }
            projectChips.forEach(addSubview)
        }
        projectChips.forEach { $0.show($0.text, color: quiet) }
        more.toolTip = task.projects.joined(separator: ", ")
        if title.stringValue != task.title { title.stringValue = task.title }
        title.color = task.status == .done ? quiet : Theme.Color.textPrimary
        let isDone = task.status == .done
        branchMark.isHidden = look.place == nil
        placeLabel.isHidden = look.place == nil
        placeLabel.stringValue = look.place ?? ""
        branchMark.color = isDone ? Theme.Color.textMuted : Theme.Color.statusRemote
        placeLabel.color = isDone ? Theme.Color.textMuted : Theme.Color.textBody
        dot.isHidden = look.status == nil
        if let status = look.status {
            dot.style = status.dotStyle
            dot.showsHalo = status == .working
            dot.unseenRing = look.unseen?.dotStyle
            word.stringValue = status.shownWord(status.word)
            word.color = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textBody
            dot.toolTip = word.stringValue.isEmpty ? status.word : nil
        } else {
            dot.toolTip = nil
            word.stringValue = look.doneWord ?? ""
            word.color = Theme.Color.textMuted
        }
        word.isHidden = word.stringValue.isEmpty
        time.stringValue = look.when
        time.color = quiet
        needsDisplay = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected || isMenuOpen else { return }
        (hasKeys ? Theme.Color.surfaceSelected : Theme.Color.surfaceSelectedInactive).nsColor.setFill()
        let radius = DesignTokens.Radius.sm
        // The shape reaches past a joined edge, whose round corners the clip then cuts off.
        var shape = bounds
        if joinsAbove {
            shape.origin.y -= radius
            shape.size.height += radius
        }
        if joinsBelow { shape.size.height += radius }
        NSBezierPath.clip(bounds)
        NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius).fill()
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let height = bounds.height
        let inner = bounds.width - Dims.rowPadding * 2
        var x = Dims.rowPadding
        put(number, x: x, width: Dims.numberColumn)
        x += Dims.numberColumn + Dims.columnGap
        let chipSize = label.fittingSize
        label.frame = NSRect(x: x, y: (height - chipSize.height) / 2, width: chipSize.width, height: chipSize.height)
        x += Dims.labelColumn + Dims.columnGap
        // In a narrow list the columns right of the title give way to its minimum instead of drawing over it:
        // the workspace narrows to nothing, then the time and, past that, the workspace and status drop.
        let span = inner - (x - Dims.rowPadding)
        let rightCell = Dims.statusColumn + Dims.columnGap * 2
        let timeCell = Dims.timeColumn + Dims.columnGap
        let showsRight =
            !(placeLabel.isHidden && word.isHidden && dot.isHidden) && span - rightCell >= Dims.titleMinWidth
        let titleSpan = span - (showsRight ? rightCell : 0)
        let showsTime = titleSpan - timeCell >= Dims.titleMinWidth
        let rest = max(0, titleSpan - (showsTime ? timeCell : 0))
        if showsTime {
            put(time, x: bounds.width - Dims.rowPadding - Dims.timeColumn, width: Dims.timeColumn)
        } else {
            time.frame = .zero
        }
        guard showsRight else {
            [branchMark, placeLabel, dot, word].forEach { $0.frame = .zero }
            layoutTitle(x: x, width: rest)
            return
        }
        let workspaceWidth = min(Dims.workspaceColumn, max(0, rest - Dims.titleMinWidth))
        layoutTitle(x: x, width: rest - workspaceWidth)
        x += rest - workspaceWidth + Dims.columnGap
        if !placeLabel.isHidden {
            let markWidth = branchMark.fittingWidth
            put(branchMark, x: x, width: markWidth)
            let placeX = x + markWidth + DesignTokens.Space.s6 - 4
            put(placeLabel, x: placeX, width: max(0, min(placeLabel.fittingWidth, workspaceWidth - (placeX - x))))
        }
        x += workspaceWidth + Dims.columnGap
        if !dot.isHidden {
            let size = Metrics.dotLarge
            dot.frame = NSRect(x: x, y: (height - size) / 2, width: size, height: size)
            put(word, x: x + size + DesignTokens.Space.s6, width: Dims.statusColumn - size - DesignTokens.Space.s6)
        } else {
            put(word, x: x, width: Dims.statusColumn)
        }
    }

    /// The projects, as many as leave the title its minimum, then `+N`; the title in the rest.
    private func layoutTitle(x start: CGFloat, width: CGFloat) {
        typealias Dims = BacklogMetrics
        let height = bounds.height
        let titleWant = min(title.fittingWidth, Dims.titleMinWidth)
        var room = width - titleWant - Dims.chipGap
        let widths = projectChips.map(\.fittingSize.width)
        var fit = projectChips.count
        func total(_ count: Int, withMore: Bool) -> CGFloat {
            let chips = widths.prefix(count).reduce(0, +) + Dims.chipGap * CGFloat(max(0, count - 1))
            guard withMore else { return chips }
            more.show(
                "+\(projectChips.count - count)",
                color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted
            )
            return chips + (count > 0 ? Dims.chipGap : 0) + more.fittingSize.width
        }
        if fit > 0, total(fit, withMore: false) > room {
            fit -= 1
            while fit > 0, total(fit, withMore: true) > room { fit -= 1 }
            _ = total(fit, withMore: true)
        }
        room = width
        var x = start
        for (index, chip) in projectChips.enumerated() {
            chip.isHidden = index >= fit
            guard index < fit else { continue }
            let size = chip.fittingSize
            chip.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Dims.chipGap
        }
        more.isHidden = fit == projectChips.count
        if !more.isHidden {
            let size = more.fittingSize
            more.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Dims.chipGap
        }
        if !projectChips.isEmpty { x += 2 }
        let titleRoom = max(0, start + room - x)
        guard !machineLabel.isHidden else {
            put(title, x: x, width: titleRoom)
            return
        }
        let labelWidth = min(machineLabel.fittingWidth, titleRoom)
        let titleWidth = min(title.fittingWidth, max(0, titleRoom - labelWidth - DesignTokens.Space.s6))
        put(title, x: x, width: titleWidth)
        let labelHeight = MachineLabelView.height
        machineLabel.frame = NSRect(
            x: x + titleWidth + DesignTokens.Space.s6,
            y: (height - labelHeight) / 2,
            width: labelWidth,
            height: labelHeight
        )
    }

    private func put(_ label: NSView, x: CGFloat, width: CGFloat) {
        let size = label.fittingSize
        label.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: width, height: size.height)
    }

    // MARK: - Mouse

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift])
        let point = convert(event.locationInWindow, from: nil)
        if modifiers.isEmpty, event.clickCount == 2 || (!more.isHidden && more.frame.contains(point)) {
            onOpen?()
        } else {
            onSelect?(modifiers)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityLabel() -> String? {
        guard let task else { return nil }
        return ["#\(task.number)", task.label?.rawValue, task.title, look?.place, look?.status?.word ?? look?.doneWord]
            .compactMap(\.self).joined(separator: ", ")
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?([])
        return true
    }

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
}

/// The list's place when there is nothing to list: an empty backlog with the ways to add a task, no task the
/// filters let through, or the backlog still being read; its block stands in the middle of the place.
private final class BacklogEmptyView: NSView {
    enum State {
        case noTasks, noMatch, loading
    }

    private let controller: BacklogController
    private let icon = IconView(.backlog, size: BacklogMetrics.emptyIcon, color: Theme.Color.textMuted)
    private let title = TextLabel("", style: DesignTokens.Text.heading, color: Theme.Color.textPrimary)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let button = ChromeButton("New task", style: .secondary)
    private var state: State?

    init(controller: BacklogController) {
        self.controller = controller
        super.init(frame: .zero)
        title.alignment = .center
        message.alignment = .center
        button.textColor = Theme.Color.textPrimary
        button.textFont = DesignTokens.Text.small.nsFont
        button.onPress = { [weak self] in self?.press() }
        [icon, title, message, button].forEach(addSubview)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(_ state: State?) {
        self.state = state
        isHidden = state == nil
        guard let state else { return }
        switch state {
        case .noTasks:
            icon.icon = .backlog
            title.stringValue = "Backlog is empty"
            let key = Keymap.keys(ofCommand: "addToBacklog", in: controller.keymap)
            message.attributedStringValue = Self.message(key: key)
            message.isHidden = false
            button.title = "New task"
            button.toolTip = Keymap.tip("New task", command: "addToBacklog", in: controller.keymap)
        case .noMatch:
            icon.icon = .search
            title.stringValue = "No tasks match"
            message.isHidden = true
            button.title = "Clear filters"
            button.toolTip = nil
        case .loading:
            icon.icon = .backlog
            title.stringValue = "Loading backlog…"
            message.isHidden = true
        }
        // Loading is no news: its line is quiet, and there is nothing to press.
        let isLoading = state == .loading
        title.font = (isLoading ? DesignTokens.Text.body : DesignTokens.Text.heading).nsFont
        title.color = isLoading ? Theme.Color.textMuted : Theme.Color.textPrimary
        button.isHidden = isLoading
        needsLayout = true
    }

    /// `Press ⇧⌘B in any mode to add a task, or ask the agent: “add this to the backlog”.`, the key in mono.
    private static func message(key: String?) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let text = NSMutableAttributedString()
        if let key {
            text.append(NSAttributedString(string: "Press ", attributes: muted))
            text.append(
                NSAttributedString(
                    string: key,
                    attributes: [
                        .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textBody.nsColor,
                    ]
                )
            )
            text.append(NSAttributedString(string: " in any mode to add a task, or ask the agent: ", attributes: muted))
        } else {
            text.append(NSAttributedString(string: "Add a task with New task, or ask the agent: ", attributes: muted))
        }
        text.append(NSAttributedString(string: "“add this to the backlog”.", attributes: muted))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    private func press() {
        switch state {
        case .noTasks:
            guard let project = controller.project, let window else { return }
            BacklogAddDialog.show(for: project, in: window, screen: controller.screen)
        case .noMatch:
            controller.screen.clearFilters()
        case .loading, nil:
            break
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = BacklogMetrics
        let size = Dims.emptyIcon
        let titleHeight = CGFloat((state == .loading ? DesignTokens.Text.body : DesignTokens.Text.heading).lineHeight)
        let messageWidth = min(Dims.emptyTextWidth, bounds.width - Dims.listSide * 2)
        let messageHeight = message.isHidden ? 0 : message.fittingHeight(width: messageWidth)
        let parts = [size, titleHeight, messageHeight, button.isHidden ? 0 : Dims.emptyButtonHeight].filter { $0 > 0 }
        let height = parts.reduce(0, +) + Dims.emptyGap * CGFloat(parts.count - 1)
        // In the middle of the place, any window height; a place too low for it keeps it clear of the top.
        var y = max(Dims.emptyMinTop, ((bounds.height - height) / 2).rounded())
        icon.frame = NSRect(x: (bounds.width - size) / 2, y: y, width: size, height: size)
        y += size + Dims.emptyGap
        title.frame = NSRect(x: 0, y: y, width: bounds.width, height: titleHeight)
        y += titleHeight + Dims.emptyGap
        if !message.isHidden {
            message.frame = NSRect(
                x: (bounds.width - messageWidth) / 2,
                y: y,
                width: messageWidth,
                height: messageHeight
            )
            y += messageHeight + Dims.emptyGap
        }
        let buttonWidth = button.intrinsicContentSize.width
        button.frame = NSRect(
            x: (bounds.width - buttonWidth) / 2,
            y: y,
            width: buttonWidth,
            height: Dims.emptyButtonHeight
        )
    }
}
