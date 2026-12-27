import AppKit
import DrakkarCore
import DrakkarState

private enum KeyCode {
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
    static let left: UInt16 = 123
    static let right: UInt16 = 124
}

/// A menu drawn in the Drakkar style: 10-point corners, 28-point rows, icons, shortcuts and notes.
///
/// Shown in the window's ``OverlayHost``; a click outside, Esc or a choice closes it, and so does
/// a ⌘ or ⌃ shortcut (which then runs) or the window losing key. Arrow keys move the highlight
/// and Return picks it.
package final class PopupMenu: Surface, OverlayMenu {
    /// The distance from a folder row's indent to its name: chevron, icon and the gaps after them.
    ///
    /// The folder's rows start there.
    static var folderNameOffset: CGFloat {
        MenuMetrics.iconColumn + MenuMetrics.disclosureGap + MenuMetrics.iconColumn + DesignTokens.Space.s8
    }

    /// Where the menu sits relative to its anchor.
    package enum Placement: Equatable {
        /// Under the anchor, left edges aligned.
        case belowLeading
        /// Under the anchor, right edges aligned.
        case belowTrailing
        /// Over the anchor, left edges aligned: for a control at the window's bottom, as in the status bar.
        case aboveLeading
        /// Over a split button in a footer, right edges aligned: the menu opens from its `⌄`.
        case aboveTrailing
        /// At a point, such as the mouse for a context menu.
        case at(NSPoint)
    }

    /// What opened a submenu.
    private enum SubmenuOpener {
        case keyboard, click, hover
    }

    /// Where the submenus of this menu's rows open.
    package var submenuPlacement = SubmenuPlacement.left
    /// Whether the pointer resting on a row opens its submenu or moves the open one there; without it
    /// only a click, ↩ and → open a submenu, and the pointer leaves an open one where it is.
    package var opensSubmenusOnHover = true

    private var outline: MenuOutline
    private let menuWidth: CGFloat
    private let searchField: NSTextField?
    private let scrollView = ChromeScrollView()
    private let list = FlippedView()
    private var rows: [MenuRowView] = []
    /// Views made so far, by entry index.
    ///
    /// A search shows and hides them: making hundreds of branch rows again on every key held up
    /// typing.
    private var made: [Int: NSView] = [:]
    private var highlighted: Int?
    private var query = ""
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?
    private let hintLine: MenuHintLine?
    private let footnote: TextLabel?
    private let footnoteDivider = Surface(background: Theme.Color.borderDivider)
    /// The menu this one opened from as its submenu.
    private weak var parentMenu: PopupMenu?
    /// The submenu open beside one of this menu's rows.
    private weak var openSubmenu: PopupMenu?
    /// Whether this menu hands its keys to ``openSubmenu``: a click or a key opened it.
    ///
    /// The submenu's window never becomes key, so that this menu's window keeps its menus open; the
    /// keys reach this menu and go on from here.
    private var submenuHasKeys = false
    /// The window this menu lives in as a submenu.
    private var submenuPanel: SubmenuPanel?
    /// The row of the parent menu this submenu opened from.
    private weak var ownerRow: MenuRowView?
    /// Waits for the pointer to rest on a row before opening or swapping a submenu.
    private var hoverTask: Task<Void, Never>?

    /// Creates a menu; show it with ``show(in:anchor:placement:onClose:)``.
    ///
    /// - Parameters:
    ///   - entries: Rows top to bottom.
    ///   - width: Width of the panel.
    ///   - searchPlaceholder: Adds a search field that filters the items.
    ///   - keyHints: Adds a key hint line at the bottom, none when empty; the menu widens to show it whole.
    ///   - footnote: Adds a muted note under a divider at the bottom, wrapped to the width.
    package init(
        _ entries: [MenuEntry],
        width: CGFloat,
        searchPlaceholder: String? = nil,
        keyHints: [KeyHint] = [],
        footnote: String? = nil
    ) {
        outline = MenuOutline(entries)
        let hintLine = keyHints.isEmpty ? nil : MenuHintLine(keyHints)
        self.hintLine = hintLine
        menuWidth = max(width, hintLine?.fittingWidth ?? 0)
        self.footnote = footnote.map {
            TextLabel($0, style: DesignTokens.Text.caption, color: Theme.Color.textMuted).wraps()
        }
        searchField = searchPlaceholder.map(MenuSearchRow.field(placeholder:))
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = list
        let side = DesignTokens.Space.s6 - borderWidth
        scrollView.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(listScrolled),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        addSubview(scrollView)
        if let hintLine { addSubview(hintLine) }
        if let note = self.footnote {
            addSubview(footnoteDivider)
            addSubview(note)
        }
        if let searchField {
            let icon = MenuSearchRow.iconView()
            icon.identifier = NSUserInterfaceItemIdentifier("searchIcon")
            addSubview(icon)
            addSubview(searchField)
            searchField.target = self
            searchField.action = #selector(searchSubmitted)
            searchField.delegate = self
        }
        buildRows(query: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Cursor

    // The search field's editor and the window under the menu set their own cursors, and cursor
    // rects of overlapping views leave the winner undefined. The menu decides by where the mouse
    // is: I-beam over the search field, the hand over an enabled row, the arrow elsewhere.

    override package func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
        super.updateTrackingAreas()
        updateCursor()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A panel below the menu (Find in files) keeps its field editor's and list's cursor rects, and
        // AppKit applies them after the tracking areas ran; set the cursor again once it is done.
        if let moveMonitor {
            NSEvent.removeMonitor(moveMonitor)
            self.moveMonitor = nil
        }
        if window != nil {
            moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                DispatchQueue.main.async { self?.updateCursor() }
                return event
            }
        }
        // A menu opened under a resting mouse gets no mouse event; ask once it is on screen.
        DispatchQueue.main.async { [weak self] in self?.updateCursor() }
    }

    private var moveMonitor: Any?

    override package func cursorUpdate(with event: NSEvent) { updateCursor() }
    override package func mouseEntered(with event: NSEvent) { updateCursor() }
    override package func mouseMoved(with event: NSEvent) { updateCursor() }

    @objc private func listScrolled() {
        // The submenu stays where its row was; the row has moved.
        openSubmenu?.close()
        updateCursor()
    }

    private func cursor(at point: NSPoint) -> NSCursor {
        if let searchField, searchField.frame.insetBy(dx: -4, dy: -4).contains(point) { return .iBeam }
        let inList = scrollView.convert(point, from: self)
        guard scrollView.bounds.contains(inList) else { return .arrow }
        let listPoint = list.convert(point, from: self)
        if let row = rows.first(where: { $0.frame.contains(listPoint) }), row.item.isEnabled { return .pointingHand }
        return .arrow
    }

    private func updateCursor() {
        guard let window, window.isVisible else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        cursor(at: point).set()
    }

    /// Shows the menu next to `anchor` in its window.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: The control that opened it, in window coordinates; `nil` with `.at`.
    ///   - placement: Where the menu goes.
    ///   - kept: A menu it opens over, such as the project menu under "+" for a row's menu: it stays open under it.
    ///   - onClose: Runs when the menu closes for any reason, before an item's action.
    package func show(
        in window: NSWindow,
        anchor: NSRect?,
        placement: Placement,
        keeping kept: NSView? = nil,
        onClose: (() -> Void)? = nil
    ) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus(keepingPanels: true, keeping: kept)
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor ?? .zero, from: nil)
        var height = min(contentHeight, host.bounds.height - DesignTokens.Space.s16 * 2)
        let origin: NSPoint
        switch placement {
        case .belowLeading, .belowTrailing:
            let top = rect.maxY + MenuMetrics.anchorGap
            height = heightClearOfAnchor(height, room: host.bounds.height - DesignTokens.Space.s8 - top)
            origin = NSPoint(x: placement == .belowLeading ? rect.minX : rect.maxX - menuWidth, y: top)
        case .aboveLeading:
            let bottom = rect.minY - MenuMetrics.anchorGap
            height = heightClearOfAnchor(height, room: bottom - DesignTokens.Space.s8)
            origin = NSPoint(x: rect.minX, y: bottom - height)
        case .aboveTrailing:
            let bottom = rect.minY - MenuMetrics.splitGap
            height = heightClearOfAnchor(height, room: bottom - DesignTokens.Space.s8)
            origin = NSPoint(x: rect.maxX - menuWidth, y: bottom - height)
        case .at(let point):
            origin = host.convert(point, from: nil)
        }
        present(in: host, at: origin, height: height) { [weak self] in self?.close() }
    }

    private func heightClearOfAnchor(_ height: CGFloat, room: CGFloat) -> CGFloat {
        let scrollsAsList = searchField != nil || height < contentHeight
        return scrollsAsList && room >= MenuMetrics.leastListHeight ? min(height, room) : height
    }

    /// The enabled current row of a list, such as the active tab: the keys start from it.
    private var currentRow: Int? {
        rows.firstIndex { $0.item.isCurrent && $0.item.isEnabled }
    }

    /// Puts the menu at `origin`, kept inside the host, and presents it there.
    private func present(
        in host: OverlayHost,
        at origin: NSPoint,
        height: CGFloat,
        onOutsideClick: @escaping () -> Void
    ) {
        var origin = origin
        origin.x = max(DesignTokens.Space.s8, min(origin.x, host.bounds.width - menuWidth - DesignTokens.Space.s8))
        if origin.y + height > host.bounds.height - DesignTokens.Space.s8 {
            origin.y = max(DesignTokens.Space.s8, host.bounds.height - DesignTokens.Space.s8 - height)
        }
        // A menu opened from the keyboard at the pointer may start above the window.
        origin.y = max(DesignTokens.Space.s8, origin.y)
        frame = NSRect(origin: origin, size: NSSize(width: menuWidth, height: height))
        host.present(self, scrim: false, dismissOnOutsideClick: onOutsideClick, focus: searchField ?? self)
    }

    /// Whether the menu is on screen: in its window's overlay host, or in its own window as a submenu.
    private var isShown: Bool { host != nil || submenuPanel != nil }

    /// Opens the submenu of the row at `index` beside it, or closes the open one: ↩ and → do.
    private func toggleSubmenu(_ make: () -> PopupMenu, at index: Int) {
        if let openSubmenu {
            openSubmenu.close()
            return
        }
        showSubmenu(make, at: index, by: .keyboard)
    }

    /// Opens the submenu of the row at `index` unless it is open already, closing another row's.
    ///
    /// A click and the pointer at rest only open: the pointer resting on the row may open it between
    /// a slow click's press and release, and a toggle would then close it at once. A click on the row
    /// of a submenu the pointer opened gives that submenu the keys.
    private func ensureSubmenuOpen(_ make: () -> PopupMenu, at index: Int, by opener: SubmenuOpener) {
        guard index < rows.count else { return }
        if let openSubmenu {
            guard openSubmenu.ownerRow !== rows[index] else {
                if opener == .click { submenuHasKeys = true }
                return
            }
            openSubmenu.close()
        }
        showSubmenu(make, at: index, by: opener)
    }

    /// Opens the submenu of the row at `index` beside this menu, in a window of its own.
    ///
    /// - Parameters:
    ///   - make: Makes the submenu.
    ///   - index: The row in ``rows``.
    ///   - opener: A click or a key hands it the keys, ↩ and → highlight its first row; the pointer
    ///     leaves the keys with this menu.
    private func showSubmenu(_ make: () -> PopupMenu, at index: Int, by opener: SubmenuOpener) {
        guard isShown, let window, index < rows.count else { return }
        highlight(index)
        let child = make()
        child.parentMenu = self
        child.ownerRow = rows[index]
        openSubmenu = child
        submenuHasKeys = opener != .hover
        let row = window.convertToScreen(rows[index].convert(rows[index].bounds, to: nil))
        let menu = window.convertToScreen(convert(bounds, to: nil))
        // The row's screen: a window across two displays has `screen` where most of it is.
        let rowScreen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: row.midX, y: row.midY)) }
        let screen = (rowScreen ?? window.screen ?? NSScreen.main)?.visibleFrame ?? SubmenuPlacement.anyScreen
        let size = NSSize(width: child.menuWidth, height: child.contentHeight)
        let frame = submenuPlacement.frame(beside: row, of: menu, size: size, on: screen)
        child.present(asSubmenuOf: window, at: frame)
        if opener == .keyboard { child.highlight(child.rows.firstIndex { $0.item.isEnabled }) }
    }

    /// Shows this menu in a ``SubmenuPanel`` at `frame`, in screen coordinates, above `parent`.
    private func present(asSubmenuOf parent: NSWindow, at frame: NSRect) {
        let panel = SubmenuPanel(frame: frame, appearance: parent.effectiveAppearance)
        guard let content = panel.contentView else { return }
        self.frame = content.bounds
        autoresizingMask = [.width, .height]
        // The panel's shadow window draws it: the menu fills its window, which would cut it off.
        dropShadow = nil
        content.addSubview(self)
        submenuPanel = panel
        panel.show(over: parent)
        // No click catcher sees the green button or a drag of the window's edge, and the submenu would
        // stay behind while the window changes under it. A move takes the child window along.
        for name in Self.parentWindowChanges {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(parentWindowChanged),
                name: name,
                object: parent
            )
        }
    }

    /// What the window under a submenu does that closes the menus, as it closes macOS menus.
    private static let parentWindowChanges: [NSNotification.Name] = [
        NSWindow.didResizeNotification, NSWindow.willEnterFullScreenNotification,
        NSWindow.willExitFullScreenNotification, NSWindow.didChangeScreenNotification,
        NSWindow.didMiniaturizeNotification,
    ]

    @objc private func parentWindowChanged() {
        (parentMenu ?? self).close()
    }

    /// Acts on the hover once the pointer has rested on `row`.
    ///
    /// The wait lets the pointer cross other rows on its way to an open submenu, and pass over a row
    /// with a submenu without opening it.
    private func waitForHoverToRest(on row: MenuRowView) {
        hoverTask?.cancel()
        hoverTask = nil
        guard opensSubmenusOnHover, row.item.submenu != nil || openSubmenu != nil else { return }
        hoverTask = Task { [weak self, weak row] in
            try? await Task.sleep(for: MenuMetrics.submenuHoverDelay)
            // Re-check after the wait: the pointer may have moved on, or the menu closed.
            guard !Task.isCancelled, let self, let row, let window = self.window,
                self.isPointer(atWindowPoint: window.mouseLocationOutsideOfEventStream, on: row),
                let index = self.rows.firstIndex(where: { $0 === row })
            else { return }
            self.hoverRested(onRow: index)
        }
    }

    /// Opens the submenu of the row at `index`, or closes the open one of another row and
    /// highlights this one, as the pointer resting there does.
    func hoverRested(onRow index: Int) {
        guard opensSubmenusOnHover, isShown, index < rows.count, rows[index].item.isEnabled else { return }
        if let make = rows[index].item.submenu {
            ensureSubmenuOpen(make, at: index, by: .hover)
        } else {
            openSubmenu?.close()
            highlight(index)
        }
    }

    /// Whether `location`, in window coordinates, is over `row` and not over an open submenu.
    func isPointer(atWindowPoint location: NSPoint, on row: MenuRowView) -> Bool {
        if let panel = openSubmenu?.window, let window, panel.frame.contains(window.convertPoint(toScreen: location)) {
            return false
        }
        return self.row(atWindowPoint: location) === row
    }

    /// The row shown at `location` in window coordinates, inside the visible part of the list.
    private func row(atWindowPoint location: NSPoint) -> MenuRowView? {
        guard scrollView.bounds.contains(scrollView.convert(location, from: nil)) else { return nil }
        let point = list.convert(location, from: nil)
        return rows.first { $0.frame.contains(point) }
    }

    /// The height that shows every row: the list, the search row and the padding.
    private var contentHeight: CGFloat {
        let searchHeight: CGFloat = searchField == nil ? 0 : MenuSearchRow.height
        return list.frame.height + DesignTokens.Space.s6 * 2 + searchHeight + hintsHeight + footnoteHeight
    }

    /// The footnote's text wrapped to the panel, inside its side insets.
    private var footnoteTextWidth: CGFloat {
        max(0, menuWidth - DesignTokens.Space.s6 * 2 - MenuMetrics.footnoteInset * 2)
    }

    /// Room the footnote takes below the list: its margins, the divider and the text.
    private var footnoteHeight: CGFloat {
        guard let footnote else { return 0 }
        return MenuMetrics.footnoteGap * 2 + 1 + footnote.fittingHeight(width: footnoteTextWidth)
            + MenuMetrics.footnoteBottom
    }

    /// Room the hint line takes below the list: its gap and height, less the bottom padding it covers.
    private var hintsHeight: CGFloat {
        hintLine == nil ? 0 : MenuMetrics.hintsGap + MenuMetrics.hintsHeight - DesignTokens.Space.s6
    }

    /// Closes the menu without choosing, and its open submenu with it.
    package func close() {
        guard isShown else { return }
        hoverTask?.cancel()
        hoverTask = nil
        let host = self.host
        let panel = submenuPanel
        self.host = nil
        submenuPanel = nil
        openSubmenu?.close()
        host?.dismiss(self)
        if let panel {
            for name in Self.parentWindowChanges {
                NotificationCenter.default.removeObserver(self, name: name, object: panel.parent)
            }
            removeFromSuperview()
            panel.hide()
        }
        if let parentMenu, parentMenu.openSubmenu === self {
            parentMenu.openSubmenu = nil
            parentMenu.submenuHasKeys = false
        }
        onClose?()
        onClose = nil
    }

    // MARK: - Rows

    private func buildRows(query: String) {
        self.query = query
        if let highlighted, highlighted < rows.count { rows[highlighted].isHighlighted = false }
        rows = []
        highlighted = nil
        let width = menuWidth - DesignTokens.Space.s6 * 2
        // Rows resize with the list: it must already have their width, or the first resize doubles them.
        list.setFrameSize(NSSize(width: width, height: list.frame.height))
        var y: CGFloat = 0
        let visible = outline.visible(query: query)
        for index in visible {
            switch outline.entries[index] {
            case .item(var item):
                if !query.isEmpty { item.nesting.isCollapsed = false }
                let row = rowView(item, entryIndex: index, width: width)
                row.frame.origin = NSPoint(x: 0, y: y)
                row.autoresizingMask = .width
                rows.append(row)
                y += MenuRowView.height(of: item)
            case .divider:
                let line = view(at: index) { MenuDivider.view() }
                line.frame = MenuDivider.frame(top: y, width: width)
                line.autoresizingMask = .width
                y += MenuDivider.height
            case .header(let title, let glyph, let glyphColor, let icon, let trailing):
                let header = view(at: index) {
                    MenuHeaderView(title: title, glyph: glyph, glyphColor: glyphColor, icon: icon, trailing: trailing)
                }
                header.frame = NSRect(x: 0, y: y, width: width, height: Metrics.menuHeaderHeight)
                header.autoresizingMask = .width
                y += Metrics.menuHeaderHeight
            }
        }
        let shown = Set(visible)
        for (index, view) in made {
            let isHidden = !shown.contains(index)
            if view.isHidden != isHidden { view.isHidden = isHidden }
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: y)
        scrollView.tile()
        updateCursor()
    }

    /// The view of a divider or header, made the first time it shows.
    private func view(at index: Int, make: () -> NSView) -> NSView {
        if let view = made[index] { return view }
        let view = make()
        made[index] = view
        list.addSubview(view)
        return view
    }

    /// The row of an item, made the first time it shows, and again when it folds or unfolds.
    private func rowView(_ item: MenuItem, entryIndex: Int, width: CGFloat) -> MenuRowView {
        if let row = made[entryIndex] as? MenuRowView, row.item.nesting.isCollapsed == item.nesting.isCollapsed {
            return row
        }
        made[entryIndex]?.removeFromSuperview()
        let row = MenuRowView(item: item, entryIndex: entryIndex)
        row.frame = NSRect(x: 0, y: 0, width: width, height: MenuRowView.height(of: item))
        made[entryIndex] = row
        row.onHover = { [weak self, weak row] in
            guard let self, let row, let index = self.rows.firstIndex(where: { $0 === row }) else { return }
            // The row of an open submenu stays highlighted while the pointer crosses this menu.
            if self.openSubmenu == nil { self.highlight(index) }
            self.waitForHoverToRest(on: row)
        }
        row.onPick = { [weak self, weak row] shifted in
            guard let self, let row else { return }
            self.pick(row, shifted: shifted)
        }
        row.onStarToggle = { [weak self] in self?.showStars() }
        list.addSubview(row)
        return row
    }

    /// Reads every row's star again, after one of them changed.
    private func showStars() {
        made.values.forEach { ($0 as? MenuRowView)?.showStar() }
    }

    /// Folds or unfolds a group, keeping it highlighted and the menu's top where it is.
    private func toggle(_ index: Int) {
        // Rows below move or hide, its row among them.
        openSubmenu?.close()
        outline.toggle(index)
        buildRows(query: query)
        fitHeight()
        highlight(rows.firstIndex { $0.entryIndex == index })
    }

    // MARK: - Refresh

    /// Shows `newEntries` in place of the rows while the menu stays open, as when the state they were made
    /// from changed.
    ///
    /// Folded groups, the search and the highlighted row stay, found again by their titles; a group new to the
    /// rows folds as `newEntries` say. An open submenu
    /// stays when its row is still there and is refreshed from the row's new submenu; when its row is gone
    /// or its own rows no longer fit its window, it closes.
    package func refresh(_ newEntries: [MenuEntry]) {
        guard isShown else { return }
        let oldKeys = outline.keys
        let highlightedKey = highlighted.flatMap { $0 < rows.count ? oldKeys[rows[$0].entryIndex] : nil }
        let submenuKey = openSubmenu?.ownerRow.map { oldKeys[$0.entryIndex] }
        outline.replace(with: newEntries)
        let keys = outline.keys
        made.values.forEach { $0.removeFromSuperview() }
        made = [:]
        buildRows(query: query)
        fitHeight()
        let shownAt = { (key: [String]?) in self.rows.firstIndex { keys[$0.entryIndex] == key } }
        guard let openSubmenu else { return highlight(shownAt(highlightedKey)) }
        guard let index = shownAt(submenuKey), let make = rows[index].item.submenu else {
            openSubmenu.close()
            return highlight(shownAt(highlightedKey))
        }
        highlight(index)
        openSubmenu.ownerRow = rows[index]
        openSubmenu.refreshAsSubmenu(make().outline.entries)
    }

    /// ``refresh(_:)`` of a submenu, whose window keeps its size: rows of another height close it instead.
    private func refreshAsSubmenu(_ newEntries: [MenuEntry]) {
        let height = contentHeight
        refresh(newEntries)
        if contentHeight != height { close() }
    }

    /// Fits the menu in its window to its rows, its top where it is; a submenu's window keeps its size.
    private func fitHeight() {
        guard let host else { return }
        let height = min(contentHeight, host.bounds.height - DesignTokens.Space.s8 - frame.minY)
        setFrameSize(NSSize(width: menuWidth, height: height))
    }

    override package func layout() {
        super.layout()
        let padding = DesignTokens.Space.s6
        var top = padding
        if let searchField {
            MenuSearchRow.place(
                icon: subviews.first { $0.identifier?.rawValue == "searchIcon" },
                field: searchField,
                at: NSPoint(x: padding, y: top),
                right: bounds.width - padding + MenuSearchRow.fieldX - MenuMetrics.searchFieldRight
            )
            top += MenuSearchRow.height
        }
        scrollView.frame = NSRect(
            x: borderWidth,
            y: top,
            width: bounds.width - borderWidth * 2,
            height: max(0, bounds.height - top - padding - hintsHeight - footnoteHeight)
        )
        if let footnote {
            let dividerY = scrollView.frame.maxY + MenuMetrics.footnoteGap
            footnoteDivider.frame = NSRect(x: padding, y: dividerY, width: bounds.width - padding * 2, height: 1)
            footnote.frame = NSRect(
                x: padding + MenuMetrics.footnoteInset,
                y: dividerY + 1 + MenuMetrics.footnoteGap,
                width: footnoteTextWidth,
                height: footnote.fittingHeight(width: footnoteTextWidth)
            )
        }
        hintLine?.frame = NSRect(
            x: 0,
            y: bounds.height - MenuMetrics.hintsHeight,
            width: bounds.width,
            height: MenuMetrics.hintsHeight
        )
    }

    private func highlight(_ index: Int?) {
        if let highlighted, highlighted < rows.count { rows[highlighted].isHighlighted = false }
        highlighted = index
        if let index, index < rows.count {
            rows[index].isHighlighted = true
            list.scrollToVisible(rows[index].frame)
        }
    }

    private func pick(_ row: MenuRowView, shifted: Bool = false, byKeyboard: Bool = false) {
        let item = row.item
        guard item.isEnabled else { return }
        if item.nesting.isCollapsible {
            // A search shows every group open; folding there would hide nothing.
            if query.isEmpty { toggle(row.entryIndex) }
            return
        }
        if let submenu = item.submenu, let index = rows.firstIndex(where: { $0 === row }) {
            if byKeyboard {
                toggleSubmenu(submenu, at: index)
            } else {
                ensureSubmenuOpen(submenu, at: index, by: .click)
            }
            return
        }
        let parent = parentMenu
        close()
        if !item.keepsParentMenuOpen { parent?.close() }
        ((shifted ? item.shiftAction : nil) ?? item.action)?()
        if item.keepsParentMenuOpen { parent?.showStars() }
    }

    private func moveHighlight(by offset: Int) {
        let enabled = rows.indices.filter { rows[$0].item.isEnabled }
        guard !enabled.isEmpty else { return }
        guard let current = highlighted ?? currentRow, let position = enabled.firstIndex(of: current) else {
            highlight(returnDefault ?? (offset > 0 ? enabled.first : enabled.last))
            return
        }
        highlight(enabled[(position + offset + enabled.count) % enabled.count])
    }

    @objc private func searchSubmitted() {
        submit(shifted: false)
    }

    /// The enabled row ↵ picks while none is highlighted, when an item asks for it.
    private var returnDefault: Int? {
        rows.indices.first { rows[$0].item.isEnabled && rows[$0].item.isReturnDefault }
    }

    /// Picks the highlighted row, else the return default, else the current one, else the first one enabled.
    private func submit(shifted: Bool) {
        if let highlighted, highlighted < rows.count {
            pick(rows[highlighted], shifted: shifted, byKeyboard: true)
        } else if let index = returnDefault ?? currentRow ?? rows.indices.first(where: { rows[$0].item.isEnabled }) {
            pick(rows[index], shifted: shifted, byKeyboard: true)
        }
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    override package func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }

    // The overlay host offers ⌘ keys here before it closes the menu and lets them run.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let pressed = Shortcut(event: event),
            let row = rows.first(where: { row in
                row.item.isEnabled && row.item.commandKey.map { pressed.presses($0) } == true
            })
        else { return super.performKeyEquivalent(with: event) }
        pick(row)
        return true
    }

    private var highlightedHasSubmenu: Bool {
        guard let highlighted, highlighted < rows.count else { return false }
        return rows[highlighted].item.submenu != nil
    }

    fileprivate func handleKey(_ event: NSEvent) -> Bool {
        if submenuHasKeys, let openSubmenu { return openSubmenu.handleKey(event) }
        switch event.keyCode {
        case KeyCode.down:
            moveHighlight(by: 1)
        case KeyCode.up:
            moveHighlight(by: -1)
        case KeyCode.enter, KeyCode.keypadEnter:
            submit(shifted: event.modifierFlags.contains(.shift))
        case KeyCode.escape:
            // A submenu the pointer opened closes first, as Esc in it would.
            if let openSubmenu { openSubmenu.close() } else { close() }
        case KeyCode.left where parentMenu != nil:
            close()
        case KeyCode.right where highlightedHasSubmenu:
            submit(shifted: false)
        default:
            guard searchField == nil, let character = event.charactersIgnoringModifiers?.first,
                let row = rows.first(where: { $0.item.accessKey == character })
            else { return false }
            pick(row, byKeyboard: true)
        }
        return true
    }
}

extension PopupMenu {
    /// The width a menu of `items` needs to show each row whole, within `range`: rows with a tick, an icon or glyph,
    /// a title, a note or key and a status, as a branch's menu has.
    ///
    /// - Parameters:
    ///   - items: The rows that must fit; headers and dividers fit any width.
    ///   - range: The narrowest and widest the menu may be.
    /// - Returns: The width to pass to ``init(_:width:searchPlaceholder:keyHints:footnote:)``.
    package static func width(fitting items: [MenuItem], in range: ClosedRange<CGFloat>) -> CGFloat {
        let needed = items.map { item in
            let side = DesignTokens.Space.s8
            var width = DesignTokens.Space.s6 * 2 + side * 2
            if item.icon != nil || item.glyph != nil { width += MenuMetrics.iconColumn + side }
            width += TextLabel(item.title, style: DesignTokens.Text.body).fittingWidth
            if let note = item.key ?? item.note {
                width += side + TextLabel(note, style: DesignTokens.Text.monoSmall).fittingWidth
            }
            if item.showsMore { width += MenuMetrics.moreColumn + side }
            if item.tick != nil { width += MenuTick.column + side }
            if let status = item.status {
                width += side + Metrics.dotMedium
                if let word = status.word {
                    width += DesignTokens.Space.s6 + TextLabel(word, style: DesignTokens.Text.small).fittingWidth
                }
            }
            return width.rounded(.up)
        }
        return min(max(needed.max() ?? range.lowerBound, range.lowerBound), range.upperBound)
    }

    /// The room for the title of a row with an icon, no note and no `›`, in a menu `width` wide.
    package static func titleRoom(inWidth width: CGFloat) -> CGFloat {
        width - DesignTokens.Space.s6 * 2 - DesignTokens.Space.s8 * 3 - MenuMetrics.iconColumn
    }
}

extension PopupMenu: NSTextFieldDelegate {
    package func controlTextDidChange(_ notification: Notification) {
        // The search may hide its row.
        openSubmenu?.close()
        buildRows(query: searchField?.stringValue ?? "")
        if !rows.isEmpty { highlight(rows.firstIndex { $0.item.isEnabled }) }
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if submenuHasKeys, let openSubmenu { return openSubmenu.submenuCommand(selector) }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            openSubmenu?.close()
            moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            openSubmenu?.close()
            moveHighlight(by: -1)
        case #selector(NSResponder.cancelOperation(_:)):
            // A submenu the pointer opened closes first, as Esc in it would.
            if let openSubmenu { openSubmenu.close() } else { close() }
        case #selector(NSResponder.moveRight(_:)) where highlightedHasSubmenu && caretAtEnd(of: textView):
            submit(shifted: false)
        default:
            return false
        }
        return true
    }

    /// Runs a key the parent menu's search field got while this submenu has the keys: arrows move the
    /// highlight, ↩ picks, Esc and ← close it; typing stays in the search, which closes this submenu.
    private func submenuCommand(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            moveHighlight(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            submit(shifted: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.moveLeft(_:)):
            close()
        case #selector(NSResponder.moveRight(_:)):
            break
        default:
            return false
        }
        return true
    }

    /// Whether the caret sits after the whole query with nothing selected, where → has nothing to move.
    private func caretAtEnd(of textView: NSTextView) -> Bool {
        textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0)
    }
}
