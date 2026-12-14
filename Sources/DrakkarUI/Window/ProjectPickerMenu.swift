import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the project picker.
private enum PickerMetrics {
    static let width = Scale.length(400)
    /// The scrolling list under Open folder…: about nine rows.
    static let listMaxHeight = Scale.length(402)
    /// Search row: 32 tall, 14-point icon, 8 between icon and field.
    static let searchHeight = Scale.length(32)
    static let searchIcon: CGFloat = 14
    /// Section header (OPEN PROJECTS) and Welcome group row (folder, name).
    static let headerHeight: CGFloat = DesignTokens.Space.s28
    static let groupHeight: CGFloat = DesignTokens.Space.s24
    static let groupIcon: CGFloat = 13
    /// A project row: 40 tall, 26-point tile, 10 between columns; 22 in from the left inside a group.
    static let rowHeight = Scale.length(40)
    static let tile = Scale.length(26)
    static let columnGap: CGFloat = DesignTokens.Space.s10
    static let groupedLeft = Scale.length(22)
    /// The ✓ column at the left of every row, before the tile.
    static let checkColumn: CGFloat = 14
    /// `min-width` of the age of a recent project.
    static let whenMinWidth = Scale.length(22)
    /// Between a project's name and the label of its server.
    static let labelGap: CGFloat = DesignTokens.Space.s6
    /// The `window 2` tag: `padding: 0 6px`, 4-point corners.
    static let tagPadding: CGFloat = DesignTokens.Space.s6
    /// Divider: `height: 1px; margin: 5px 4px`.
    static let dividerMargin = Scale.length(5)
    static let dividerInset: CGFloat = DesignTokens.Space.s4
    /// Nothing found: `padding: 14px 8px 12px; gap: 4px`.
    static let emptyTop = Scale.length(14)
    static let emptyBottom: CGFloat = DesignTokens.Space.s12
    static let emptyGap: CGFloat = DesignTokens.Space.s4
    /// Letters on the tile: mono 11, weight 500.
    static let tileFont = TextStyle(
        family: DesignTokens.Font.mono,
        size: DesignTokens.Text.monoSmall.size,
        lineHeight: DesignTokens.Text.monoSmall.lineHeight,
        weight: 500,
        tracking: 0
    )
}

private enum PickerKey {
    static let escape: UInt16 = 53
}

/// The project picker under "+" in the title bar: search, Open folder…, the projects open in
/// every window and the rest of the Welcome list.
///
/// Search and Open folder… stay put; the two sections scroll, and the header of the section in
/// view sticks to the top of the list.
final class ProjectPickerMenu: Surface, OverlayMenu {
    /// Open folder…: the macOS folder panel.
    var onOpenFolder: (() -> Void)?
    /// Open folder on a server…: the folder picker over the servers; `nil` hides the row.
    private let onOpenOnServer: (() -> Void)?
    private let openOnServer: MenuRowView?
    /// A project of OPEN PROJECTS, by root.
    var onShowOpen: ((URL) -> Void)?
    /// A project of RECENT PROJECTS, by root.
    var onOpenRecent: ((URL) -> Void)?
    /// The menu of a project's row on its right click, by root; `nil` gives the rows none.
    var rowMenu: ((URL) -> [MenuEntry])?
    /// Saves the name typed in a row's name field, by root.
    var onRename: ((URL, String) -> Void)?

    private var list: ProjectPickerList
    /// The server of a project that lives only on servers, by its root: its row names it.
    private let serverOf: (URL) -> MachinePlace?
    private let searchIcon = IconView(.search, size: PickerMetrics.searchIcon, color: Theme.Color.textMuted)
    private let searchField = NSTextField()
    private let clearHint = KeyHintLine([KeyHint("Esc", "clear")])
    private let openFolder: MenuRowView
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let listArea = FlippedView()
    private let scrollView = PickerScrollView()
    private let content = FlippedView()
    private let sticky = StickyHeader()
    /// Section headers in the list, by their top in the list.
    private var headers: [(title: String, top: CGFloat)] = []
    /// The project rows, by normalized root.
    private var rows: [String: PickerRowView] = [:]
    /// Rows the arrow keys move through, Open folder… first.
    private var targets: [(row: any PickerHighlightable, pick: () -> Void)] = []
    private var highlighted: Int?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?

    init(
        list: ProjectPickerList,
        openOnServer: (() -> Void)? = nil,
        serverOf: @escaping (URL) -> MachinePlace? = { _ in nil }
    ) {
        self.list = list
        self.serverOf = serverOf
        var folderItem = MenuItem("Open folder…", icon: .folder)
        folderItem.iconColor = Theme.Color.textBody
        openFolder = MenuRowView(item: folderItem, entryIndex: 0)
        onOpenOnServer = openOnServer
        self.openOnServer = openOnServer.map { _ in
            var item = MenuItem("Open folder on a server…", icon: .server)
            item.iconColor = Theme.Color.textBody
            return MenuRowView(item: item, entryIndex: 1)
        }
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Search projects",
            attributes: [.foregroundColor: Theme.Color.textMuted.nsColor, .font: DesignTokens.Text.body.nsFont]
        )
        searchField.font = DesignTokens.Text.body.nsFont
        searchField.textColor = Theme.Color.textPrimary.nsColor
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(submit)
        clearHint.isHidden = true
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.documentView = content
        let side = DesignTokens.Space.s6 - borderWidth
        scrollView.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        scrollView.onScroll = { [weak self] in self?.updateSticky() }
        listArea.clipsToBounds = true
        [scrollView, sticky].forEach(listArea.addSubview)
        [searchIcon, searchField, clearHint, openFolder, divider, listArea].forEach(addSubview)
        openFolder.onHover = { [weak self] in self?.highlight(0) }
        openFolder.onPick = { [weak self] _ in self?.targets.first?.pick() }
        if let row = self.openOnServer {
            addSubview(row)
            row.onHover = { [weak self] in self?.highlight(1) }
            row.onPick = { [weak self] _ in self?.targets[1].pick() }
        }
        build(query: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the menu under `anchor`, left edges aligned.
    ///
    /// - Parameters:
    ///   - window: The window to show it in.
    ///   - anchor: Where the menu hangs from, in window coordinates.
    ///   - onClose: Runs when the menu closes for any reason, before a row's action.
    func show(in window: NSWindow, anchor: NSRect, onClose: (() -> Void)? = nil) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        let rect = host.convert(anchor, from: nil)
        let x = max(
            DesignTokens.Space.s8,
            min(rect.minX, host.bounds.width - PickerMetrics.width - DesignTokens.Space.s8)
        )
        frame = NSRect(x: x, y: rect.maxY, width: PickerMetrics.width, height: 0)
        fitHeight()
        host.present(
            self,
            scrim: false,
            dismissOnOutsideClick: { [weak self] in self?.close() },
            focus: searchField
        )
    }

    /// Closes the menu without choosing.
    func close() {
        guard let host else { return }
        self.host = nil
        host.dismiss(self)
        onClose?()
        onClose = nil
    }

    // MARK: - Rows

    /// Search row, Open folder… and the divider under it.
    private var fixedHeight: CGFloat {
        PickerMetrics.searchHeight + Metrics.menuRowHeight * (openOnServer == nil ? 1 : 2)
            + PickerMetrics.dividerMargin * 2 + 1
    }

    /// Fills the list with the projects matching `query`.
    private func build(query: String) {
        content.subviews.forEach { $0.removeFromSuperview() }
        rows = [:]
        headers = []
        targets = [(openFolder, { [weak self] in self?.pick { $0.onOpenFolder?() } })]
        if let openOnServer {
            targets.append((openOnServer, { [weak self] in self?.pick { $0.onOpenOnServer?() } }))
            openOnServer.isHighlighted = false
        }
        highlighted = nil
        openFolder.isHighlighted = false
        let shown = list.filtered(by: query)
        let width = PickerMetrics.width - DesignTokens.Space.s6 * 2
        // The rows grow with the list's width: it takes it before they come, or the first build doubles them.
        content.frame.size.width = width
        var y: CGFloat = 0
        if shown.isEmpty {
            y = addEmpty(query: query, width: width)
        } else {
            y = addOpen(shown.open, width: width, top: y)
            y = addRecent(shown.recent, width: width, top: y, divided: !shown.open.isEmpty)
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: y)
        scrollView.tile()
        clearHint.isHidden = query.isEmpty
        if host != nil { fitHeight() }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        // A search picks its best row at once: ↵ opens it.
        let fixedRows = openOnServer == nil ? 1 : 2
        if !query.isEmpty, targets.count > fixedRows { highlight(fixedRows) }
        needsLayout = true
    }

    private func addOpen(_ projects: [PickerOpenProject], width: CGFloat, top: CGFloat) -> CGFloat {
        guard !projects.isEmpty else { return top }
        var y = addHeader("OPEN PROJECTS", width: width, top: top)
        for entry in projects {
            let row = PickerRowView(open: entry, server: serverOf(entry.project.root))
            let root = entry.project.root
            y = addRow(row, root: root, width: width, top: y) { $0.onShowOpen?(root) }
        }
        return y
    }

    private func addRecent(
        _ projects: [PickerRecentProject],
        width: CGFloat,
        top: CGFloat,
        divided: Bool
    ) -> CGFloat {
        guard !projects.isEmpty else { return top }
        var y = top
        if divided {
            let line = Surface(background: Theme.Color.borderDivider)
            let inset = PickerMetrics.dividerInset
            line.frame = NSRect(x: inset, y: y + PickerMetrics.dividerMargin, width: width - inset * 2, height: 1)
            line.autoresizingMask = .width
            content.addSubview(line)
            y += PickerMetrics.dividerMargin * 2 + 1
        }
        y = addHeader("RECENT PROJECTS", width: width, top: y)
        var group: String?
        for entry in projects {
            if let name = entry.group, name != group {
                let row = PickerGroupView(name: name)
                row.frame = NSRect(x: 0, y: y, width: width, height: PickerMetrics.groupHeight)
                row.autoresizingMask = .width
                content.addSubview(row)
                y += PickerMetrics.groupHeight
            }
            group = entry.group
            let row = PickerRowView(recent: entry, server: serverOf(entry.project.root))
            let root = entry.project.root
            y = addRow(row, root: root, width: width, top: y) { $0.onOpenRecent?(root) }
        }
        return y
    }

    private func addHeader(_ title: String, width: CGFloat, top: CGFloat) -> CGFloat {
        let header = MenuHeaderView(
            title: title,
            glyph: nil,
            glyphColor: Theme.Color.textMuted,
            icon: nil,
            trailing: nil
        )
        header.frame = NSRect(x: 0, y: top, width: width, height: PickerMetrics.headerHeight)
        header.autoresizingMask = .width
        content.addSubview(header)
        headers.append((title, top))
        return top + PickerMetrics.headerHeight
    }

    private func addRow(
        _ row: PickerRowView,
        root: URL,
        width: CGFloat,
        top: CGFloat,
        action: @escaping (ProjectPickerMenu) -> Void
    ) -> CGFloat {
        row.frame = NSRect(x: 0, y: top, width: width, height: PickerMetrics.rowHeight)
        row.autoresizingMask = .width
        content.addSubview(row)
        let index = targets.count
        targets.append((row, { [weak self] in self?.pick(action) }))
        row.onHover = { [weak self] in self?.highlight(index) }
        row.onPick = { [weak self] in self?.targets[index].pick() }
        row.onMenu = { [weak self, weak row] event in
            guard let row else { return }
            self?.showMenu(of: root, row: row, at: event.locationInWindow)
        }
        rows[PathKey.normalized(root)] = row
        return top + PickerMetrics.rowHeight
    }

    // MARK: - Row menu

    /// Shows the menu of the row of `root` at `point` in window coordinates; the picker stays open under it.
    private func showMenu(of root: URL, row: PickerRowView, at point: NSPoint) {
        guard let rowMenu, let window else { return }
        let entries = rowMenu(root)
        guard !entries.isEmpty else { return }
        row.menuOpen = true
        let menu = PopupMenu(entries, width: ProjectRowMenu.width)
        menu.show(in: window, anchor: nil, placement: .at(point), keeping: self) { [weak row] in row?.menuOpen = false }
    }

    /// Fills the list anew from `list`, as the search left it: a row the menu removed or renamed shows so.
    func reload(_ list: ProjectPickerList) {
        self.list = list
        build(query: searchField.stringValue)
    }

    /// Turns the name of the row of `root` into a field: ↵ saves the name, Esc keeps the old one.
    func beginRename(_ root: URL) {
        guard let row = rows[PathKey.normalized(root)] else { return }
        row.beginRename { [weak self] name in
            guard let self else { return }
            if let name { onRename?(root, name) }
            build(query: searchField.stringValue)
            window?.makeFirstResponder(searchField)
        }
    }

    private func addEmpty(query: String, width: CGFloat) -> CGFloat {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = TextLabel(
            "No projects match “\(needle)”",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        let detail = TextLabel(
            "Searched names and paths of open and recent projects. Not here yet? Open its folder above.",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        .wraps()
        let inner = width - DesignTokens.Space.s8 * 2
        var y = PickerMetrics.emptyTop
        title.frame = NSRect(x: DesignTokens.Space.s8, y: y, width: inner, height: DesignTokens.Text.body.lineHeight)
        y += DesignTokens.Text.body.lineHeight + PickerMetrics.emptyGap
        let detailHeight = detail.fittingHeight(width: inner)
        detail.frame = NSRect(x: DesignTokens.Space.s8, y: y, width: inner, height: detailHeight)
        [title, detail].forEach(content.addSubview)
        return y + detailHeight + PickerMetrics.emptyBottom
    }

    /// Sizes the menu to its rows, the list at most nine rows tall and the menu inside the window.
    private func fitHeight() {
        let padding = DesignTokens.Space.s6
        var listHeight = min(content.frame.height, PickerMetrics.listMaxHeight)
        if let host {
            let room = host.bounds.height - DesignTokens.Space.s8 - frame.minY - padding * 2 - fixedHeight
            listHeight = max(0, min(listHeight, room))
        }
        setFrameSize(NSSize(width: PickerMetrics.width, height: padding * 2 + fixedHeight + listHeight))
    }

    override func layout() {
        super.layout()
        let padding = DesignTokens.Space.s6
        let inner = bounds.width - padding * 2
        var y = padding
        let iconSide = PickerMetrics.searchIcon
        searchIcon.frame = NSRect(
            x: padding + DesignTokens.Space.s8,
            y: y + (PickerMetrics.searchHeight - iconSide) / 2,
            width: iconSide,
            height: iconSide
        )
        let fieldX = padding + DesignTokens.Space.s8 + iconSide + DesignTokens.Space.s8
        var fieldRight = bounds.width - padding - DesignTokens.Space.s8
        if !clearHint.isHidden {
            let hintWidth = clearHint.fittingWidth
            place(clearHint, x: fieldRight - hintWidth, top: y, height: PickerMetrics.searchHeight, width: hintWidth)
            fieldRight -= hintWidth + DesignTokens.Space.s8
        }
        let fieldHeight = searchField.fittingSize.height
        searchField.frame = NSRect(
            x: fieldX,
            y: y + (PickerMetrics.searchHeight - fieldHeight) / 2,
            width: max(0, fieldRight - fieldX),
            height: fieldHeight
        )
        y += PickerMetrics.searchHeight
        openFolder.frame = NSRect(x: padding, y: y, width: inner, height: Metrics.menuRowHeight)
        y += Metrics.menuRowHeight
        if let openOnServer {
            openOnServer.frame = NSRect(x: padding, y: y, width: inner, height: Metrics.menuRowHeight)
            y += Metrics.menuRowHeight
        }
        y += PickerMetrics.dividerMargin
        let inset = PickerMetrics.dividerInset
        divider.frame = NSRect(x: padding + inset, y: y, width: inner - inset * 2, height: 1)
        y += 1 + PickerMetrics.dividerMargin
        listArea.frame = NSRect(
            x: borderWidth,
            y: y,
            width: bounds.width - borderWidth * 2,
            height: max(0, bounds.height - y - padding)
        )
        scrollView.frame = listArea.bounds
        updateSticky()
    }

    /// Pins the header of the section in view to the top of the list; the next header pushes it out.
    private func updateSticky() {
        let offset = scrollView.contentView.bounds.minY
        guard offset > 0, let current = headers.last(where: { $0.top <= offset }) else {
            sticky.isHidden = true
            return
        }
        var top: CGFloat = 0
        if let next = headers.first(where: { $0.top > offset }) {
            top = min(0, next.top - offset - PickerMetrics.headerHeight)
        }
        sticky.show(current.title)
        sticky.frame = NSRect(
            x: scrollView.clipInsets.left,
            y: top,
            width: scrollView.contentSize.width,
            height: PickerMetrics.headerHeight
        )
        sticky.isHidden = false
    }

    // MARK: - Choosing

    private func highlight(_ index: Int?) {
        if let highlighted, highlighted < targets.count { targets[highlighted].row.isHighlighted = false }
        highlighted = index
        guard let index, index < targets.count else { return }
        let row = targets[index].row
        row.isHighlighted = true
        if row.isDescendant(of: content) {
            var visible = row.frame
            // Keep the row clear of the sticky header.
            visible.origin.y -= PickerMetrics.headerHeight
            visible.size.height += PickerMetrics.headerHeight
            content.scrollToVisible(visible)
        }
    }

    private func moveHighlight(by offset: Int) {
        guard !targets.isEmpty else { return }
        guard let current = highlighted else {
            highlight(offset > 0 ? 0 : targets.count - 1)
            return
        }
        highlight((current + offset + targets.count) % targets.count)
    }

    private func pick(_ action: (ProjectPickerMenu) -> Void) {
        close()
        action(self)
    }

    @objc private func submit() {
        guard let highlighted, highlighted < targets.count else { return }
        targets[highlighted].pick()
    }

    /// Esc clears the search first; a second Esc closes the menu.
    private func escape() {
        guard searchField.stringValue.isEmpty else {
            searchField.stringValue = ""
            build(query: "")
            return
        }
        close()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == PickerKey.escape {
            escape()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        escape()
    }
}

extension ProjectPickerMenu: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        build(query: searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            moveHighlight(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            moveHighlight(by: -1)
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
        default:
            return false
        }
        return true
    }
}

/// A row the arrow keys can highlight.
@MainActor
private protocol PickerHighlightable: NSView {
    var isHighlighted: Bool { get set }
}

extension MenuRowView: PickerHighlightable {}

/// Reports every scroll, so the sticky header follows the list.
private final class PickerScrollView: ChromeScrollView {
    var onScroll: (() -> Void)?

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        onScroll?()
    }
}

/// The section header pinned over the top of the list while its section scrolls.
private final class StickyHeader: Surface {
    private var header: MenuHeaderView?
    private var title: String?

    init() {
        super.init(background: Theme.Color.surfaceChrome)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ title: String) {
        guard self.title != title else { return }
        self.title = title
        header?.removeFromSuperview()
        let view = MenuHeaderView(title: title, glyph: nil, glyphColor: Theme.Color.textMuted, icon: nil, trailing: nil)
        addSubview(view)
        header = view
        needsLayout = true
    }

    override func layout() {
        super.layout()
        header?.frame = bounds
    }

    // Scrolling and clicks go to the list under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A Welcome group in RECENT PROJECTS: folder icon and name.
private final class PickerGroupView: FlippedView {
    private let icon = IconView(.folder, size: PickerMetrics.groupIcon, color: Theme.Color.textMuted)
    private let name: TextLabel

    init(name: String) {
        self.name = TextLabel(name, style: DesignTokens.Text.small, color: Theme.Color.textBody)
        super.init(frame: .zero)
        [icon, self.name].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let side = PickerMetrics.groupIcon
        let x = DesignTokens.Space.s8
        icon.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        let nameX = x + side + DesignTokens.Space.s8
        place(name, x: nameX, height: height, width: max(0, bounds.width - nameX - DesignTokens.Space.s8))
    }
}

/// A project: tile, name and path, then a window tag and status dot, or when it was last used.
private final class PickerRowView: Surface, PickerHighlightable {
    var onHover: (() -> Void)?
    var onPick: (() -> Void)?
    /// A right click on the row.
    var onMenu: ((NSEvent) -> Void)?
    var isHighlighted = false {
        didSet { updateBackground() }
    }
    /// True while the row's menu is open: the row stays highlighted under it.
    var menuOpen = false {
        didSet { updateBackground() }
    }
    /// The name field while the project is renamed here.
    private var nameField: WelcomeNameField?
    private let left: CGFloat
    private let tile: ProjectTile
    private let name: TextLabel
    private let path: TextLabel
    private let windowTag: WindowTag?
    private let dot: StatusDotView?
    private let when: TextLabel?
    private let check: IconView?
    /// The server of a project that lives only on servers, after its name.
    private let label: MachineLabelView?

    convenience init(open entry: PickerOpenProject, server: MachinePlace?) {
        var status = entry.status
        if status == .stopped { status = .idle }
        self.init(
            entry.project,
            server: entry.project.livesOnServers ? server : nil,
            left: DesignTokens.Space.s8,
            isCurrent: entry.isCurrent,
            tag: entry.otherWindow.map { "window \($0)" },
            dot: status.dotStyle,
            when: nil
        )
        toolTip = Self.agents(entry)
    }

    convenience init(recent entry: PickerRecentProject, server: MachinePlace?) {
        self.init(
            entry.project,
            server: entry.project.livesOnServers ? server : nil,
            left: entry.group == nil ? DesignTokens.Space.s8 : PickerMetrics.groupedLeft,
            isCurrent: false,
            tag: nil,
            dot: nil,
            when: entry.lastActivity.map { ShortAge.text(since: $0) } ?? ""
        )
    }

    private init(
        _ project: PickerProject,
        server: MachinePlace?,
        left: CGFloat,
        isCurrent: Bool,
        tag: String?,
        dot: DotStyle?,
        when: String?
    ) {
        self.left = left
        tile = ProjectTile(initials: project.initials, tint: project.tint, font: PickerMetrics.tileFont.nsFont)
        let nameStyle =
            isCurrent ? DesignTokens.Text.title.resizedStyle(DesignTokens.Text.body.size) : DesignTokens.Text.body
        // A project on a server that is offline is muted, and its path says since when.
        var offlineSince: String?
        if case .offline(let since)? = server?.machine.health { offlineSince = since }
        let nameColor = offlineSince == nil ? Theme.Color.textPrimary : Theme.Color.textMuted
        name = TextLabel(project.name, style: nameStyle, color: nameColor)
        name.attributedStringValue = Self.marked(project.name, project.nameMatch, style: nameStyle, color: nameColor)
        let shownPath = project.path + (offlineSince.map { " · offline since \($0)" } ?? "")
        path = TextLabel(shownPath, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        path.attributedStringValue = Self.marked(
            shownPath,
            project.pathMatch,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        label = server.map { MachineLabelView(name: $0.machine.name, tone: $0.machine.health.tone) }
        windowTag = tag.map(WindowTag.init)
        self.dot = dot.map { StatusDotView($0, diameter: Metrics.dotLarge) }
        self.when = when.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        self.when?.alignment = .right
        check = isCurrent ? IconView(.check, size: PickerMetrics.checkColumn, color: Theme.Color.textBody) : nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        [tile, name, path, windowTag, self.dot, self.when, check, label].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `1 needs you, 1 working`, or the status word when no agent is busy.
    private static func agents(_ entry: PickerOpenProject) -> String {
        var parts: [String] = []
        if entry.project.needsYou > 0 { parts.append("\(entry.project.needsYou) needs you") }
        if entry.project.working > 0 { parts.append("\(entry.project.working) working") }
        if !parts.isEmpty { return parts.joined(separator: ", ") }
        switch entry.status.category {
        case .waiting, .done, .failure: return entry.status.category.word
        case .limit: return entry.status.word
        case .idle, .working, .needsYou: return AgentStatus.Category.idle.word
        }
    }

    /// `text` with the search match in the colour Open file uses for matches.
    private static func marked(_ text: String, _ match: Range<Int>?, style: TextStyle, color: RGBA)
        -> NSAttributedString
    {
        let marked = NSMutableAttributedString(
            string: text,
            attributes: [.font: style.nsFont, .foregroundColor: color.nsColor]
        )
        if let match, match.upperBound <= marked.length {
            marked.addAttribute(
                .foregroundColor,
                value: Theme.Color.statusWaiting.nsColor,
                range: NSRange(location: match.lowerBound, length: match.count)
            )
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        marked.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: marked.length))
        return marked
    }

    override func layout() {
        super.layout()
        typealias Dims = PickerMetrics
        let height = bounds.height
        let gap = Dims.columnGap
        var x = left
        check?.frame = NSRect(
            x: x,
            y: (height - Dims.checkColumn) / 2,
            width: Dims.checkColumn,
            height: Dims.checkColumn
        )
        x += Dims.checkColumn + gap
        tile.frame = NSRect(x: x, y: (height - Dims.tile) / 2, width: Dims.tile, height: Dims.tile)
        x += Dims.tile + gap
        var right = bounds.width - DesignTokens.Space.s8
        if let dot {
            let side = Metrics.dotLarge
            dot.frame = NSRect(x: right - side, y: (height - side) / 2, width: side, height: side)
            right -= side + gap
        }
        if let when {
            let width = max(Dims.whenMinWidth, when.fittingWidth)
            place(when, x: right - width, height: height, width: width)
            right -= width + gap
        }
        if let tag = windowTag {
            let size = tag.fittingSize
            tag.frame = NSRect(
                x: right - size.width,
                y: (height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            right -= size.width + gap
        }
        let textWidth = max(0, right - x)
        let nameHeight = DesignTokens.Text.body.lineHeight
        let pathHeight = DesignTokens.Text.monoSmall.lineHeight
        let top = (height - nameHeight - pathHeight) / 2
        if let label {
            // The label follows the name; the name gives way first.
            let labelWidth = label.fittingWidth
            let nameWidth = min(name.fittingWidth, max(0, textWidth - labelWidth - Dims.labelGap))
            name.frame = NSRect(x: x, y: top, width: nameWidth, height: nameHeight)
            let labelHeight = MachineLabelView.height
            label.frame = NSRect(
                x: x + nameWidth + Dims.labelGap,
                y: top + (nameHeight - labelHeight) / 2,
                width: labelWidth,
                height: labelHeight
            )
        } else {
            name.frame = NSRect(x: x, y: top, width: textWidth, height: nameHeight)
        }
        path.frame = NSRect(x: x, y: top + nameHeight, width: textWidth, height: pathHeight)
        if let nameField {
            let inset = DesignTokens.Space.s6
            nameField.frame = NSRect(
                x: x - inset,
                y: top - DesignTokens.Space.s2,
                width: textWidth + inset,
                height: nameHeight + DesignTokens.Space.s4
            )
        }
    }

    override func updateTrackingAreas() {
        resetTrackingArea([.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect])
        super.updateTrackingAreas()
    }

    // The click catcher under the menu sets the arrow over the whole window; a cursor update goes
    // to the view on top, which is the row.
    override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPick?()
    }

    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event)
    }

    private func updateBackground() {
        background = isHighlighted || menuOpen ? Theme.Color.surfaceSelected : nil
    }

    /// Puts a name field over the name; `done` gets the name typed on ↵, `nil` on Esc.
    func beginRename(_ done: @escaping (String?) -> Void) {
        let field = WelcomeNameField(
            text: name.stringValue,
            placeholder: "Project name",
            font: name.font ?? DesignTokens.Text.body.nsFont
        )
        field.onCommit = { done($0) }
        field.onCancel = { done(nil) }
        addSubview(field)
        nameField = field
        needsLayout = true
        layoutSubtreeIfNeeded()
        field.beginEditing()
    }
}

/// `window 2`: where an open project is when it is not in this window.
private final class WindowTag: Surface {
    private let label: TextLabel

    init(_ text: String) {
        label = TextLabel(text, style: DesignTokens.Text.monoSmall, color: Theme.Color.statusRemote)
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(
            width: label.fittingWidth + PickerMetrics.tagPadding * 2,
            height: DesignTokens.Text.monoSmall.lineHeight + DesignTokens.Space.s2
        )
    }

    override func layout() {
        super.layout()
        place(label, x: PickerMetrics.tagPadding, height: bounds.height, width: label.fittingWidth)
    }
}
