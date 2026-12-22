import AppKit
import DrakkarCore
import DrakkarState

/// The search row of a menu, as the branch menu has it: a muted magnifier, then a borderless field.
enum MenuSearchRow {
    /// The row's height, the icon and where the field starts.
    static let height: CGFloat = DesignTokens.Size.s32
    static let icon: CGFloat = 14
    static let iconX: CGFloat = DesignTokens.Space.s8
    static let iconTop = ((height - icon) / 2).rounded()
    static let fieldX = iconX + icon + DesignTokens.Space.s8

    /// Makes the field, `placeholder` muted in it.
    static func field(placeholder: String) -> NSTextField {
        let field = NSTextField()
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: DesignTokens.Text.body.nsFont]
        )
        field.font = DesignTokens.Text.body.nsFont
        field.textColor = Theme.Color.textPrimary.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        return field
    }

    /// Makes the magnifier before the field.
    static func iconView() -> IconView {
        IconView(.search, size: icon, color: Theme.Color.textMuted)
    }

    /// Lays out `icon` and `field` in the row whose top left is `origin`, the field ending at `right`.
    static func place(icon: NSView?, field: NSTextField, at origin: NSPoint, right: CGFloat) {
        icon?.frame = NSRect(x: origin.x + iconX, y: origin.y + iconTop, width: Self.icon, height: Self.icon)
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: origin.x + fieldX,
            y: origin.y + (height - fieldHeight) / 2,
            width: max(0, right - origin.x - fieldX),
            height: fieldHeight
        )
    }
}

/// Sizes of menus: row menu, tab menu, "+" menu, branch menu.
private enum MenuMetrics {
    /// Room the branch menu's search field leaves at the right of the row.
    static let searchFieldRight = Scale.length(38)
    /// Gap between the anchor and the menu.
    static let anchorGap: CGFloat = DesignTokens.Space.s4
    /// Gap between a split button and the menu of its `⌄` above it.
    static let splitGap: CGFloat = DesignTokens.Space.s6
    /// The left column of a row: icon or glyph.
    static let iconColumn: CGFloat = 16
    static let icon: CGFloat = 14
    /// Between a folder's chevron and its icon: with the glyphs' own margins, as wide as from the icon to the name.
    static let disclosureGap: CGFloat = DesignTokens.Space.s4
    /// The `›` column of rows that lead further.
    static let moreColumn: CGFloat = 12
    /// Room always kept for the title when a note is long.
    static let titleReserve: CGFloat = DesignTokens.Size.s40
    /// Icon in a header row.
    static let headerIcon: CGFloat = 12
    /// The tag on the right of a row: `height: 18px; padding: 0 6px`.
    static let tagHeight: CGFloat = DesignTokens.Size.s18
    static let tagPadding: CGFloat = DesignTokens.Space.s6
    /// The key hint line at the bottom: 24 tall, 5 below the rows, reaching the menu's edges;
    /// `padding: 0 14px`.
    static let hintsHeight: CGFloat = DesignTokens.Size.s24
    static let hintsGap: CGFloat = DesignTokens.Space.s5
    static let hintsPadding: CGFloat = DesignTokens.Space.s14
    /// The footnote of the compare base list: `margin: 6px 0 2px; padding: 6px 8px 0` under a divider.
    static let footnoteGap: CGFloat = DesignTokens.Space.s6
    static let footnoteInset: CGFloat = DesignTokens.Space.s8
    static let footnoteBottom: CGFloat = DesignTokens.Space.s2
    /// How long the pointer rests on a row before its submenu opens, or an open one gives way to it.
    static let submenuHoverDelay: Duration = .milliseconds(200)
    /// A row with a second line: `padding: 6px 8px`, the title's line, 1, the caption's line.
    static let twoLineTop: CGFloat = DesignTokens.Space.s6
    static let twoLineTitle: CGFloat = DesignTokens.Size.s18
    static let twoLineGap: CGFloat = 1
    static let twoLineSubtitle: CGFloat = DesignTokens.Space.s16
    static let twoLineRowHeight = twoLineTop * 2 + twoLineTitle + twoLineGap + twoLineSubtitle
}

private enum KeyCode {
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
    static let left: UInt16 = 123
    static let right: UInt16 = 124
}

/// One choice in a ``PopupMenu``.
package struct MenuItem {
    package var title: String
    /// Icon in the 16-point column on the left.
    package var icon: Icon?
    /// A text glyph instead of an icon, such as an agent's mark (drawn, as ``TextLabel/showMarked(_:)``) or `↻`.
    package var glyph: String?
    package var iconColor: RGBA = Theme.Color.textBody
    /// A star that takes the icon's place while on or under the pointer; a click on it toggles it
    /// without picking the row, as favourite branches have.
    package var star: MenuStar?
    /// A count after the title, in mono and its own colour: `↓3` of Update project.
    package var titleCount: (text: String, color: RGBA)?
    /// Shortcut on the right, in mono: `⌘K`.
    package var key: String?
    /// Note on the right in mono, coloured: `origin/main`, `in workspace ring-buffer`.
    package var note: String?
    package var noteColor: RGBA = Theme.Color.textMuted
    /// ``note`` in runs of their own colours, such as `+38 −6` in the diff's; ``note`` still sizes the menu.
    package var noteRuns: NSAttributedString?
    /// A grey tag on the right, before the note: the agent, such as `claude`, of a synced file it reads.
    package var tag: String?
    /// A ✓ column before the icon and title: `true` shows the check, `false` keeps its room so titles line
    /// up.
    package var tick: Bool?
    /// `›` at the far right: the row leads to more choices.
    package var showsMore = false
    /// Tooltip.
    package var hint: String?
    /// Red text and icon: Delete.
    package var isDestructive = false
    package var isEnabled = true
    /// Colour of a disabled row in place of the disabled text colour: a line that tells something rather than a
    /// choice that is off, such as No earlier sessions.
    package var disabledColor: RGBA?
    /// Picked by ↵ while no row is highlighted, in place of the first enabled row; the first ↓ or ↑
    /// highlights it, so the keyboard starts where ↵ would go.
    package var isReturnDefault = false
    /// Semibold title, for group rows in the branch menu.
    package var isGroup = false
    /// Extra left padding for nested rows.
    package var indent: CGFloat = 0
    /// A click folds or unfolds the rows nested under it, and the menu stays open.
    ///
    /// Nested rows are the next rows with a larger indent, up to a divider or header.
    package var isCollapsible = false
    package var isCollapsed = false
    /// A chevron before the icon that shows whether the row is folded, for groups and folders.
    package var showsDisclosure = false
    /// Text the search matches instead of the title, such as `feature/bots` for a row titled `bots`.
    package var searchText: String?
    /// Shown only while a search matches it, such as the branch of an agent's copy.
    package var isSearchOnly = false
    /// The part of the title a filter found, on `search-match`.
    package var titleMatch: Range<String.Index>?
    /// Title in mono, as branch names are.
    package var monoTitle = false
    /// Makes the view of the left column in place of an icon or glyph, such as a project's status
    /// dot or a file's type icon.
    package var makeLeading: (() -> NSView)?
    /// Makes what the row shows over its whole width in place of the icon, title and right columns, such as a
    /// workspace's row of the sidebar; the ✓ column stays, and VoiceOver reads ``title``.
    package var makeContent: (() -> any MenuRowContent)?
    /// A status dot right after the title, as on a tab.
    package var titleDot: DotStyle?
    /// A status at the far right, its word, when it says one, before its dot: an agent's in Send to.
    package var status: (word: String?, dot: DotStyle)?
    /// Small muted text after the title and its dot: `3 panes`, a file's copy.
    package var detail: String?
    /// ``detail`` in mono, as copy names are.
    package var monoDetail = false
    /// A second line under the title, in caption `text-muted` (`text-body` while lit).
    ///
    /// It says what the row means, such as `Own copy and branch — merge when it's done`; the row grows to hold it.
    package var subtitle: String?
    /// The current one of a list, such as the active tab: drawn as the others, as every menu marks only the
    /// row under the pointer; ↑↓ start from it, ↵ picks it while nothing is lit, VoiceOver reads it selected.
    package var isCurrent = false
    /// Colour of an enabled title in place of the primary text colour, such as the body colour of
    /// All N sessions….
    package var titleColor: RGBA?
    /// A key that picks the item while the menu is open, such as `1`.
    package var accessKey: Character?
    /// A shortcut that picks the item while the menu is open, such as ⌘2; without it the shortcut
    /// closes the menu and runs as usual.
    package var commandKey: Shortcut?
    /// Runs after the menu closed.
    package var action: (() -> Void)?
    /// Makes a menu that opens beside this one, level with the item, where
    /// ``PopupMenu/submenuPlacement`` says, instead of running ``action``; this menu stays open with the item
    /// highlighted, and a pick in the submenu closes both.
    ///
    /// The submenu has a window of its own (``SubmenuPanel``), so it may reach past the window's edge.
    /// A click, ↩, → or, unless ``PopupMenu/opensSubmenusOnHover`` is off, the pointer resting on the item
    /// opens it; a second click keeps it. After a click or a key the keys go to the submenu; after the
    /// pointer they stay with this menu, where ↩ on the item closes the submenu again. Esc and ← close only the submenu; a click outside both menus, or
    /// the window resizing or changing screen, closes both.
    package var submenu: (() -> PopupMenu)?
    /// Picked in a submenu, closes only the submenu and leaves the menu it opened from open, its stars
    /// read again: Add to favourites in a branch's actions.
    package var keepsParentMenuOpen = false
    /// Runs instead of ``action`` when the item is picked with ⇧ held (⇧↩ or ⇧-click); without it
    /// ⇧ picks as usual.
    package var shiftAction: (() -> Void)?

    /// Creates an item that runs `action`.
    package init(
        _ title: String,
        icon: Icon? = nil,
        glyph: String? = nil,
        key: String? = nil,
        hint: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.icon = icon
        self.glyph = glyph
        self.key = key
        self.hint = hint
        self.action = action
    }
}

/// The star of a menu row (``MenuItem/star``).
package struct MenuStar {
    /// What the icon column of a row with a star shows.
    enum Mark: Equatable {
        /// The item's own icon.
        case icon
        /// An outline star under the pointer, offering to star the row.
        case offer
        /// A filled star: the row is on.
        case starred
        /// An outline tag: the current branch.
        case current
        /// A filled tag: the current branch, starred.
        case currentStarred
    }

    /// Whether the star is on; asked again whenever a star of the menu was clicked, as one branch
    /// can show in Recent and in Local.
    package var isOn: () -> Bool
    /// Whether the row is the current branch, marked with a tag in place of the item's icon.
    package var isCurrent: Bool
    /// Puts the star on or takes it off.
    package var toggle: () -> Void

    package init(isOn: @escaping () -> Bool, isCurrent: Bool, toggle: @escaping () -> Void) {
        self.isOn = isOn
        self.isCurrent = isCurrent
        self.toggle = toggle
    }

    /// The mark of a row whose star is `isOn`, while `offers` says the pointer or the keyboard is on it.
    static func mark(isOn: Bool, isCurrent: Bool, offers: Bool) -> Mark {
        switch (isOn, isCurrent) {
        case (true, true): .currentStarred
        case (true, false): .starred
        case (false, _) where offers: .offer
        case (false, true): .current
        case (false, false): .icon
        }
    }
}

/// A row of a ``PopupMenu``.
package enum MenuEntry {
    case item(MenuItem)
    case divider
    /// Caps label with an optional glyph and mono name on the right: `TAB ✻ fix-reattach`.
    case header(
        String,
        trailingGlyph: String? = nil,
        glyphColor: RGBA = Theme.Color.textMuted,
        trailingIcon: Icon? = nil,
        trailing: String? = nil
    )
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

    private var entries: [MenuEntry]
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
        self.entries = entries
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
        let available = host.bounds.height - DesignTokens.Space.s16 * 2
        let height = min(contentHeight, available)
        var origin: NSPoint
        switch placement {
        case .belowLeading:
            let rect = host.convert(anchor ?? .zero, from: nil)
            origin = NSPoint(x: rect.minX, y: rect.maxY + MenuMetrics.anchorGap)
        case .belowTrailing:
            let rect = host.convert(anchor ?? .zero, from: nil)
            origin = NSPoint(x: rect.maxX - menuWidth, y: rect.maxY + MenuMetrics.anchorGap)
        case .aboveLeading:
            let rect = host.convert(anchor ?? .zero, from: nil)
            origin = NSPoint(x: rect.minX, y: rect.minY - MenuMetrics.anchorGap - height)
        case .aboveTrailing:
            let rect = host.convert(anchor ?? .zero, from: nil)
            origin = NSPoint(x: rect.maxX - menuWidth, y: rect.minY - MenuMetrics.splitGap - height)
        case .at(let point):
            origin = host.convert(point, from: nil)
        }
        present(in: host, at: origin, height: height) { [weak self] in self?.close() }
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
        let visible = visibleEntries(query: query)
        for index in visible {
            switch entries[index] {
            case .item(var item):
                if !query.isEmpty { item.isCollapsed = false }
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

    /// The entries shown, top to bottom: while searching, the matching items and the groups and
    /// folders they sit in; otherwise every entry outside a folded group but the search-only ones.
    private func visibleEntries(query: String) -> [Int] {
        let parents = foldingParents()
        guard !query.isEmpty else {
            return entries.indices.filter { !parents[$0].contains(where: isCollapsed) && !isSearchOnly($0) }
        }
        let matches = searchMatches(query, parents: parents)
        return entries.indices.filter { matches.contains($0) }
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
        if let row = made[entryIndex] as? MenuRowView, row.item.isCollapsed == item.isCollapsed { return row }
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

    /// The entries a search shows: matching rows and every group and folder they sit in.
    private func searchMatches(_ query: String, parents: [[Int]]) -> Set<Int> {
        var matches = Set<Int>()
        for (index, entry) in entries.enumerated() {
            guard case .item(let item) = entry, !item.isCollapsible,
                (item.searchText ?? item.title).localizedCaseInsensitiveContains(query)
            else { continue }
            matches.insert(index)
            matches.formUnion(parents[index])
        }
        return matches
    }

    /// For each entry, the foldable rows it is nested under: earlier rows with a smaller indent,
    /// back to the last divider or header.
    private func foldingParents() -> [[Int]] {
        var result: [[Int]] = []
        var open: [(index: Int, indent: CGFloat)] = []
        for (index, entry) in entries.enumerated() {
            guard case .item(let item) = entry else {
                open = []
                result.append([])
                continue
            }
            while let last = open.last, last.indent >= item.indent { open.removeLast() }
            result.append(open.map(\.index))
            if item.isCollapsible { open.append((index, item.indent)) }
        }
        return result
    }

    private func isCollapsed(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.isCollapsed
    }

    private func isCollapsible(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.isCollapsible
    }

    private func isSearchOnly(_ index: Int) -> Bool {
        guard case .item(let item) = entries[index] else { return false }
        return item.isSearchOnly
    }

    /// Folds or unfolds a group, keeping it highlighted and the menu's top where it is.
    private func toggle(_ index: Int) {
        guard case .item(var item) = entries[index] else { return }
        // Rows below move or hide, its row among them.
        openSubmenu?.close()
        item.isCollapsed.toggle()
        entries[index] = .item(item)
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
        let oldKeys = entryKeys()
        let foldable = Set(entries.indices.filter(isCollapsible).map { oldKeys[$0] })
        let folded = Set(entries.indices.filter(isCollapsed).map { oldKeys[$0] })
        let highlightedKey = highlighted.flatMap { $0 < rows.count ? oldKeys[rows[$0].entryIndex] : nil }
        let submenuKey = openSubmenu?.ownerRow.map { oldKeys[$0.entryIndex] }
        entries = newEntries
        let keys = entryKeys()
        for index in entries.indices {
            guard case .item(var item) = entries[index], foldable.contains(keys[index]) else { continue }
            item.isCollapsed = folded.contains(keys[index])
            entries[index] = .item(item)
        }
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
        openSubmenu.refreshAsSubmenu(make().entries)
    }

    /// ``refresh(_:)`` of a submenu, whose window keeps its size: rows of another height close it instead.
    private func refreshAsSubmenu(_ newEntries: [MenuEntry]) {
        let height = contentHeight
        refresh(newEntries)
        if contentHeight != height { close() }
    }

    /// What finds each entry again in other entries: the titles of the groups and folders it sits in, then
    /// its own; empty for a divider or header.
    private func entryKeys() -> [[String]] {
        let titles = entries.map { entry -> String? in
            guard case .item(let item) = entry else { return nil }
            return item.searchText ?? item.title
        }
        return zip(titles, foldingParents()).map { title, parents in
            title.map { parents.compactMap { titles[$0] } + [$0] } ?? []
        }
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
        if item.isCollapsible {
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

package protocol MenuRowContent: NSView {
    func show(isLit: Bool)
}

/// One clickable row of a menu.
final class MenuRowView: Surface {
    let item: MenuItem
    /// Where the item sits in the menu's entries.
    let entryIndex: Int
    var onHover: (() -> Void)?
    /// Called on a click, with whether ⇧ was held.
    var onPick: ((Bool) -> Void)?
    /// Called after a click on the row's star toggled it.
    var onStarToggle: (() -> Void)?
    var isHighlighted = false {
        didSet {
            background = isLit ? Theme.Color.surfaceSelected : nil
            subtitle?.color = isLit ? Theme.Color.textBody : Theme.Color.textMuted
            showStar()
            content?.show(isLit: isLit)
        }
    }
    /// Whether the row shows the selected fill: only while highlighted, under the pointer or the keys; a
    /// choice's current value has its ✓ instead.
    var isLit: Bool { isHighlighted }
    private let disclosure: IconView?
    private let iconView: NSView?
    private let title: TextLabel
    private let titleDot: StatusDotView?
    private let statusWord: TextLabel?
    private let statusDot: StatusDotView?
    private let detail: TextLabel?
    private let note: TextLabel?
    private let tagView: MenuTagView?
    private let more: TextLabel?
    private let tick: TextLabel?
    private let subtitle: TextLabel?
    private let content: (any MenuRowContent)?
    /// The tooltip over the star.
    private var starTip = ""
    private var starTipTag: NSView.ToolTipTag?

    init(item: MenuItem, entryIndex: Int) {
        self.item = item
        self.entryIndex = entryIndex
        // A disabled row is one colour from icon to shortcut, so it reads as one thing that cannot run.
        let disabled = item.isEnabled ? nil : item.disabledColor ?? Theme.Color.textDisabled
        disclosure =
            item.showsDisclosure
            ? IconView(
                item.isCollapsed ? .chevronRight : .chevronDown,
                size: MenuMetrics.icon,
                color: disabled ?? Theme.Color.textMuted
            )
            : nil
        let foreground =
            disabled ?? (item.isDestructive ? Theme.Color.statusError : item.titleColor ?? Theme.Color.textPrimary)
        let iconColor = disabled ?? (item.isDestructive ? Theme.Color.statusError : item.iconColor)
        if let makeLeading = item.makeLeading {
            iconView = makeLeading()
        } else if let icon = item.icon {
            iconView = IconView(icon, size: MenuMetrics.icon, color: iconColor)
        } else if let glyph = item.glyph {
            let label = TextLabel(marked: glyph, font: Typography.glyph, color: iconColor)
            label.alignment = .center
            iconView = label
        } else {
            iconView = nil
        }
        let font: NSFont =
            item.monoTitle
            ? Typography.monoRow
            : (item.isGroup
                ? DesignTokens.Text.bodySemibold.nsFont : DesignTokens.Text.body.nsFont)
        title = TextLabel(item.title, font: font, color: foreground)
        if let count = item.titleCount {
            let text = NSMutableAttributedString(
                string: item.title + " ",
                attributes: [.font: font, .foregroundColor: foreground.nsColor]
            )
            text.append(
                NSAttributedString(
                    string: count.text,
                    attributes: [
                        .font: DesignTokens.Text.monoSmall.nsFont,
                        .foregroundColor: (disabled ?? count.color).nsColor,
                    ]
                )
            )
            title.attributedStringValue = text
        } else if let match = item.titleMatch {
            let text = NSMutableAttributedString(
                string: item.title,
                attributes: [.font: font, .foregroundColor: foreground.nsColor]
            )
            text.addAttribute(
                .backgroundColor,
                value: Theme.Color.searchMatch.nsColor,
                range: NSRange(match, in: item.title)
            )
            title.attributedStringValue = text
        }
        titleDot = item.titleDot.map { StatusDotView($0, diameter: Metrics.dotMedium) }
        let quiet = disabled ?? Theme.Color.textMuted
        statusWord = item.status?.word.map { TextLabel($0, style: DesignTokens.Text.small, color: quiet) }
        statusDot = item.status.map { StatusDotView($0.dot, diameter: Metrics.dotMedium) }
        detail = item.detail.map {
            TextLabel(
                $0,
                style: item.monoDetail ? DesignTokens.Text.monoSmall : DesignTokens.Text.caption,
                color: quiet
            )
        }
        let noteText = item.key ?? item.note
        note = noteText.map {
            TextLabel(
                $0,
                style: DesignTokens.Text.monoSmall,
                color: item.key != nil ? quiet : disabled ?? item.noteColor
            )
        }
        if item.key == nil, disabled == nil, let runs = item.noteRuns { note?.attributedStringValue = runs }
        tagView = item.tag.map { MenuTagView($0, color: disabled ?? Theme.Color.textMuted) }
        more =
            item.showsMore
            ? TextLabel("›", style: DesignTokens.Text.body, color: disabled ?? Theme.Color.textMuted) : nil
        subtitle = item.subtitle.map {
            TextLabel($0, style: DesignTokens.Text.caption, color: disabled ?? Theme.Color.textMuted)
        }
        tick = item.tick.map { MenuTick.label($0, color: disabled ?? Theme.Color.textBody) }
        content = item.makeContent?()
        super.init(cornerRadius: DesignTokens.Radius.sm)
        toolTip = item.hint
        let columns: [NSView?] =
            content.map { [tick, $0] }
            ?? [
                disclosure, iconView, title, titleDot, statusWord, statusDot, detail, note, tagView, more, tick,
                subtitle,
            ]
        columns.compactMap(\.self).forEach(addSubview)
        background = isLit ? Theme.Color.surfaceSelected : nil
        showsPointingHand = item.isEnabled
        showStar()
    }

    /// The icon column of a row with a star: its star or current-branch tag, or the star offered under
    /// the pointer; otherwise the item's icon.
    func showStar() {
        guard let star = item.star, let icon = iconView as? IconView else { return }
        let isOn = star.isOn()
        let accent = item.isEnabled ? Theme.Color.accentText : Theme.Color.textDisabled
        icon.fill = nil
        switch MenuStar.mark(isOn: isOn, isCurrent: star.isCurrent, offers: isHighlighted && item.isEnabled) {
        case .icon:
            icon.icon = item.icon ?? .star
            icon.color = item.isEnabled ? item.iconColor : Theme.Color.textDisabled
        case .offer:
            icon.icon = .star
            icon.color = Theme.Color.textBody
        case .starred:
            icon.icon = .star
            icon.color = accent
            icon.fill = accent
        case .current:
            icon.icon = .currentBranch
            icon.color = accent
        case .currentStarred:
            icon.icon = .currentBranchFavourite
            icon.color = accent
        }
        starTip = isOn ? "Remove from favourites" : "Add to favourites"
    }

    /// Where a click toggles the star: the icon column, a little wider, the row's full height.
    private var starArea: NSRect? {
        guard item.star != nil, item.isEnabled, let iconView else { return nil }
        let slack = DesignTokens.Space.s4
        return NSRect(
            x: iconView.frame.minX - slack,
            y: 0,
            width: iconView.frame.width + slack * 2,
            height: bounds.height
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The height of the row of `item`: taller with a second line.
    static func height(of item: MenuItem) -> CGFloat {
        item.subtitle == nil ? Metrics.menuRowHeight : MenuMetrics.twoLineRowHeight
    }

    override func layout() {
        super.layout()
        if let content { layOut(content) } else { layOutColumns() }
    }

    private func layOut(_ content: any MenuRowContent) {
        if let tick { place(tick, x: MenuTick.left, height: bounds.height, width: MenuTick.column) }
        content.frame = bounds
        // The content sets its tooltip in its layout, and the pointer is over the row, not over it.
        content.layoutSubtreeIfNeeded()
        toolTip = content.toolTip ?? item.hint
    }

    private func layOutColumns() {
        // A row with a second line keeps the rest on the title's line at its top.
        let top = subtitle == nil ? 0 : MenuMetrics.twoLineTop
        let height = subtitle == nil ? bounds.height : MenuMetrics.twoLineTitle
        var x = DesignTokens.Space.s8 + item.indent
        if let tick {
            place(tick, x: x, top: top, height: height, width: MenuTick.column)
            x += MenuTick.column + DesignTokens.Space.s8
        }
        if let disclosure {
            let side = MenuMetrics.iconColumn
            disclosure.frame = NSRect(x: x, y: top + (height - side) / 2, width: side, height: side)
            x += side + (iconView == nil ? DesignTokens.Space.s8 : MenuMetrics.disclosureGap)
        }
        if let iconView {
            let side = MenuMetrics.iconColumn
            iconView.frame = NSRect(x: x, y: top + (height - side) / 2, width: side, height: side)
            if let label = iconView as? TextLabel {
                let labelHeight = label.fittingSize.height
                label.frame = NSRect(x: x, y: top + (height - labelHeight) / 2, width: side, height: labelHeight)
            }
        }
        if iconView != nil { x += MenuMetrics.iconColumn + DesignTokens.Space.s8 }
        var right = bounds.width - DesignTokens.Space.s8
        if let more {
            place(more, x: right - MenuMetrics.moreColumn, top: top, height: height, width: MenuMetrics.moreColumn)
            right -= MenuMetrics.moreColumn + DesignTokens.Space.s8
        }
        right = layoutStatus(right: right, top: top, height: height)
        if let note {
            // A long note gives way to a title up to half the row: `Delete  checked out in a wor…`, not `De…`.
            let titleRoom = max(MenuMetrics.titleReserve, min(title.fittingWidth, (right - x) / 2))
            let width = min(note.fittingWidth, max(0, right - x - titleRoom - DesignTokens.Space.s8))
            place(note, x: right - width, top: top, height: height, width: width)
            right -= width + DesignTokens.Space.s8
        }
        if let tagView {
            let width = tagView.fittingSize.width
            tagView.frame = NSRect(
                x: right - width,
                y: top + ((height - MenuMetrics.tagHeight) / 2).rounded(),
                width: width,
                height: MenuMetrics.tagHeight
            )
            right -= width + DesignTokens.Space.s8
        }
        layoutTitle(from: x, to: right, top: top, height: height)
        if let subtitle {
            let width = max(0, bounds.width - DesignTokens.Space.s8 - x)
            subtitle.frame = NSRect(
                x: x,
                y: top + height + MenuMetrics.twoLineGap,
                width: width,
                height: MenuMetrics.twoLineSubtitle
            )
        }
        if let starTipTag { removeToolTip(starTipTag) }
        starTipTag = starArea.map { addToolTip($0, owner: self, userData: nil) }
    }

    /// Lays out the status at the far right, its word before its dot.
    ///
    /// - Returns: Where the room left of it ends.
    private func layoutStatus(right: CGFloat, top: CGFloat, height: CGFloat) -> CGFloat {
        guard let statusDot else { return right }
        let side = Metrics.dotMedium
        statusDot.frame = NSRect(x: right - side, y: top + (height - side) / 2, width: side, height: side)
        let left = right - side - DesignTokens.Space.s6
        guard let statusWord else { return left - DesignTokens.Space.s2 }
        let width = statusWord.fittingWidth
        place(statusWord, x: left - width, top: top, height: height, width: width)
        return left - width - DesignTokens.Space.s8
    }

    /// The title, then its dot and detail right after it; a long title gives way to them.
    private func layoutTitle(from start: CGFloat, to right: CGFloat, top: CGFloat, height: CGFloat) {
        let gap = DesignTokens.Space.s8
        let dotRoom = titleDot == nil ? 0 : gap + Metrics.dotMedium
        let detailRoom = detail.map { gap + $0.fittingWidth } ?? 0
        guard dotRoom + detailRoom > 0 else {
            place(title, x: start, top: top, height: height, width: max(0, right - start))
            return
        }
        let titleWidth = min(title.fittingWidth, max(0, right - start - dotRoom - detailRoom))
        place(title, x: start, top: top, height: height, width: titleWidth)
        var x = start + titleWidth
        if let titleDot {
            x += gap
            titleDot.frame = NSRect(
                x: x,
                y: top + (height - Metrics.dotMedium) / 2,
                width: Metrics.dotMedium,
                height: Metrics.dotMedium
            )
            x += Metrics.dotMedium
        }
        if let detail {
            x += gap
            place(detail, x: x, top: top, height: height, width: min(detail.fittingWidth, max(0, right - x)))
        }
    }

    override func updateTrackingAreas() {
        resetTrackingArea([.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect])
        super.updateTrackingAreas()
    }

    // The click catcher under the menu shows the arrow over the whole window, and overlapping cursor
    // rects leave the winner undefined; a cursor update goes to the view on top, which is the row.
    override func cursorUpdate(with event: NSEvent) {
        (item.isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseEntered(with event: NSEvent) {
        if item.isEnabled { onHover?() }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        if let star = item.star, starArea?.contains(point) == true {
            star.toggle()
            onStarToggle?()
            return
        }
        onPick?(event.modifierFlags.contains(.shift))
    }

    override func mouseDown(with event: NSEvent) {}

    // A submenu's window never becomes key: its rows take the first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }

    override func accessibilityLabel() -> String? { item.title }

    override func isAccessibilityEnabled() -> Bool { item.isEnabled }

    /// The current tab or branch of a list, which the menu shows highlighted as it opens, or a ticked row.
    override func isAccessibilitySelected() -> Bool { item.isCurrent || item.tick == true }

    /// Picks the item as a click without ⇧ does.
    override func accessibilityPerformPress() -> Bool {
        guard item.isEnabled, let onPick else { return false }
        onPick(false)
        return true
    }
}

extension MenuRowView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        starTip
    }
}

/// The grey tag of a menu row (``MenuItem/tag``).
private final class MenuTagView: Surface {
    private let label: TextLabel

    init(_ text: String, color: RGBA) {
        label = TextLabel(text, style: DesignTokens.Text.caption, color: color)
        super.init(background: Theme.Color.borderDivider, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: label.fittingWidth + MenuMetrics.tagPadding * 2, height: MenuMetrics.tagHeight)
    }

    override func layout() {
        super.layout()
        place(label, x: MenuMetrics.tagPadding, height: bounds.height, width: label.fittingWidth)
    }
}

/// The ✓ of the current choice in a menu or list: caption `text-body` centred in a column as wide as an icon's, 8 in
/// from the row's left; the other rows keep the column empty, so their titles stay in one column.
enum MenuTick {
    static let left = DesignTokens.Space.s8
    static let column: CGFloat = 16

    /// The ✓ when `isOn`, an empty column otherwise.
    static func label(_ isOn: Bool, color: RGBA = Theme.Color.textBody) -> TextLabel {
        let tick = TextLabel(isOn ? "✓" : "", style: DesignTokens.Text.caption, color: color)
        tick.alignment = .center
        return tick
    }
}

/// The line between groups of a menu: `border-divider`, `height: 1px; margin: 5px 4px`.
enum MenuDivider {
    static let inset: CGFloat = DesignTokens.Space.s4
    static let margin: CGFloat = DesignTokens.Space.s5
    /// The room it takes in the list, its margins included.
    static var height: CGFloat { margin * 2 + 1 }

    static func view() -> Surface {
        Surface(background: Theme.Color.borderDivider)
    }

    /// The line's frame in a list `width` wide, its room starting at `top`.
    static func frame(top: CGFloat, width: CGFloat) -> NSRect {
        NSRect(x: inset, y: top + margin, width: width - inset * 2, height: 1)
    }
}

/// The caps header of a menu.
final class MenuHeaderView: FlippedView {
    private let title: TextLabel
    private let glyph: TextLabel?
    private let icon: IconView?
    private let trailing: TextLabel?

    init(title: String, glyph: String?, glyphColor: RGBA, icon: Icon?, trailing: String?) {
        self.title = TextLabel(title, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
        self.glyph = glyph.map { TextLabel(marked: $0, style: DesignTokens.Text.body, color: glyphColor) }
        self.icon = icon.map { IconView($0, size: MenuMetrics.headerIcon, color: Theme.Color.statusRemote) }
        self.trailing = trailing.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody) }
        super.init(frame: .zero)
        [self.title, self.glyph, self.icon, self.trailing].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.width - DesignTokens.Space.s8
        if let trailing {
            // A long name, such as a tab's first prompt, ends in "…" before it reaches the caps.
            var others = DesignTokens.Space.s8 + title.fittingWidth + DesignTokens.Space.s8
            if icon != nil { others += MenuMetrics.headerIcon + DesignTokens.Space.s6 }
            if let glyph { others += glyph.fittingWidth + DesignTokens.Space.s6 }
            let width = min(trailing.fittingWidth, max(0, right - others))
            place(trailing, x: right - width, height: height, width: width)
            right -= width + DesignTokens.Space.s6
        }
        if let icon {
            let side = MenuMetrics.headerIcon
            icon.frame = NSRect(x: right - side, y: (height - side) / 2, width: side, height: side)
            right -= side + DesignTokens.Space.s6
        }
        if let glyph {
            let width = glyph.fittingWidth
            place(glyph, x: right - width, height: height, width: width)
            right -= width + DesignTokens.Space.s6
        }
        place(title, x: DesignTokens.Space.s8, height: height, width: max(0, right - DesignTokens.Space.s8))
    }
}

/// The key hint line at the bottom of a menu, under a divider that reaches the menu's edges.
private final class MenuHintLine: Surface {
    private let line: KeyHintLine

    init(_ hints: [KeyHint]) {
        line = KeyHintLine(hints)
        super.init(background: nil)
        dividers = [.top]
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width the line needs between its paddings.
    var fittingWidth: CGFloat { ceil(line.fittingWidth + MenuMetrics.hintsPadding * 2) }

    override func layout() {
        super.layout()
        let padding = MenuMetrics.hintsPadding
        place(line, x: padding, height: bounds.height, width: max(0, bounds.width - padding * 2))
    }
}
