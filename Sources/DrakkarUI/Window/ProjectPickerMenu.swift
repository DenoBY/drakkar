import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the project picker, from `ProjectPicker.dc.html` (variant A, approved 2026-10-13).
private enum PickerMetrics {
    static let width: CGFloat = 400
    /// The scrolling list under Open folder…: about nine rows.
    static let listMaxHeight: CGFloat = 402
    /// Search row: 32 tall, 14-point icon, 8 between icon and field.
    static let searchHeight: CGFloat = 32
    static let searchIcon: CGFloat = 14
    /// Section header (OPEN PROJECTS) and Welcome group row (folder, name).
    static let headerHeight: CGFloat = 28
    static let groupHeight: CGFloat = 24
    static let groupIcon: CGFloat = 13
    /// A project row: 40 tall, 26-point tile, 10 between columns; 22 in from the left inside a group.
    static let rowHeight: CGFloat = 40
    static let tile: CGFloat = 26
    static let columnGap: CGFloat = 10
    static let groupedLeft: CGFloat = 22
    /// The ✓ column at the right of every row.
    static let checkColumn: CGFloat = 14
    /// `min-width` of the age of a recent project.
    static let whenMinWidth: CGFloat = 22
    /// The `window 2` tag: `padding: 0 6px`, 4-point corners.
    static let tagPadding: CGFloat = 6
    /// Divider: `height: 1px; margin: 5px 4px`.
    static let dividerMargin: CGFloat = 5
    static let dividerInset: CGFloat = 4
    /// Nothing found: `padding: 14px 8px 12px; gap: 4px`.
    static let emptyTop: CGFloat = 14
    static let emptyBottom: CGFloat = 12
    static let emptyGap: CGFloat = 4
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
    /// Open folder… ⌘O: the macOS folder panel.
    var onOpenFolder: (() -> Void)?
    /// A project of OPEN PROJECTS, by root.
    var onShowOpen: ((URL) -> Void)?
    /// A project of RECENT PROJECTS, by root.
    var onOpenRecent: ((URL) -> Void)?

    private let list: ProjectPickerList
    private let searchIcon = IconView(.search, size: PickerMetrics.searchIcon, color: Theme.Color.textMuted)
    private let searchField = NSTextField()
    private let clearHint = TextLabel("esc clear", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let openFolder: MenuRowView
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let listArea = FlippedView()
    private let scrollView = PickerScrollView()
    private let content = FlippedView()
    private let sticky = StickyHeader()
    /// Section headers in the list, by their top in the list.
    private var headers: [(title: String, top: CGFloat)] = []
    /// Rows the arrow keys move through, Open folder… first.
    private var targets: [(row: any PickerHighlightable, pick: () -> Void)] = []
    private var highlighted: Int?
    private var onClose: (() -> Void)?
    private weak var host: OverlayHost?

    init(list: ProjectPickerList) {
        self.list = list
        var folderItem = MenuItem(
            "Open folder…",
            icon: .folder,
            key: "⌘O",
            hint: "The macOS folder panel; the folder opens as a new tab in this window"
        )
        folderItem.iconColor = Theme.Color.textBody
        openFolder = MenuRowView(item: folderItem, entryIndex: 0)
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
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
        scrollView.autohidesScrollers = true
        scrollView.documentView = content
        scrollView.tracksContentWidth = true
        scrollView.onScroll = { [weak self] in self?.updateSticky() }
        listArea.clipsToBounds = true
        [scrollView, sticky].forEach(listArea.addSubview)
        [searchIcon, searchField, clearHint, openFolder, divider, listArea].forEach(addSubview)
        openFolder.onHover = { [weak self] in self?.highlight(0) }
        openFolder.onPick = { [weak self] _ in self?.targets.first?.pick() }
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
        PickerMetrics.searchHeight + Metrics.menuRowHeight + PickerMetrics.dividerMargin * 2 + 1
    }

    /// Fills the list with the projects matching `query`.
    private func build(query: String) {
        content.subviews.forEach { $0.removeFromSuperview() }
        headers = []
        targets = [(openFolder, { [weak self] in self?.pick { $0.onOpenFolder?() } })]
        highlighted = nil
        openFolder.isHighlighted = false
        let shown = list.filtered(by: query)
        let width = PickerMetrics.width - DesignTokens.Space.s6 * 2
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
        if !query.isEmpty, targets.count > 1 { highlight(1) }
        needsLayout = true
    }

    private func addOpen(_ projects: [PickerOpenProject], width: CGFloat, top: CGFloat) -> CGFloat {
        guard !projects.isEmpty else { return top }
        var y = addHeader("OPEN PROJECTS", width: width, top: top)
        for entry in projects {
            let row = PickerRowView(open: entry)
            let root = entry.project.root
            y = addRow(row, width: width, top: y) { $0.onShowOpen?(root) }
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
            let row = PickerRowView(recent: entry)
            let root = entry.project.root
            y = addRow(row, width: width, top: y) { $0.onOpenRecent?(root) }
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
        return top + PickerMetrics.rowHeight
    }

    private func addEmpty(query: String, width: CGFloat) -> CGFloat {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = TextLabel(
            "No projects match “\(needle)”",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        let detail = TextLabel(
            "Searched names and paths of open and recent projects. Not here yet? Open its folder above (⌘O).",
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
        y += Metrics.menuRowHeight + PickerMetrics.dividerMargin
        let inset = PickerMetrics.dividerInset
        divider.frame = NSRect(x: padding + inset, y: y, width: inner - inset * 2, height: 1)
        y += 1 + PickerMetrics.dividerMargin
        listArea.frame = NSRect(x: padding, y: y, width: inner, height: max(0, bounds.height - y - padding))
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
        sticky.frame = NSRect(x: 0, y: top, width: scrollView.contentSize.width, height: PickerMetrics.headerHeight)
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
    var isHighlighted = false {
        didSet { background = isHighlighted ? Theme.Color.surfaceSelected : nil }
    }
    private let left: CGFloat
    private let tile: ProjectTile
    private let name: TextLabel
    private let path: TextLabel
    private let windowTag: WindowTag?
    private let dot: StatusDotView?
    private let when: TextLabel?
    private let check: IconView?

    convenience init(open entry: PickerOpenProject) {
        var status = entry.status
        if status == .stopped { status = .idle }
        self.init(
            entry.project,
            left: DesignTokens.Space.s8,
            isCurrent: entry.isCurrent,
            tag: entry.otherWindow.map { "window \($0)" },
            dot: status.dotStyle,
            when: nil
        )
        let place =
            if entry.isCurrent {
                "This tab"
            } else if let window = entry.otherWindow {
                "Brings window \(window) forward on this project"
            } else {
                "Switches to its tab"
            }
        toolTip = "\(place) · \(Self.agents(entry))"
    }

    convenience init(recent entry: PickerRecentProject) {
        self.init(
            entry.project,
            left: entry.group == nil ? DesignTokens.Space.s8 : PickerMetrics.groupedLeft,
            isCurrent: false,
            tag: nil,
            dot: nil,
            when: entry.lastActivity.map { ShortAge.text(since: $0) } ?? ""
        )
        toolTip = "Opens as a new tab in this window"
    }

    private init(
        _ project: PickerProject,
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
        name = TextLabel(project.name, style: nameStyle, color: Theme.Color.textPrimary)
        name.attributedStringValue = Self.marked(
            project.name,
            project.nameMatch,
            style: nameStyle,
            color: Theme.Color.textPrimary
        )
        path = TextLabel(project.path, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        path.attributedStringValue = Self.marked(
            project.path,
            project.pathMatch,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        windowTag = tag.map(WindowTag.init)
        self.dot = dot.map { StatusDotView($0, diameter: Metrics.dotLarge) }
        self.when = when.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        self.when?.alignment = .right
        check = isCurrent ? IconView(.check, size: PickerMetrics.checkColumn, color: Theme.Color.textBody) : nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        [tile, name, path, windowTag, self.dot, self.when, check].compactMap(\.self).forEach(addSubview)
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
        switch entry.status {
        case .waitingForAgents: return "waiting"
        case .done: return "done"
        case .error, .exited, .notFound: return "error"
        default: return "idle"
        }
    }

    /// `text` with the search match in the colour ⌘P uses for matches.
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
        tile.frame = NSRect(x: x, y: (height - Dims.tile) / 2, width: Dims.tile, height: Dims.tile)
        x += Dims.tile + gap
        var right = bounds.width - DesignTokens.Space.s8
        if let check {
            check.frame = NSRect(
                x: right - Dims.checkColumn,
                y: (height - Dims.checkColumn) / 2,
                width: Dims.checkColumn,
                height: Dims.checkColumn
            )
        }
        right -= Dims.checkColumn + gap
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
        name.frame = NSRect(x: x, y: top, width: textWidth, height: nameHeight)
        path.frame = NSRect(x: x, y: top + nameHeight, width: textWidth, height: pathHeight)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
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
            height: DesignTokens.Text.monoSmall.lineHeight + 2
        )
    }

    override func layout() {
        super.layout()
        place(label, x: PickerMetrics.tagPadding, height: bounds.height, width: label.fittingWidth)
    }
}
