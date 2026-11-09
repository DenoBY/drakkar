import AppKit
import DrakkarCore
import DrakkarState

/// A row of the Welcome list that knows its height.
@MainActor
protocol WelcomeListRow: NSView {
    func height(forWidth width: CGFloat) -> CGFloat
    /// Focuses the name field when the row has one open.
    func focusField()
}

extension WelcomeListRow {
    func focusField() {}
}

/// What the rows ask the list to do.
@MainActor
protocol WelcomeRowActions: AnyObject {
    func toggleGroup(_ name: String)
    func groupMenu(_ row: WelcomeGroupRow, at point: NSPoint?, anchor: NSView)
    func commitGroupRename(_ name: String, field: WelcomeNameField)
    func commitNewGroup(_ name: String)
    func cancelEditing()
    func toggleProject(_ root: URL)
    func openProject(_ root: URL)
    func projectMenu(_ row: WelcomeProjectRow, at point: NSPoint?, anchor: NSView)
    func commitProjectRename(_ name: String)
}

/// The `…` button of a row: hidden until the row is hovered or its menu is open.
private func moreButton() -> ChromeButton {
    let button = ChromeButton(icon: .more, style: .toolbar)
    button.iconSize = WelcomeMetrics.primaryIcon
    button.toolTip = "Actions · or right-click"
    return button
}

private func chevron(_ open: Bool) -> IconView {
    IconView(open ? .chevronDown : .chevronRight, size: WelcomeMetrics.chevron, color: Theme.Color.textMuted)
}

private func countLabel(_ count: Int) -> String {
    count == 1 ? "1 project" : "\(count) projects"
}

// MARK: - Group header

/// A group header: chevron, folder, name and project count.
package final class GroupHeaderView: WelcomeHoverRow, WelcomeListRow {
    private let row: WelcomeGroupRow
    private weak var actions: (any WelcomeRowActions)?
    private let chevronView: IconView
    private let folder = IconView(.folder, size: WelcomeMetrics.navIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let count: TextLabel
    private let more = moreButton()
    private let field: WelcomeNameField?
    private let hints: EditKeyHints?
    var menuOpen = false {
        didSet { updateLook() }
    }

    init(_ row: WelcomeGroupRow, actions: any WelcomeRowActions) {
        self.row = row
        self.actions = actions
        chevronView = chevron(!row.isCollapsed)
        name = TextLabel(
            row.name,
            style: DesignTokens.Text.title.resizedStyle(DesignTokens.Text.body.size),
            color: Theme.Color.textPrimary
        )
        count = TextLabel(countLabel(row.projects), style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        if row.isRenaming {
            let field = WelcomeNameField(
                text: row.name,
                placeholder: "Group name",
                font: DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size)
            )
            self.field = field
            hints = EditKeyHints(
                action: "rename",
                onCommit: { [weak field] in field?.commit() },
                onCancel: { [weak field] in field?.cancel() }
            )
        } else {
            field = nil
            hints = nil
        }
        super.init(cornerRadius: WelcomeMetrics.projectRadius)
        [chevronView, folder, name, count, more].forEach(addSubview)
        if let field, let hints {
            name.isHidden = true
            addSubview(field)
            addSubview(hints)
            field.onCommit = { [weak self, weak field] text in
                guard let self, let field else { return }
                self.actions?.commitGroupRename(text, field: field)
            }
            field.onCancel = { [weak self] in self?.actions?.cancelEditing() }
        }
        more.onPress = { [weak self] in
            guard let self else { return }
            self.actions?.groupMenu(self.row, at: nil, anchor: self.more)
        }
        onClick = { [weak self] _ in
            guard let self, self.field == nil else { return }
            self.actions?.toggleGroup(self.row.name)
        }
        onContextMenu = { [weak self] point in
            guard let self else { return }
            self.actions?.groupMenu(self.row, at: point, anchor: self.more)
        }
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        WelcomeMetrics.groupHeight
    }

    func focusField() {
        field?.beginEditing()
    }

    override package func hoverChanged() {
        updateLook()
    }

    private func updateLook() {
        background = menuOpen ? Theme.Color.surfaceSidebar : nil
        more.isHidden = !(isHovered || menuOpen) || field != nil
        more.isOn = menuOpen
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        var x = WelcomeMetrics.rowPadding
        let gap = DesignTokens.Space.s10
        let side = WelcomeMetrics.chevron
        chevronView.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        x += side + gap
        let icon = WelcomeMetrics.navIcon
        folder.frame = NSRect(x: x, y: (height - icon) / 2, width: icon, height: icon)
        x += icon + gap
        let moreSide = DesignTokens.Size.control
        var right = bounds.width - DesignTokens.Space.s8
        more.frame = NSRect(x: right - moreSide, y: (height - moreSide) / 2, width: moreSide, height: moreSide)
        right -= moreSide + DesignTokens.Space.s8
        if let field, let hints {
            let size = WelcomeMetrics.groupField
            field.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + gap
            let hintsWidth = hints.fittingWidth
            hints.frame = NSRect(
                x: bounds.width - DesignTokens.Space.s12 - hintsWidth,
                y: 0,
                width: hintsWidth,
                height: height
            )
        } else {
            let nameWidth = min(name.fittingWidth, max(0, right - x))
            place(name, x: x, height: height, width: nameWidth)
            x += nameWidth + gap
        }
        let countWidth = count.fittingWidth
        place(count, x: x, height: height, width: countWidth)
    }
}

// MARK: - New group

/// The name field of a group being created, in place at the top of the list.
package final class NewGroupView: FlippedView, WelcomeListRow {
    private weak var actions: (any WelcomeRowActions)?
    private let chevronView = chevron(true)
    private let folder = IconView(.folder, size: WelcomeMetrics.navIcon, color: Theme.Color.textMuted)
    private let field: WelcomeNameField
    private let count: TextLabel
    private let hints: EditKeyHints

    init(projects: Int, actions: any WelcomeRowActions) {
        self.actions = actions
        let field = WelcomeNameField(
            text: "",
            placeholder: "Group name",
            font: DesignTokens.Text.title.resized(to: DesignTokens.Text.body.size)
        )
        self.field = field
        count = TextLabel(countLabel(projects), style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        hints = EditKeyHints(
            action: "create",
            onCommit: { [weak field] in field?.commit() },
            onCancel: { [weak field] in field?.cancel() }
        )
        super.init(frame: .zero)
        [chevronView, folder, field, count, hints].forEach(addSubview)
        field.onCommit = { [weak self] text in self?.actions?.commitNewGroup(text) }
        field.onCancel = { [weak self] in self?.actions?.cancelEditing() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        WelcomeMetrics.groupHeight
    }

    func focusField() {
        field.beginEditing()
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s10
        var x = WelcomeMetrics.rowPadding
        let side = WelcomeMetrics.chevron
        chevronView.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        x += side + gap
        let icon = WelcomeMetrics.navIcon
        folder.frame = NSRect(x: x, y: (height - icon) / 2, width: icon, height: icon)
        x += icon + gap
        let size = WelcomeMetrics.groupField
        field.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
        x += size.width + gap
        place(count, x: x, height: height, width: count.fittingWidth)
        let hintsWidth = hints.fittingWidth
        hints.frame = NSRect(
            x: bounds.width - WelcomeMetrics.rowPadding - hintsWidth,
            y: 0,
            width: hintsWidth,
            height: height
        )
    }
}

// MARK: - Project

/// A project: tile, name and path, tab count, `…` and Open; unfolded, the tabs it opens with.
package final class ProjectRowView: WelcomeHoverRow, WelcomeListRow {
    private let row: WelcomeProjectRow
    private weak var actions: (any WelcomeRowActions)?
    private let chevronView: IconView
    private let tile: ProjectTile
    private let name: TextLabel
    private let path: TextLabel
    private let tabCount: TextLabel
    private let when: TextLabel
    private let more = moreButton()
    private let open = ChromeButton("Open", style: .secondary)
    private let note: TextLabel
    private let tabs: [TabLineView]
    private let field: WelcomeNameField?
    private let hints: EditKeyHints?
    /// The project's servers after its path, each with `offline since …` while it is offline.
    private let labels: [(label: MachineLabelView, offline: TextLabel?)]
    var menuOpen = false {
        didSet { updateLook() }
    }

    init(_ row: WelcomeProjectRow, actions: any WelcomeRowActions, places: [MachinePlace] = []) {
        self.row = row
        self.actions = actions
        labels = places.map(Self.label)
        chevronView = chevron(row.isExpanded)
        tile = ProjectTile(
            initials: row.initials,
            tint: row.tint,
            font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size)
        )
        name = TextLabel(row.name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        path = TextLabel(row.path, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        tabCount = TextLabel(
            row.tabs.count == 1 ? "1 tab" : "\(row.tabs.count) tabs",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        when = TextLabel(
            row.lastActivity.map { ShortAge.text(since: $0) } ?? "",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        when.alignment = .right
        note = TextLabel(row.restoreNote, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        tabs = row.isExpanded ? row.tabs.map(TabLineView.init) : []
        if row.isRenaming {
            let field = WelcomeNameField(
                text: row.name,
                placeholder: "Project name",
                font: DesignTokens.Text.bodyStrong.nsFont
            )
            self.field = field
            hints = EditKeyHints(
                action: "rename",
                onCommit: { [weak field] in field?.commit() },
                onCancel: { [weak field] in field?.cancel() }
            )
        } else {
            field = nil
            hints = nil
        }
        super.init(cornerRadius: WelcomeMetrics.projectRadius)
        [chevronView, tile, name, path, tabCount, when, more, open].forEach(addSubview)
        for (label, offline) in labels {
            addSubview(label)
            if let offline { addSubview(offline) }
        }
        if row.isExpanded {
            addSubview(note)
            tabs.forEach(addSubview)
        }
        if let field, let hints {
            name.isHidden = true
            [field, hints].forEach(addSubview)
            path.stringValue = row.path + " · only the name in this list changes"
            field.onCommit = { [weak self] text in self?.actions?.commitProjectRename(text) }
            field.onCancel = { [weak self] in self?.actions?.cancelEditing() }
        }
        open.textFont = DesignTokens.Text.small.nsFont
        open.onPress = { [weak self] in
            guard let self else { return }
            self.actions?.openProject(self.row.root)
        }
        more.onPress = { [weak self] in
            guard let self else { return }
            self.actions?.projectMenu(self.row, at: nil, anchor: self.more)
        }
        onClick = { [weak self] event in
            guard let self, self.field == nil else { return }
            if event.clickCount == 2 {
                self.actions?.openProject(self.row.root)
            } else {
                self.actions?.toggleProject(self.row.root)
            }
        }
        onContextMenu = { [weak self] point in
            guard let self else { return }
            self.actions?.projectMenu(self.row, at: point, anchor: self.more)
        }
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard row.isExpanded else { return WelcomeMetrics.projectHeight }
        return WelcomeMetrics.projectHeight + WelcomeMetrics.tabsNoteHeight + CGFloat(tabs.count)
            * WelcomeMetrics.tabRowHeight
            + DesignTokens.Space.s8
    }

    func focusField() {
        field?.beginEditing()
    }

    override package func hoverChanged() {
        updateLook()
    }

    private func updateLook() {
        background = row.isExpanded || menuOpen || field != nil ? Theme.Color.surfaceSidebar : nil
        more.isHidden = !(isHovered || menuOpen)
        more.isOn = menuOpen
    }

    /// The label of a server, with `offline since …` after it while the server is offline.
    private static func label(_ place: MachinePlace) -> (label: MachineLabelView, offline: TextLabel?) {
        let health = place.machine.health
        let label = MachineLabelView(name: place.machine.name, tone: health.tone)
        guard !health.isReachable else { return (label, nil) }
        return (label, TextLabel(health.word, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted))
    }

    /// The path, then the labels of the project's servers; the path gives way first.
    private func layoutPathLine(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        let gap = DesignTokens.Space.s6
        let tail = labels.reduce(CGFloat(0)) { sum, item in
            sum + gap + item.label.fittingWidth + (item.offline.map { gap + $0.fittingWidth } ?? 0)
        }
        let pathWidth = min(path.fittingWidth, max(0, width - tail))
        path.frame = NSRect(x: x, y: y, width: pathWidth, height: height)
        var left = x + pathWidth
        let labelHeight = MachineLabelView.height
        for (label, offline) in labels {
            left += gap
            let labelWidth = label.fittingWidth
            label.frame = NSRect(x: left, y: y + (height - labelHeight) / 2, width: labelWidth, height: labelHeight)
            left += labelWidth
            if let offline {
                left += gap
                let offlineWidth = offline.fittingWidth
                offline.frame = NSRect(x: left, y: y, width: offlineWidth, height: height)
                left += offlineWidth
            }
        }
    }

    override package func layout() {
        super.layout()
        typealias Dims = WelcomeMetrics
        let header = Dims.projectHeight
        let gap = DesignTokens.Space.s12
        var x = DesignTokens.Space.s8 + DesignTokens.Space.s4
        let side = Dims.chevron
        chevronView.frame = NSRect(x: x, y: (header - side) / 2, width: side, height: side)
        x += side + gap
        tile.frame = NSRect(x: x, y: (header - Dims.tile) / 2, width: Dims.tile, height: Dims.tile)
        x += Dims.tile + gap

        var right = bounds.width - DesignTokens.Space.s8
        let openWidth = open.intrinsicContentSize.width
        open.frame = NSRect(
            x: right - openWidth,
            y: (header - Dims.rowButtonHeight) / 2,
            width: openWidth,
            height: Dims.rowButtonHeight
        )
        right -= openWidth + DesignTokens.Space.s8
        let moreSide = DesignTokens.Size.control
        more.frame = NSRect(x: right - moreSide, y: (header - moreSide) / 2, width: moreSide, height: moreSide)
        right -= moreSide + DesignTokens.Space.s8 + DesignTokens.Space.s4

        if let field, let hints {
            let hintsWidth = hints.fittingWidth
            hints.frame = NSRect(x: right - hintsWidth, y: 0, width: hintsWidth, height: header)
            let size = Dims.renameField
            let pathHeight = DesignTokens.Text.monoSmall.lineHeight
            let top = (header - size.height - DesignTokens.Space.s2 - pathHeight) / 2
            field.frame = NSRect(x: x - DesignTokens.Space.s6, y: top, width: size.width, height: size.height)
            path.frame = NSRect(
                x: x,
                y: top + size.height + DesignTokens.Space.s2,
                width: max(0, hints.frame.minX - x - gap),
                height: pathHeight
            )
            tabCount.isHidden = true
            when.isHidden = true
        } else {
            let whenWidth = max(Dims.whenWidth, when.fittingWidth)
            place(when, x: right - whenWidth, height: header, width: whenWidth)
            right -= whenWidth + gap
            let countWidth = tabCount.fittingWidth
            place(tabCount, x: right - countWidth, height: header, width: countWidth)
            right -= countWidth + gap
            let textWidth = max(0, right - x)
            let nameHeight = DesignTokens.Text.body.lineHeight
            let pathHeight = DesignTokens.Text.monoSmall.lineHeight
            let top = (header - nameHeight - pathHeight) / 2
            name.frame = NSRect(x: x, y: top, width: textWidth, height: nameHeight)
            layoutPathLine(x: x, y: top + nameHeight, width: textWidth, height: pathHeight)
        }

        guard row.isExpanded else { return }
        let left = Dims.tabsLeft
        let width = bounds.width - left - DesignTokens.Space.s8
        var y = header
        note.frame = NSRect(
            x: left + DesignTokens.Space.s8,
            y: y,
            width: width - DesignTokens.Space.s8 * 2,
            height: DesignTokens.Text.small.lineHeight
        )
        y += Dims.tabsNoteHeight
        for tab in tabs {
            tab.frame = NSRect(x: left, y: y, width: width, height: Dims.tabRowHeight)
            y += Dims.tabRowHeight
        }
    }
}

/// A tab of an unfolded project: dot, agent glyph and name, panes, activity, age.
private final class TabLineView: Surface {
    private let dot: StatusDotView
    private let glyph: TextLabel
    private let name: TextLabel
    private let panes: TextLabel
    private let activity: TextLabel
    private let when: TextLabel

    init(_ tab: WelcomeTab) {
        dot = StatusDotView(tab.status.dotStyle, diameter: WelcomeMetrics.tabDot)
        glyph = TextLabel(mark: tab.kind, style: DesignTokens.Text.body)
        name = TextLabel(tab.name, style: DesignTokens.Text.body, color: Theme.Color.textPrimary)
        panes = TextLabel(
            tab.panes == 1 ? "1 pane" : "\(tab.panes) panes",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        let activityColor: RGBA =
            switch tab.status {
            case .needsYou: Theme.Color.statusWaiting
            case .working: Theme.Color.textBody
            default: Theme.Color.textMuted
            }
        activity = TextLabel(tab.activity, style: DesignTokens.Text.body, color: activityColor)
        when = TextLabel(
            tab.lastActivity.map { ShortAge.text(since: $0) } ?? "",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init()
        dividers = [.top]
        dividerColor = Theme.Color.surfaceTitlebar
        [dot, glyph, name, panes, activity, when].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = WelcomeMetrics
        let gap = DesignTokens.Space.s12
        let height = bounds.height
        let padding = DesignTokens.Space.s8
        let fixed = Dims.tabDotColumn + Dims.tabPanesColumn + Dims.tabWhenColumn + gap * 4 + padding * 2
        let flexible = max(0, bounds.width - fixed)
        let nameWidth = flexible * Dims.tabNameShare / (Dims.tabNameShare + Dims.tabActivityShare)
        var x = padding
        let side = Dims.tabDot
        dot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        x += Dims.tabDotColumn + gap
        let glyphWidth = glyph.fittingWidth
        place(glyph, x: x, height: height, width: glyphWidth)
        place(
            name,
            x: x + glyphWidth + DesignTokens.Space.s8,
            height: height,
            width: max(0, nameWidth - glyphWidth - DesignTokens.Space.s8)
        )
        x += nameWidth + gap
        place(panes, x: x, height: height, width: Dims.tabPanesColumn)
        x += Dims.tabPanesColumn + gap
        place(activity, x: x, height: height, width: flexible - nameWidth)
        x += flexible - nameWidth + gap
        place(when, x: x, height: height, width: Dims.tabWhenColumn)
    }
}

extension TextStyle {
    /// The same style at another size, as a token style for ``TextLabel``.
    func resizedStyle(_ size: Double) -> TextStyle {
        TextStyle(family: family, size: size, lineHeight: lineHeight, weight: weight, tracking: tracking)
    }
}
