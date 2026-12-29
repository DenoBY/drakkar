import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The filters row above the Sessions list: text ⌘F, branch, agent, machine, sdk sessions, Favourites,
/// Live only, and the count.
final class SessionFiltersBar: Panel, NSTextFieldDelegate {
    /// Keys typed in the text field that move in the list: ↑ ↓ and ↵.
    var onListKey: ((ListKey) -> Void)?

    enum ListKey {
        case up
        case down
        case open
        /// Esc on an empty field: back to the list.
        case leave
    }

    private let store: SessionsStore
    private let queryBox = Panel(
        fill: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        radius: DesignTokens.Radius.sm
    )
    private let queryIcon = IconView(
        .search,
        size: SessionListMetrics.queryIcon,
        color: Theme.Color.textMuted
    )
    private let query = PlainField(font: Typography.row, placeholder: "Filter by title or branch")
    private let clear = SessionButton(look: .icon, glyph: .close, glyphSize: SessionListMetrics.clearIcon)
    private let queryKey = TextLabel("⌘F", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = FilterChip(name: "Branch")
    private var branchMenu: PopupMenu?
    private let agent = FilterChip(name: "Agent")
    private var agentMenu: PopupMenu?
    /// Machine: the sessions of one machine; shown while they come from more than one.
    private let machine = FilterChip(name: "Machine")
    private var machineMenu: PopupMenu?
    private var machineChoices: [MachineFilterChoice] = []
    /// The machines the sessions live on, and the filter by one of them.
    var machines: MachineMarks?
    /// The last listing shown, whose branches and counts the Branch menu lists; `nil` before the first one.
    private var listing: SessionListing?
    private var currentBranch = ""
    private let sdk = FilterChip(name: "Sessions")
    private var sdkMenu: PopupMenu?
    private let favourites = FilterToggle("Favourites", mark: .star)
    private let liveOnly = FilterToggle("Live only")
    private let shown = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(store: SessionsStore) {
        self.store = store
        super.init(fill: Theme.Color.surfaceChrome, edges: [.bottom])
        query.delegate = self
        clear.iconColor = Theme.Color.textMuted
        clear.toolTip = "Clear text (Esc)"
        clear.onPress = { [weak self] in self?.setText("") }
        [queryIcon, query, clear, queryKey].forEach(queryBox.addSubview)
        branch.emptyValue = "All"
        branch.onClick = { [weak self] in self?.toggleBranchMenu() }
        branch.onClear = { [weak store] in store?.filter.branch = .all }
        agent.emptyValue = "All"
        agent.onClick = { [weak self] in self?.toggleAgentMenu() }
        agent.onClear = { [weak store] in store?.filter.agent = nil }
        machine.emptyValue = "All"
        machine.isHidden = true
        machine.onClick = { [weak self] in self?.toggleMachineMenu() }
        machine.onClear = { [weak self] in self?.machines?.setFilter(.sessions, to: nil) }
        sdk.emptyValue = SDKSessionsFilter.all.chipTitle
        sdk.onClick = { [weak self] in self?.toggleSDKMenu() }
        sdk.onClear = { [weak store] in store?.filter.sdk = .all }
        favourites.onFlip = { [weak store] in store?.filter.favouritesOnly.toggle() }
        liveOnly.onFlip = { [weak store] in store?.filter.liveOnly.toggle() }
        shown.alignment = .right
        [queryBox, branch, agent, machine, sdk, favourites, liveOnly, shown].forEach(addSubview)
    }

    /// Puts the cursor in the text filter (⌘F).
    func focusQuery() {
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    /// Shows the filters and counts of `listing`; before the first one, the filters alone.
    func show(_ listing: SessionListing?, mainName: String, hasBranches: Bool) {
        let filter = store.filter
        if query.stringValue != filter.text, query.currentEditor() == nil { query.stringValue = filter.text }
        let hasText = !filter.text.isEmpty
        clear.isHidden = !hasText
        queryBox.border = hasText ? Theme.Color.accent : Theme.Color.borderControl
        branch.isHidden = !hasBranches
        self.listing = listing
        currentBranch = mainName
        showBranch()
        showAgent()
        showSDK()
        favourites.show(isOn: filter.favouritesOnly, count: listing?.favourites)
        liveOnly.show(isOn: filter.liveOnly, count: listing?.live)
        shown.stringValue = listing.map { "\($0.rows.count) of \($0.searched)" } ?? ""
        needsLayout = true
    }

    /// Shows Machine with the machines of the sessions, and the count the machine filter leaves.
    func showMachines(_ choices: [MachineFilterChoice], shown count: Int, of searched: Int) {
        machineChoices = choices
        machine.isHidden = choices.isEmpty
        machine.show(value: machines?.filter(.sessions), isOpen: machineMenu != nil)
        shown.stringValue = "\(count) of \(searched)"
        needsLayout = true
    }

    private func toggleMachineMenu() {
        if let machineMenu {
            machineMenu.close()
            return
        }
        guard let window, let machines else { return }
        let menu = PopupMenu(
            MachineFilterMenu.entries(
                machineChoices,
                selected: machines.filter(.sessions),
                allTitle: "All machines"
            ) { [weak machines] name in machines?.setFilter(.sessions, to: name) },
            width: MachineMetrics.filterMenuWidth
        )
        machineMenu = menu
        let anchor = machine.convert(machine.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self, weak menu] in
            guard let self, self.machineMenu === menu else { return }
            self.machineMenu = nil
            self.machine.show(value: self.machines?.filter(.sessions), isOpen: false)
        }
        machine.show(value: machines.filter(.sessions), isOpen: true)
    }

    private func setText(_ text: String) {
        query.stringValue = text
        store.filter.text = text
    }

    // MARK: - Branch

    private func showBranch() {
        let value: String? =
            switch store.filter.branch {
            case .all: nil
            case .workspaces: Self.inWorkspaces
            case .branch(let name): name
            }
        branch.show(value: value, isOpen: branchMenu != nil)
        needsLayout = true
    }

    private static let inWorkspaces = "In workspaces"

    private func toggleBranchMenu() {
        if let branchMenu {
            branchMenu.close()
            return
        }
        guard let window else { return }
        let menu = PopupMenu(
            branchEntries(),
            width: SessionListMetrics.branchMenuWidth,
            searchPlaceholder: "Search branches"
        )
        branchMenu = menu
        let anchor = branch.convert(branch.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self, weak menu] in
            guard let self, self.branchMenu === menu else { return }
            self.branchMenu = nil
            self.showBranch()
        }
        showBranch()
    }

    /// All branches and In workspaces, the checkout's branch with a star, then the other branches
    /// of the sessions, newest first, each with its number of sessions; a branch that ran in a
    /// workspace has the workspaces icon.
    private func branchEntries() -> [MenuEntry] {
        let selected = store.filter.branch
        func choice(
            _ title: String,
            icon: Icon,
            iconColor: RGBA = Theme.Color.textMuted,
            count: Int,
            filter: SessionBranchFilter
        ) -> MenuEntry {
            var item = MenuItem(title, icon: icon) { [weak store] in store?.filter.branch = filter }
            item.iconColor = iconColor
            item.note = "\(count)"
            item.tick = selected == filter
            item.noteColor = selected == filter ? Theme.Color.textBody : Theme.Color.textMuted
            return .item(item)
        }
        let branches = listing?.branches ?? []
        let inWorkspace = Set(branches.filter(\.inWorkspace).map(\.name))
        var counts = Dictionary(branches.map { ($0.name, $0.sessions) }, uniquingKeysWith: { first, _ in first })
        var names = branches.map(\.name).filter { $0 != currentBranch }
        // A branch picked before its sessions were hidden, by Without sdk, stays to be picked off.
        if case .branch(let name) = selected, counts[name] == nil, name != currentBranch {
            names.insert(name, at: 0)
            counts[name] = 0
        }
        var entries = [
            choice(
                "All branches",
                icon: .branch,
                count: listing?.searched ?? 0,
                filter: .all
            ),
            choice(
                Self.inWorkspaces,
                icon: .workspaces,
                count: listing?.inWorkspaces ?? 0,
                filter: .workspaces
            ),
            .divider,
        ]
        func branchEntry(_ name: String, isCurrent: Bool) -> MenuEntry {
            let ranInWorkspace = inWorkspace.contains(name)
            let icon: Icon = isCurrent ? .star : (ranInWorkspace ? .workspaces : .branch)
            return choice(
                name,
                icon: icon,
                iconColor: isCurrent ? Theme.Color.statusWaiting : Theme.Color.textMuted,
                count: counts[name] ?? 0,
                filter: .branch(name)
            )
        }
        entries.append(branchEntry(currentBranch, isCurrent: true))
        entries += names.map { branchEntry($0, isCurrent: false) }
        return entries
    }

    // MARK: - Agent

    private func showAgent() {
        let picked = store.filter.agent
        agent.isHidden = picked == nil && (listing?.agents.count ?? 0) < 2
        agent.show(value: picked?.menuTitle, isOpen: agentMenu != nil)
        needsLayout = true
    }

    private func toggleAgentMenu() {
        if let agentMenu {
            agentMenu.close()
            return
        }
        guard let window else { return }
        let menu = PopupMenu(agentEntries(), width: SessionListMetrics.agentMenuWidth)
        agentMenu = menu
        let anchor = agent.convert(agent.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self, weak menu] in
            guard let self, self.agentMenu === menu else { return }
            self.agentMenu = nil
            self.showAgent()
        }
        showAgent()
    }

    private func agentEntries() -> [MenuEntry] {
        let picked = store.filter.agent
        var all = MenuItem("All agents") { [weak store] in store?.filter.agent = nil }
        all.note = "\(listing?.searched ?? 0)"
        all.tick = picked == nil
        let agents = (listing?.agents ?? []).map { choice in
            var item = MenuItem(choice.agent.menuTitle, glyph: choice.agent.mark) { [weak store] in
                store?.filter.agent = choice.agent
            }
            item.iconColor = choice.agent.markColor
            item.note = "\(choice.sessions)"
            item.tick = picked == choice.agent
            return MenuEntry.item(item)
        }
        return [.item(all), .divider] + agents
    }

    // MARK: - Sessions

    private func showSDK() {
        let picked = store.filter.sdk
        sdk.isHidden = picked == .all && (listing?.sdk ?? 0) == 0
        sdk.show(value: picked == .all ? nil : picked.chipTitle, isOpen: sdkMenu != nil)
        needsLayout = true
    }

    private func toggleSDKMenu() {
        if let sdkMenu {
            sdkMenu.close()
            return
        }
        guard let window else { return }
        let menu = PopupMenu(sdkEntries(), width: SessionListMetrics.sdkMenuWidth)
        sdkMenu = menu
        let anchor = sdk.convert(sdk.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self, weak menu] in
            guard let self, self.sdkMenu === menu else { return }
            self.sdkMenu = nil
            self.showSDK()
        }
        showSDK()
    }

    private func sdkEntries() -> [MenuEntry] {
        func choice(_ title: String, _ filter: SDKSessionsFilter, count: Int, hint: String? = nil) -> MenuEntry {
            var item = MenuItem(title) { [weak store] in store?.filter.sdk = filter }
            item.note = "\(count)"
            item.tick = store.filter.sdk == filter
            item.hint = hint
            return .item(item)
        }
        let sdk = listing?.sdk ?? 0
        let others = listing?.withoutSDK ?? 0
        return [
            choice("All sessions", .all, count: others + sdk),
            .divider,
            choice(SDKSessionsFilter.without.chipTitle, .without, count: others),
            choice(
                SDKSessionsFilter.only.chipTitle,
                .only,
                count: sdk,
                hint: "Sessions that tools started through the SDK, such as commit messages and titles"
            ),
        ]
    }

    // MARK: - Text field

    func controlTextDidChange(_ notification: Notification) {
        store.filter.text = query.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            onListKey?(.up)
        case #selector(NSResponder.moveDown(_:)):
            onListKey?(.down)
        case #selector(NSResponder.insertNewline(_:)):
            onListKey?(.open)
        case #selector(NSResponder.cancelOperation(_:)):
            if query.stringValue.isEmpty { onListKey?(.leave) } else { setText("") }
        default:
            return false
        }
        return true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        typealias Dims = SessionListMetrics
        // The band above the bottom divider: its middle is the tab strip's line.
        let height = bounds.height - SessionLine.width
        var x = Dims.filtersPadding
        queryBox.frame = NSRect(
            x: x,
            y: (height - Dims.queryHeight) / 2,
            width: min(Dims.queryWidth, bounds.width - x * 2),
            height: Dims.queryHeight
        )
        layoutQuery()
        x = queryBox.frame.maxX + Dims.filtersGap
        var controls: [NSView] = branch.isHidden ? [] : [branch]
        if !agent.isHidden { controls.append(agent) }
        if !machine.isHidden { controls.append(machine) }
        if !sdk.isHidden { controls.append(sdk) }
        controls += [favourites, liveOnly]
        for control in controls {
            let size = control.fittingSize
            control.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Dims.filtersGap
        }
        let width = shown.fittingWidth
        place(shown, x: bounds.width - Dims.filtersPadding - width, height: height, width: width)
    }

    private func layoutQuery() {
        typealias Dims = SessionListMetrics
        let box = queryBox.bounds
        let gap = Dims.filtersGap
        var x = Dims.queryPadding
        queryIcon.frame = NSRect(
            x: x,
            y: (box.height - Dims.queryIcon) / 2,
            width: Dims.queryIcon,
            height: Dims.queryIcon
        )
        x += Dims.queryIcon + gap
        let keyWidth = queryKey.fittingWidth
        let keyX = box.width - Dims.queryPadding - keyWidth
        queryBox.place(queryKey, x: keyX, height: box.height, width: keyWidth)
        var fieldEnd = keyX - gap
        if !clear.isHidden {
            clear.frame = NSRect(
                x: fieldEnd - Dims.clearSize,
                y: (box.height - Dims.clearSize) / 2,
                width: Dims.clearSize,
                height: Dims.clearSize
            )
            fieldEnd = clear.frame.minX - gap
        }
        let fieldHeight = query.fittingSize.height
        query.frame = NSRect(x: x, y: (box.height - fieldHeight) / 2, width: max(0, fieldEnd - x), height: fieldHeight)
    }

    override func mouseDown(with event: NSEvent) {
        if queryBox.frame.contains(convert(event.locationInWindow, from: nil)) { focusQuery() }
    }
}

/// A toggle button with a checkbox or a star and a count: `☐ Live only 3`, `☆ Favourites 3`; no count before the
/// list is read.
private final class FilterToggle: Panel {
    /// What shows the toggle is on: a ticked box, or a star filled in accent text.
    enum Mark {
        case checkbox
        case star

        var side: CGFloat {
            switch self {
            case .checkbox: Metrics.checkboxSize
            case .star: SessionListMetrics.toggleStar
            }
        }
    }

    var onFlip: (() -> Void)?
    private let title: String
    private let mark: Mark
    private var isOn = false
    private var count: Int?

    init(_ title: String, mark: Mark = .checkbox) {
        self.title = title
        self.mark = mark
        super.init(border: Theme.Color.borderControl, radius: DesignTokens.Radius.sm)
    }

    func show(isOn: Bool, count: Int?) {
        guard isOn != self.isOn || count != self.count else { return }
        self.isOn = isOn
        self.count = count
        fill = isOn ? Theme.Color.surfacePressed : nil
        superview?.needsLayout = true
    }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [
            .font: DesignTokens.Text.small.nsFont,
            .foregroundColor: (isOn ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor,
        ]
    }

    private var countAttributes: [NSAttributedString.Key: Any] {
        [
            .font: DesignTokens.Text.monoSmall.nsFont,
            .foregroundColor: (isOn ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
        ]
    }

    override var fittingSize: NSSize {
        typealias Dims = SessionListMetrics
        let titleWidth = ceil((title as NSString).size(withAttributes: titleAttributes).width)
        let countWidth = count.map {
            Dims.toggleGap + ceil(("\($0)" as NSString).size(withAttributes: countAttributes).width)
        }
        let width = Dims.togglePadding * 2 + mark.side + Dims.toggleGap + titleWidth + (countWidth ?? 0)
        return NSSize(width: width, height: Dims.toggleHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        typealias Dims = SessionListMetrics
        let side = mark.side
        let box = NSRect(x: Dims.togglePadding, y: (bounds.height - side) / 2, width: side, height: side)
        switch mark {
        case .checkbox: Checkbox.drawBox(in: box, state: isOn ? .all : .none)
        case .star: FavouriteStar.draw(in: box, isFavourite: isOn)
        }
        var x = box.maxX + Dims.toggleGap
        let titleSize = (title as NSString).size(withAttributes: titleAttributes)
        (title as NSString).draw(
            at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2),
            withAttributes: titleAttributes
        )
        guard let count else { return }
        x += ceil(titleSize.width) + Dims.toggleGap
        let countText = "\(count)" as NSString
        let countSize = countText.size(withAttributes: countAttributes)
        countText.draw(at: NSPoint(x: x, y: (bounds.height - countSize.height) / 2), withAttributes: countAttributes)
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseDown(with event: NSEvent) {
        onFlip?()
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func accessibilityLabel() -> String? { title }

    override func accessibilityValue() -> Any? { isOn }
}

extension SDKSessionsFilter {
    fileprivate var chipTitle: String {
        switch self {
        case .all: "All"
        case .without: "Without sdk"
        case .only: "Only sdk"
        }
    }
}
