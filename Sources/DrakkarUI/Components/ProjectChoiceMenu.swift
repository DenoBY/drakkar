import AppKit
import DrakkarCore

/// Sizes of ``ProjectChoiceMenu``: rows of the app's menus, the search row of the branch menu.
private enum ProjectChoiceMetrics {
    /// Project rows in sight before the list scrolls: 280 tall.
    static let visibleRows: CGFloat = 10
    static let listMaxHeight = Metrics.menuRowHeight * visibleRows
    /// Divider: `height: 1px; margin: 5px 4px`.
    static let dividerMargin = Scale.length(5)
    static let dividerInset: CGFloat = DesignTokens.Space.s4
    /// Between the control that opens the menu and the menu.
    static let anchorGap = DesignTokens.Space.s4
}

/// A project in a ``ProjectChoiceMenu``, or its pinned row: No project.
package struct ProjectChoice: Equatable, Identifiable {
    /// The project's folder as the caller keeps it, or the pinned row's word.
    package var id: String
    package var name: String
    /// A ✓: bound to it, or the one chosen.
    package var isTicked: Bool
    /// False greys the row out, and neither a click nor ↵ takes it: a project a folder binds already.
    package var isEnabled: Bool
    /// Muted words on the right: `from folder`, `3 repositories`.
    package var note: String?
    /// The row's tooltip, such as how to drop a project a folder gives.
    package var hint: String?

    package init(
        id: String,
        name: String,
        isTicked: Bool = false,
        isEnabled: Bool = true,
        note: String? = nil,
        hint: String? = nil
    ) {
        self.id = id
        self.name = name
        self.isTicked = isTicked
        self.isEnabled = isEnabled
        self.note = note
        self.hint = hint
    }
}

/// How a ``ProjectChoiceMenu`` chooses.
package enum ProjectChoiceMode: Equatable {
    /// Several: a caps `header` over the projects, a pinned row, if any, under a divider at the bottom. A click or ↵
    /// ticks or unticks a row and the menu stays open; it opens with nothing lit.
    case multiple(header: String)
    /// One: the pinned row at the top under a divider. A click or ↵ picks a row and closes the menu; it opens with the
    /// chosen one lit.
    case single
}

/// The rows of a ``ProjectChoiceMenu`` for its filter, and the one lit for ↵: the menu without its views.
package struct ProjectChoiceList: Equatable {
    package let mode: ProjectChoiceMode
    package private(set) var projects: [ProjectChoice]
    /// No project, or `nil` for no such row: the filter leaves it, and it does not scroll.
    package private(set) var pinned: ProjectChoice?
    package private(set) var query = ""
    /// The id of the lit row, `nil` for none.
    package private(set) var lit: String?

    package init(mode: ProjectChoiceMode, projects: [ProjectChoice], pinned: ProjectChoice?) {
        self.mode = mode
        self.projects = projects
        self.pinned = pinned
        lit = restingLit
    }

    /// The projects whose names hold the query, case aside; all of them while it is empty.
    package var shown: [ProjectChoice] {
        guard !needle.isEmpty else { return projects }
        return projects.filter { Self.match(of: needle, in: $0.name) != nil }
    }

    /// Every row in order on screen, the pinned one first or last.
    package var rows: [ProjectChoice] {
        let pinned = pinned.map { [$0] } ?? []
        return switch mode {
        case .multiple: shown + pinned
        case .single: pinned + shown
        }
    }

    /// The row ↵ takes: the lit one, unless it is grey.
    package var chosen: ProjectChoice? {
        rows.first { $0.id == lit && $0.isEnabled }
    }

    /// The part of `name` that `query` finds, case aside; `nil` for none or an empty query.
    package static func match(of query: String, in name: String) -> Range<String.Index>? {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return nil }
        return name.range(of: needle, options: .caseInsensitive, locale: .current)
    }

    /// Filters by `query`: the first project it leaves is lit, for ↵ to take; emptied, it lights as on opening.
    package mutating func filter(_ query: String) {
        self.query = query
        lit = needle.isEmpty ? restingLit : shown.first { $0.isEnabled }?.id
    }

    /// Empties the filter, as Esc does; false when it is empty already, and Esc closes the menu.
    package mutating func clearFilter() -> Bool {
        guard !query.isEmpty else { return false }
        filter("")
        return true
    }

    /// Moves the light `offset` rows among those that can be taken, stopping at the ends; from none, down lights the
    /// first and up the last.
    package mutating func move(by offset: Int) {
        let ids = rows.filter(\.isEnabled).map(\.id)
        guard !ids.isEmpty else { return }
        guard let lit, let index = ids.firstIndex(of: lit) else {
            self.lit = offset > 0 ? ids.first : ids.last
            return
        }
        self.lit = ids[min(max(index + offset, 0), ids.count - 1)]
    }

    /// Lights the row `id`, as the pointer does.
    package mutating func light(_ id: String?) {
        lit = id
    }

    /// Takes the rows again, their ticks changed: the filter stays, and the light while its row is shown.
    package mutating func update(projects: [ProjectChoice], pinned: ProjectChoice?) {
        self.projects = projects
        self.pinned = pinned
        if let lit, !rows.contains(where: { $0.id == lit }) { self.lit = nil }
    }

    /// The query as matched, without spaces around it.
    private var needle: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    /// The row lit as the menu opens or its filter empties: none for several, the chosen one for one.
    private var restingLit: String? {
        guard mode == .single else { return nil }
        return rows.first { $0.isTicked && $0.isEnabled }?.id ?? pinned?.id
    }
}

/// A menu of the projects to choose from, with a filter on top: BOUND TO of Settings › Connections, Project of an
/// automation.
///
/// The field is the branch menu's (``MenuSearchRow``). Up to ten projects are in sight, the rest scroll; the field,
/// the header and the pinned row stay put. ↑↓ move the light, ↵ takes the lit row, Esc empties the filter and then
/// closes the menu, and so does a click outside.
package final class ProjectChoiceMenu: Surface, OverlayMenu {
    /// Where the menu hangs from the control that opens it.
    package enum Placement {
        case belowLeading, belowTrailing
    }

    /// The rows the menu shows: read as it opens, and again whenever what they read changes while it is open.
    package typealias Choices = () -> (projects: [ProjectChoice], pinned: ProjectChoice?)

    private var list: ProjectChoiceList
    private let read: Choices
    private let onPick: (ProjectChoice) -> Void
    private let menuWidth: CGFloat
    private let searchIcon = MenuSearchRow.iconView()
    private let searchField = MenuSearchRow.field(placeholder: "Filter projects…")
    private let header: MenuHeaderView?
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let scrollView = ChromeScrollView()
    private let content = FlippedView()
    private var pinnedRow: MenuRowView?
    /// The rows shown, by the id of their choice.
    private var rows: [String: MenuRowView] = [:]
    private var observation: ObservationLoop?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?

    /// Creates the menu; show it with ``show(in:anchor:placement:onClose:)``.
    ///
    /// - Parameters:
    ///   - mode: Several or one.
    ///   - width: The menu's width.
    ///   - choices: The projects in the menu's order and the pinned row, if any.
    ///   - onPick: Runs on a click or ↵ on a row that can be taken; with one, after the menu closed.
    package init(
        mode: ProjectChoiceMode,
        width: CGFloat,
        choices: @escaping Choices,
        onPick: @escaping (ProjectChoice) -> Void
    ) {
        let first = choices()
        list = ProjectChoiceList(mode: mode, projects: first.projects, pinned: first.pinned)
        read = choices
        self.onPick = onPick
        menuWidth = width
        if case .multiple(let title) = mode {
            header = MenuHeaderView(
                title: title,
                glyph: nil,
                glyphColor: Theme.Color.textMuted,
                icon: nil,
                trailing: nil
            )
        } else {
            header = nil
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        searchField.delegate = self
        searchField.setAccessibilityLabel("Filter projects")
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = content
        let side = DesignTokens.Space.s6 - borderWidth
        scrollView.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        [searchIcon, searchField, divider, scrollView].forEach(addSubview)
        if let header { addSubview(header) }
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the menu under `anchor`, the filter taking the keys.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The control that opens it, in window coordinates.
    ///   - placement: Which edges of the menu and the control line up.
    ///   - onClose: Runs when the menu closes for any reason, before a pick's action.
    package func show(in window: NSWindow, anchor: NSRect, placement: Placement, onClose: (() -> Void)? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor, from: nil)
        let edge = DesignTokens.Space.s8
        let left = placement == .belowLeading ? rect.minX : rect.maxX - menuWidth
        let x = max(edge, min(left, host.bounds.width - menuWidth - edge))
        var y = rect.maxY + ProjectChoiceMetrics.anchorGap
        // Too low for the whole list, it rises over the control.
        let height =
            DesignTokens.Space.s6 * 2 + fixedHeight + min(content.frame.height, ProjectChoiceMetrics.listMaxHeight)
        if y + height > host.bounds.height - edge { y = max(edge, host.bounds.height - edge - height) }
        frame = NSRect(x: x, y: y, width: menuWidth, height: height)
        fitHeight()
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: searchField)
        observation = ObservationLoop { [weak self] in self?.reload() }
        layoutSubtreeIfNeeded()
        showLit(scrolling: true)
    }

    /// Closes the menu without choosing.
    package func close() {
        guard let host else { return }
        self.host = nil
        observation?.cancel()
        observation = nil
        host.dismiss(self)
        onClose?()
        onClose = nil
    }

    // MARK: - Rows

    /// The search row, the header and the pinned row with its divider: all but the list.
    private var fixedHeight: CGFloat {
        let pinned = list.pinned == nil ? 0 : Metrics.menuRowHeight + ProjectChoiceMetrics.dividerMargin * 2 + 1
        return MenuSearchRow.height + pinned + (header == nil ? 0 : Metrics.menuHeaderHeight)
    }

    /// Makes the rows of the projects the filter leaves, `No projects match` for none, and the pinned row.
    private func build() {
        content.subviews.forEach { $0.removeFromSuperview() }
        pinnedRow?.removeFromSuperview()
        rows = [:]
        let width = menuWidth - DesignTokens.Space.s6 * 2
        // Wide before the rows go in: widened after, it would widen each row by as much again, past the menu's edge.
        content.frame.size.width = width
        var y: CGFloat = 0
        let shown = list.shown
        for choice in shown {
            let row = makeRow(choice, match: ProjectChoiceList.match(of: list.query, in: choice.name))
            row.frame = NSRect(x: 0, y: y, width: width, height: Metrics.menuRowHeight)
            row.autoresizingMask = .width
            content.addSubview(row)
            y += Metrics.menuRowHeight
        }
        if shown.isEmpty {
            var item = MenuItem("No projects match")
            item.tick = false
            item.isEnabled = false
            item.disabledColor = Theme.Color.textMuted
            let row = MenuRowView(item: item, entryIndex: 0)
            row.frame = NSRect(x: 0, y: 0, width: width, height: Metrics.menuRowHeight)
            row.autoresizingMask = .width
            content.addSubview(row)
            y = Metrics.menuRowHeight
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: y)
        scrollView.tile()
        pinnedRow = list.pinned.map { makeRow($0, match: nil) }
        if let pinnedRow { addSubview(pinnedRow) }
        divider.isHidden = pinnedRow == nil
        needsLayout = true
    }

    private func makeRow(_ choice: ProjectChoice, match: Range<String.Index>?) -> MenuRowView {
        var item = MenuItem(choice.name)
        item.tick = choice.isTicked
        item.isEnabled = choice.isEnabled
        item.note = choice.note
        item.hint = choice.hint
        item.titleMatch = match
        let row = MenuRowView(item: item, entryIndex: 0)
        row.isHighlighted = choice.id == list.lit
        let id = choice.id
        row.onHover = { [weak self] in
            self?.list.light(id)
            self?.showLit(scrolling: false)
        }
        row.onPick = { [weak self] _ in self?.pick(id) }
        rows[id] = row
        return row
    }

    /// Reads the rows again after what they show changed, such as a tick: the filter, the light and the scroll stay.
    private func reload() {
        let fresh = read()
        guard fresh.projects != list.projects || fresh.pinned != list.pinned else { return }
        list.update(projects: fresh.projects, pinned: fresh.pinned)
        build()
        fitHeight()
        // The new pinned row has no frame until the menu's next layout.
        layoutSubtreeIfNeeded()
    }

    /// Shows the rows of a new filter from the top.
    private func filtered() {
        build()
        fitHeight()
        layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        showLit(scrolling: true)
    }

    /// Sizes the menu to its rows: the list at most ten rows tall, the menu inside the window.
    private func fitHeight() {
        let padding = DesignTokens.Space.s6
        var listHeight = min(content.frame.height, ProjectChoiceMetrics.listMaxHeight)
        if let host {
            let room = host.bounds.height - DesignTokens.Space.s8 - frame.minY - padding * 2 - fixedHeight
            listHeight = max(0, min(listHeight, room))
        }
        setFrameSize(NSSize(width: menuWidth, height: padding * 2 + fixedHeight + listHeight))
    }

    override package func layout() {
        super.layout()
        let padding = DesignTokens.Space.s6
        let inner = bounds.width - padding * 2
        var y = padding
        MenuSearchRow.place(
            icon: searchIcon,
            field: searchField,
            at: NSPoint(x: padding, y: y),
            right: bounds.width - padding - DesignTokens.Space.s8
        )
        y += MenuSearchRow.height
        let listHeight = max(0, bounds.height - padding * 2 - fixedHeight)
        func placeList() {
            scrollView.frame = NSRect(x: borderWidth, y: y, width: bounds.width - borderWidth * 2, height: listHeight)
            y += listHeight
        }
        func placePinned() {
            guard let pinnedRow else { return }
            pinnedRow.frame = NSRect(x: padding, y: y, width: inner, height: Metrics.menuRowHeight)
            y += Metrics.menuRowHeight
        }
        func placeDivider() {
            guard pinnedRow != nil else { return }
            let inset = ProjectChoiceMetrics.dividerInset
            y += ProjectChoiceMetrics.dividerMargin
            divider.frame = NSRect(x: padding + inset, y: y, width: inner - inset * 2, height: 1)
            y += 1 + ProjectChoiceMetrics.dividerMargin
        }
        switch list.mode {
        case .multiple:
            header?.frame = NSRect(x: padding, y: y, width: inner, height: Metrics.menuHeaderHeight)
            y += Metrics.menuHeaderHeight
            placeList()
            placeDivider()
            placePinned()
        case .single:
            placePinned()
            placeDivider()
            placeList()
        }
    }

    // MARK: - Choosing

    /// Marks the lit row and no other; `scrolling` brings it into sight.
    private func showLit(scrolling: Bool) {
        for (id, row) in rows {
            let isLit = id == list.lit
            if row.isHighlighted != isLit { row.isHighlighted = isLit }
        }
        if scrolling, let lit = list.lit, let row = rows[lit], row.superview === content {
            content.scrollToVisible(row.frame)
        }
    }

    private func move(by offset: Int) {
        list.move(by: offset)
        showLit(scrolling: true)
    }

    /// Ticks or unticks the row `id` and stays, or picks it and closes.
    private func pick(_ id: String) {
        guard let choice = list.rows.first(where: { $0.id == id }), choice.isEnabled else { return }
        list.light(id)
        switch list.mode {
        case .multiple:
            showLit(scrolling: false)
            onPick(choice)
        case .single:
            close()
            onPick(choice)
        }
    }

    private func submit() {
        guard let choice = list.chosen else { return }
        pick(choice.id)
    }

    /// Esc empties the filter first; a second Esc closes the menu.
    private func escape() {
        guard list.clearFilter() else {
            close()
            return
        }
        searchField.stringValue = ""
        filtered()
    }

    override package var acceptsFirstResponder: Bool { true }

    override package func cancelOperation(_ sender: Any?) {
        escape()
    }
}

extension ProjectChoiceMenu: NSTextFieldDelegate {
    package func controlTextDidChange(_ notification: Notification) {
        list.filter(searchField.stringValue)
        filtered()
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            move(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            move(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            submit()
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
        default:
            return false
        }
        return true
    }
}
