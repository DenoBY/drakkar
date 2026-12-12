import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What a row of the Sessions list can do, on its buttons and by key.
struct SessionRowActions {
    var view: (SessionRow) -> Void
    var goToTab: (SessionRow) -> Void
    var continueSession: (SessionRow) -> Void
    var fork: (SessionRow) -> Void
    var beginRename: (SessionRow) -> Void
    var rename: (SessionRow, String) -> Void
    var cancelRename: () -> Void
    var select: (SessionRow) -> Void
    /// ↵ or a double click: Go to tab for a session in a tab, View for the others.
    var open: (SessionRow) -> Void
    /// ★ / ☆, the row menu's Add to / Remove from favourites.
    var toggleFavourite: (SessionRow) -> Void
    /// The name of the main checkout, where a session of a removed workspace continues.
    var mainName: () -> String
    /// The note under the rename field on where else the new title shows.
    var renameNote: () -> String
    /// The server a session lives on, for its label; `nil` on this Mac.
    var machine: (SessionRow) -> MachineSummary? = { _ in nil }
    /// Reconnect of an offline machine, in place of the buttons of its sessions.
    var reconnect: (MachineSummary) -> Void = { _ in }
}

/// The scrolling list of sessions by day: headings and rows drawn, buttons only on the selected row.
final class SessionListView: NSView {
    /// Keys the list does not handle itself: ↑ ↓ → ↵ Esc go to the screen.
    var onKey: ((NSEvent) -> Bool)?
    private let scroll = ChromeScrollView()
    private let canvas: SessionListCanvas

    init(actions: SessionRowActions) {
        canvas = SessionListCanvas(actions: actions)
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = canvas
        addSubview(scroll)
        canvas.onKey = { [weak self] event in self?.onKey?(event) ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Shows the rows; `query` is highlighted in titles and branches.
    func show(_ groups: [SessionGroup], selectedID: String?, renamingID: String?, query: String) {
        canvas.show(groups, selectedID: selectedID, renamingID: renamingID, query: query)
        resizeCanvas()
    }

    /// Scrolls so the selected row is in view.
    func revealSelection() {
        guard let rect = canvas.selectedRect else { return }
        canvas.scrollToVisible(rect.insetBy(dx: 0, dy: -SessionListMetrics.headingHeight))
    }

    /// Gives the list the keyboard.
    func focus() {
        window?.makeFirstResponder(canvas)
    }

    /// The list takes the keys.
    var hasKeyboard: Bool {
        window?.firstResponder === canvas
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        resizeCanvas()
    }

    private func resizeCanvas() {
        let width = scroll.contentSize.width
        let height = max(canvas.contentHeight, scroll.contentSize.height)
        if canvas.frame.size != NSSize(width: width, height: height) {
            canvas.setFrameSize(NSSize(width: width, height: height))
        }
        canvas.needsLayout = true
    }
}

/// Draws the headings and rows of the list; the selected row gets real buttons or the rename field.
private final class SessionListCanvas: NSView, NSTextFieldDelegate, NSViewToolTipOwner {
    var onKey: ((NSEvent) -> Bool)?
    private let actions: SessionRowActions
    private var entries: [Entry] = []
    private var selectedID: String?
    private var renamingID: String?
    /// The row under the mouse, and whether the mouse is on its star slot.
    private var hoveredID: String?
    private var isStarHovered = false
    private var query = ""
    private var buttons: [SessionButton] = []
    private var buttonsRowID: String?
    private var renameBox: FieldBox?
    private var renameHints: EditKeyHints?
    private let renameNote = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textBody)
    private(set) var contentHeight: CGFloat = 0
    /// The rows to VoiceOver, kept while the entries stay the same; `nil` until asked for.
    private var rowElements: [(id: String, element: DrawnRowElement)]?

    private enum Entry: Equatable {
        case heading(SessionDay, count: Int, top: CGFloat)
        case row(SessionRow, top: CGFloat)
    }

    init(actions: SessionRowActions) {
        self.actions = actions
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }

    // MARK: - Content

    func show(_ groups: [SessionGroup], selectedID: String?, renamingID: String?, query: String) {
        typealias Dims = SessionListMetrics
        var entries: [Entry] = []
        var y = Dims.listTop
        self.selectedID = selectedID
        self.renamingID = renamingID
        for (index, group) in groups.enumerated() {
            if index > 0 { y += Dims.headingGap }
            entries.append(.heading(group.day, count: group.rows.count, top: y))
            y += Dims.headingHeight
            for row in group.rows {
                entries.append(.row(row, top: y))
                y += rowHeight(of: row.id)
            }
        }
        contentHeight = y + Dims.listBottom
        if entries != self.entries {
            // Elements of the old rows would name and press other rows now: VoiceOver reads the list again.
            rowElements = nil
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        self.entries = entries
        if let rowElements {
            for (id, element) in rowElements { element.setAccessibilitySelected(id == selectedID) }
        }
        self.query = query
        updateOverlay()
        resetStatusTips()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var selectedRow: (row: SessionRow, top: CGFloat)? {
        for case .row(let row, let top) in entries where row.id == selectedID {
            return (row, top)
        }
        return nil
    }

    var selectedRect: NSRect? {
        selectedRow.map { rowRect(of: $0.row.id, top: $0.top) }
    }

    /// The row renamed in place is taller: the key hint goes under its field.
    private func rowHeight(of id: String) -> CGFloat {
        id == renamingID && id == selectedID ? SessionListMetrics.renamingRowHeight : SessionListMetrics.rowHeight
    }

    private func rowRect(of id: String, top: CGFloat) -> NSRect {
        let side = SessionListMetrics.listSide
        return NSRect(x: side, y: top, width: max(0, bounds.width - side * 2), height: rowHeight(of: id))
    }

    // MARK: - Overlay on the selected row

    private func updateOverlay() {
        guard let (row, _) = selectedRow else {
            clearButtons()
            closeRenameField()
            return
        }
        if renamingID == row.id {
            clearButtons()
            openRenameField(for: row)
        } else {
            closeRenameField()
            makeButtons(for: row)
        }
        needsLayout = true
    }

    private func makeButtons(for row: SessionRow) {
        let specs = buttonSpecs(for: row)
        let titles = specs.map(\.title)
        guard buttonsRowID != row.id || buttons.map(\.title) != titles else {
            for (button, spec) in zip(buttons, specs) {
                button.isEnabled = spec.isEnabled
                button.toolTip = spec.hint
            }
            return
        }
        clearButtons()
        buttonsRowID = row.id
        for spec in specs {
            let button = SessionButton(spec.title, padding: SessionListMetrics.actionPadding, onPress: spec.run)
            button.isEnabled = spec.isEnabled
            button.toolTip = spec.hint
            buttons.append(button)
            addSubview(button)
        }
    }

    private struct ButtonSpec {
        var title: String
        /// Says why the action is off, or what the title leaves out.
        var hint: String?
        var isEnabled = true
        /// The key the row menu shows: ↵ for the default action.
        var key: String?
        var run: () -> Void
    }

    private func buttonSpecs(for row: SessionRow) -> [ButtonSpec] {
        let actions = actions
        // A machine that does not answer: its last list, read-only, Reconnect in place of the buttons.
        if let machine = actions.machine(row), !machine.health.isReachable {
            return [
                ButtonSpec(title: "Reconnect", hint: "\(machine.name) is \(machine.health.word)") {
                    actions.reconnect(machine)
                }
            ]
        }
        var fork = ButtonSpec(title: "Fork", run: { actions.fork(row) })
        if case .removedWorkspace(let name) = row.place {
            fork.isEnabled = false
            fork.hint = "Workspace \(name) was removed"
        }
        switch row.liveness {
        case .inTab:
            return [
                ButtonSpec(title: "Go to tab", key: "↵", run: { actions.goToTab(row) }),
                fork,
            ]
        case .elsewhere:
            return [
                ButtonSpec(title: "View", hint: "It runs outside Drakkar", key: "↵") {
                    actions.view(row)
                },
                fork,
            ]
        case .ended:
            let movedTo: String? =
                if case .removedWorkspace(let name) = row.place {
                    "Continues in \(actions.mainName()): workspace \(name) was removed"
                } else {
                    nil
                }
            return [
                ButtonSpec(title: "View", key: "↵") { actions.view(row) },
                ButtonSpec(
                    title: "Continue",
                    hint: row.continueProblem ?? movedTo,
                    isEnabled: row.continueProblem == nil,
                    run: { actions.continueSession(row) }
                ),
                fork,
                ButtonSpec(title: "Rename") { actions.beginRename(row) },
            ]
        }
    }

    private func clearButtons() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        buttonsRowID = nil
    }

    private func openRenameField(for row: SessionRow) {
        guard renameBox == nil else { return }
        let box = FieldBox(
            text: row.summary.title,
            font: DesignTokens.Text.body.nsFont,
            padding: SessionListMetrics.renamePadding
        )
        box.showsFocus = true
        box.field.delegate = self
        renameBox = box
        addSubview(box)
        renameNote.stringValue = actions.renameNote()
        addSubview(renameNote)
        let save = SessionButton("Rename", look: .accent, padding: SessionListMetrics.actionPadding) { [weak self] in
            self?.commitRename()
        }
        save.toolTip = "Rename (↵)"
        let cancel = SessionButton("Cancel", padding: SessionListMetrics.actionPadding) { [weak self] in
            self?.actions.cancelRename()
        }
        cancel.toolTip = "Cancel (Esc)"
        buttons = [save, cancel]
        buttons.forEach(addSubview)
        let hints = EditKeyHints(
            action: "rename",
            onCommit: { [weak self] in self?.commitRename() },
            onCancel: { [weak self] in self?.actions.cancelRename() }
        )
        renameHints = hints
        addSubview(hints)
        layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self, weak box] in
            guard let box else { return }
            self?.window?.makeFirstResponder(box.field)
            box.field.currentEditor()?.selectAll(nil)
        }
    }

    private func closeRenameField() {
        guard let box = renameBox else { return }
        let hadFocus = box.field.currentEditor() != nil
        box.removeFromSuperview()
        renameNote.removeFromSuperview()
        renameHints?.removeFromSuperview()
        renameHints = nil
        renameBox = nil
        clearButtons()
        if hadFocus { window?.makeFirstResponder(self) }
    }

    private func commitRename() {
        guard let row = selectedRow?.row, let box = renameBox else { return }
        actions.rename(row, box.field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitRename()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            actions.cancelRename()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    /// Columns of a row: glyph, title, actions, branch, messages, status, when.
    private struct Columns {
        var glyph: NSRect
        var title: NSRect
        var actions: NSRect
        var branch: NSRect
        var messages: NSRect
        var status: NSRect
        var when: NSRect
    }

    private func columns(in rect: NSRect, actionsWidth: CGFloat) -> Columns {
        typealias Dims = SessionListMetrics
        let gap = Dims.columnGap
        // A row renamed in place keeps its columns on its first line.
        var inner = rect.insetBy(dx: Dims.rowPadding, dy: 0)
        inner.size.height = Dims.rowHeight
        func column(_ x: CGFloat, _ width: CGFloat) -> NSRect {
            NSRect(x: x, y: inner.minY, width: max(0, width), height: inner.height)
        }
        let when = column(inner.maxX - Dims.whenColumn, Dims.whenColumn)
        let status = column(when.minX - gap - Dims.statusColumn, Dims.statusColumn)
        let messages = column(status.minX - gap - Dims.messagesColumn, Dims.messagesColumn)
        let branch = column(messages.minX - gap - Dims.branchColumn, Dims.branchColumn)
        let actions = column(branch.minX - gap - actionsWidth, actionsWidth)
        let glyph = column(inner.minX, Dims.glyphColumn)
        let title = column(glyph.maxX + gap, actions.minX - gap - glyph.maxX - gap)
        return Columns(
            glyph: glyph,
            title: title,
            actions: actions,
            branch: branch,
            messages: messages,
            status: status,
            when: when
        )
    }

    private var overlayWidth: CGFloat {
        typealias Dims = SessionListMetrics
        var width = buttons.map(\.fittingWidth).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * Dims.actionGap
        if renameBox != nil { width += renameNote.fittingWidth + Dims.actionGap }
        return width
    }

    override func layout() {
        super.layout()
        guard let (row, top) = selectedRow else { return }
        typealias Dims = SessionListMetrics
        let columns = columns(in: rowRect(of: row.id, top: top), actionsWidth: overlayWidth)
        let buttonTop = top + (Dims.rowHeight - Dims.actionHeight) / 2
        var x = columns.actions.minX
        if let box = renameBox {
            box.frame = NSRect(
                x: columns.title.minX,
                y: buttonTop,
                width: columns.title.width,
                height: Dims.actionHeight
            )
            if let renameHints {
                renameHints.frame = NSRect(
                    x: box.frame.minX,
                    y: box.frame.maxY + Dims.renameHintGap,
                    width: min(renameHints.fittingWidth, box.frame.width),
                    height: Dims.renameHintHeight
                )
            }
            let width = renameNote.fittingWidth
            place(renameNote, x: x, top: top, height: Dims.rowHeight, width: width)
            x += width + Dims.actionGap
        }
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(x: x, y: buttonTop, width: width, height: Dims.actionHeight)
            x += width + Dims.actionGap
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        for entry in entries {
            switch entry {
            case .heading(let day, let count, let top):
                let rect = NSRect(x: 0, y: top, width: bounds.width, height: SessionListMetrics.headingHeight)
                if rect.intersects(dirtyRect) { drawHeading(day, count: count, top: top) }
            case .row(let row, let top):
                let rect = rowRect(of: row.id, top: top)
                if rect.intersects(dirtyRect) { drawRow(row, in: rect) }
            }
        }
    }

    private func drawHeading(_ day: SessionDay, count: Int, top: CGFloat) {
        typealias Dims = SessionListMetrics
        // The letter spacing follows every letter, the last one too, as in CSS.
        let text = NSAttributedString(
            string: day.title,
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.kern,
            ]
        )
        let size = text.size()
        let x = Dims.listSide + Dims.rowPadding
        text.draw(at: NSPoint(x: x, y: top + (Dims.headingHeight - size.height) / 2))
        let countText = NSAttributedString(
            string: "\(count)",
            attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        let countX = x + ceil(size.width) + Dims.headingCountGap
        countText.draw(at: NSPoint(x: countX, y: top + (Dims.headingHeight - countText.size().height) / 2))
    }

    private func drawRow(_ row: SessionRow, in rect: NSRect) {
        typealias Dims = SessionListMetrics
        let isSelected = row.id == selectedID
        if isSelected {
            Theme.Color.surfaceSelected.nsColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: DesignTokens.Radius.sm, yRadius: DesignTokens.Radius.sm).fill()
        }
        let columns = columns(in: rect, actionsWidth: isSelected ? overlayWidth : 0)
        let meta = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        drawCentered(
            AgentMark.string(of: row.summary.agent, font: Typography.glyph),
            in: columns.glyph,
            alignment: .center
        )
        if !(isSelected && renamingID == row.id) {
            drawTitle(row, in: columns.title, isSelected: isSelected)
        }
        let mark = NSAttributedString(
            string: "⎇",
            attributes: [.font: Dims.branchFont, .foregroundColor: Theme.Color.statusRemote.nsColor]
        )
        let markWidth = ceil(mark.size().width)
        drawCentered(mark, in: columns.branch, alignment: .left)
        var branchRect = columns.branch
        branchRect.origin.x += markWidth + Dims.markGap
        branchRect.size.width -= markWidth + Dims.markGap
        drawMarked(row.branch, font: Dims.branchFont, color: meta, in: branchRect)
        drawCentered(
            NSAttributedString(
                string: "\(row.summary.messageCount) messages",
                attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: meta.nsColor]
            ),
            in: columns.messages,
            alignment: .right
        )
        if let machine = actions.machine(row), !machine.health.isReachable {
            drawCentered(
                NSAttributedString(
                    // The column is narrow: since when is in the Reconnect button's tooltip.
                    string: "offline",
                    attributes: [
                        .font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textFaint.nsColor,
                    ]
                ),
                in: columns.status,
                alignment: .left
            )
        } else if let status = row.liveness.status {
            drawStatus(status, in: columns.status)
        }
        let waiting = row.liveness.status == .needsYou
        drawCentered(
            NSAttributedString(
                string: row.when,
                attributes: [
                    .font: DesignTokens.Text.monoSmall.nsFont,
                    .foregroundColor: (waiting ? Theme.Color.statusWaiting : meta).nsColor,
                ]
            ),
            in: columns.when,
            alignment: .right
        )
    }

    /// Where the title, its star slot and the `sdk` tag go in the title column.
    ///
    /// Every row keeps the slot, starred or not, so a star never moves the title or the tag.
    private struct TitleLayout {
        var title: NSRect
        var star: NSRect
        var tag: NSRect?
        /// The code a conversation about code was about, after its tag.
        var places: NSRect?
        /// The machine's label, after the title and before the star: the title gives way first.
        var machine: NSRect?
    }

    /// The label of a server after a title, in its state's colour.
    private func machineLabel(_ machine: MachineSummary) -> NSAttributedString {
        NSAttributedString(
            string: machine.name,
            attributes: [
                .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: machine.health.tone.color.nsColor,
            ]
        )
    }

    private func titleLayout(of row: SessionRow, in rect: NSRect, tag: RowTag?) -> TitleLayout {
        typealias Dims = SessionListMetrics
        let tagWidth = tag.map { ceil($0.text.size().width) + $0.padding * 2 }
        let placesWidth = tag?.places.map { ceil($0.size().width) }
        let machineWidth = actions.machine(row).map { ceil(machineLabel($0).size().width) + Dims.tagPadding * 2 }
        let line = row.summary.title.replacingOccurrences(of: "\n", with: " ")
        let titleWidth = ceil((line as NSString).size(withAttributes: [.font: DesignTokens.Text.body.nsFont]).width)
        var reserved = Dims.starGap + Dims.starSlot
        if let tagWidth { reserved += Dims.tagGap + tagWidth }
        if let placesWidth { reserved += Dims.tagGap + placesWidth }
        if let machineWidth { reserved += Dims.tagGap + machineWidth }
        var title = rect
        title.size.width = min(titleWidth, max(0, rect.width - reserved))
        let machine = machineWidth.map {
            NSRect(x: title.maxX + Dims.tagGap, y: rect.midY - Dims.tagHeight / 2, width: $0, height: Dims.tagHeight)
        }
        let star = NSRect(
            x: (machine?.maxX ?? title.maxX) + Dims.starGap,
            y: rect.midY - Dims.starSlot / 2,
            width: Dims.starSlot,
            height: Dims.starSlot
        )
        let tagRect = tagWidth.map {
            NSRect(x: star.maxX + Dims.tagGap, y: rect.midY - Dims.tagHeight / 2, width: $0, height: Dims.tagHeight)
        }
        let places = placesWidth.flatMap { width -> NSRect? in
            guard let tagRect else { return nil }
            let x = tagRect.maxX + Dims.tagGap
            return NSRect(x: x, y: rect.minY, width: max(0, min(width, rect.maxX - x)), height: rect.height)
        }
        return TitleLayout(title: title, star: star, tag: tagRect, places: places, machine: machine)
    }

    private static let truncatingTail: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// The tag after a row's title: `sdk` for a session a tool started, `ask` and its code for a conversation about
    /// code; `nil` for any other.
    private func tag(of row: SessionRow, isSelected: Bool) -> RowTag? {
        let color = (isSelected ? Theme.Color.textBody : Theme.Color.textMuted).nsColor
        if let ask = row.ask {
            let label = ask.placesLabel
            return RowTag(
                text: NSAttributedString(
                    string: "ask",
                    attributes: [.font: DesignTokens.Text.monoTiny.nsFont, .foregroundColor: color]
                ),
                padding: SessionListMetrics.askTagPadding,
                places: label.isEmpty
                    ? nil
                    : NSAttributedString(
                        string: label,
                        attributes: [
                            .font: DesignTokens.Text.monoSmall.nsFont,
                            .foregroundColor: Theme.Color.textMuted.nsColor,
                            .paragraphStyle: Self.truncatingTail,
                        ]
                    )
            )
        }
        guard row.isSDK else { return nil }
        return RowTag(
            text: NSAttributedString(
                string: "sdk",
                attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: color]
            ),
            padding: SessionListMetrics.tagPadding,
            places: nil
        )
    }

    /// The star of `row` where a click toggles it: ★ on a favourite, ☆ on the selected or hovered row.
    private func starRect(of row: SessionRow, top: CGFloat) -> NSRect? {
        let isSelected = row.id == selectedID
        let isShown = row.isFavourite || isSelected || row.id == hoveredID
        guard isShown, !(isSelected && renamingID == row.id) else { return nil }
        let columns = columns(in: rowRect(of: row.id, top: top), actionsWidth: isSelected ? overlayWidth : 0)
        return titleLayout(of: row, in: columns.title, tag: tag(of: row, isSelected: isSelected)).star
    }

    private func drawTitle(_ row: SessionRow, in rect: NSRect, isSelected: Bool) {
        typealias Dims = SessionListMetrics
        let tag = tag(of: row, isSelected: isSelected)
        let layout = titleLayout(of: row, in: rect, tag: tag)
        let isHovered = row.id == hoveredID
        if row.isFavourite || isSelected || isHovered {
            let icon = Dims.starIcon
            FavouriteStar.draw(
                in: NSRect(
                    x: layout.star.midX - icon / 2,
                    y: layout.star.midY - icon / 2,
                    width: icon,
                    height: icon
                ),
                isFavourite: row.isFavourite,
                outline: isHovered && isStarHovered ? Theme.Color.textBody : Theme.Color.textMuted
            )
        }
        if let tag, let tagRect = layout.tag {
            let path = NSBezierPath(
                roundedRect: tagRect.insetBy(dx: SessionLine.width / 2, dy: SessionLine.width / 2),
                xRadius: DesignTokens.Radius.xs,
                yRadius: DesignTokens.Radius.xs
            )
            Theme.Color.borderControl.nsColor.setStroke()
            path.lineWidth = SessionLine.width
            path.stroke()
            drawCentered(tag.text, in: tagRect, alignment: .center)
        }
        if let places = tag?.places, let placesRect = layout.places, placesRect.width > 0 {
            drawCentered(places, in: placesRect, alignment: .left)
        }
        let machine = actions.machine(row)
        if let machine, let machineRect = layout.machine {
            let path = NSBezierPath(
                roundedRect: machineRect.insetBy(dx: SessionLine.width / 2, dy: SessionLine.width / 2),
                xRadius: DesignTokens.Radius.xs,
                yRadius: DesignTokens.Radius.xs
            )
            machine.health.tone.frameColor.nsColor.setStroke()
            path.lineWidth = SessionLine.width
            if machine.health.tone == .offline { path.setLineDash(MachineMetrics.labelDash, count: 2, phase: 0) }
            path.stroke()
            drawCentered(machineLabel(machine), in: machineRect, alignment: .center)
        }
        let isFaint = machine.map { !$0.health.isReachable } ?? false
        drawMarked(
            row.summary.title,
            font: DesignTokens.Text.body.nsFont,
            color: isFaint ? Theme.Color.textMuted : (isSelected ? Theme.Color.textPrimary : Theme.Color.textBody),
            in: layout.title
        )
    }

    /// One line of `text` truncated to `rect`, with every match of the filter text on a highlight.
    private func drawMarked(_ text: String, font: NSFont, color: RGBA, in rect: NSRect) {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        let attributed = NSMutableAttributedString(
            string: line,
            attributes: [.font: font, .foregroundColor: color.nsColor]
        )
        let ranges = matchRanges(in: line)
        let height = attributed.size().height
        let y = rect.midY - height / 2
        for range in ranges {
            attributed.addAttribute(.foregroundColor, value: Theme.Color.textPrimary.nsColor, range: range)
            let before = attributed.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
            let width = attributed.attributedSubstring(from: range).size().width
            var mark = NSRect(x: rect.minX + before, y: y, width: width, height: height)
            mark = mark.intersection(rect.insetBy(dx: 0, dy: -height))
            guard !mark.isEmpty else { continue }
            Theme.Color.searchMatch.nsColor.setFill()
            let radius = SessionListMetrics.highlightRadius
            NSBezierPath(roundedRect: mark, xRadius: radius, yRadius: radius).fill()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        attributed.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attributed.length))
        attributed.draw(
            with: NSRect(x: rect.minX, y: y, width: rect.width, height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
    }

    private func matchRanges(in text: String) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var ranges: [NSRange] = []
        let source = text as NSString
        var search = NSRange(location: 0, length: source.length)
        while true {
            let found = source.range(of: needle, options: .caseInsensitive, range: search)
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            let next = found.location + found.length
            search = NSRange(location: next, length: source.length - next)
        }
        return ranges
    }

    private func drawStatus(_ status: AgentStatus, in rect: NSRect) {
        typealias Dims = SessionListMetrics
        let diameter = Metrics.dotLarge
        let dot = NSRect(x: rect.minX, y: rect.midY - diameter / 2, width: diameter, height: diameter)
        let style = status.dotStyle
        if style == .working {
            Theme.Color.statusWorkingHalo.nsColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -Metrics.haloWidth, dy: -Metrics.haloWidth)).fill()
        }
        if let fill = style.fill {
            fill.nsColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
        } else {
            let inset = Metrics.idleRingWidth / 2
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: inset, dy: inset))
            ring.lineWidth = Metrics.idleRingWidth
            Theme.Color.statusIdle.nsColor.setStroke()
            ring.stroke()
        }
        // A calm status shows its dot alone; the word is the column's tooltip.
        let word = status.shownWord(status.word)
        guard !word.isEmpty else { return }
        let color = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textBody
        var wordRect = rect
        wordRect.origin.x += diameter + Dims.markGap
        wordRect.size.width -= diameter + Dims.markGap
        drawCentered(
            NSAttributedString(
                string: word,
                attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: color.nsColor]
            ),
            in: wordRect,
            alignment: .left
        )
    }

    private func drawCentered(_ text: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment) {
        let size = text.size()
        let x: CGFloat =
            switch alignment {
            case .center: rect.midX - size.width / 2
            case .right: rect.maxX - size.width
            default: rect.minX
            }
        // A box exactly as wide as the measured text truncates its last letter; round up instead.
        text.draw(
            with: NSRect(
                x: max(rect.minX, x),
                y: rect.midY - size.height / 2,
                width: ceil(min(size.width, rect.width)),
                height: size.height
            ),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
    }

    // MARK: - Tooltips

    /// The status of a row that shows its dot alone, as its word; `nil` when the row shows the word itself.
    private func statusTip(of row: SessionRow) -> String? {
        if let machine = actions.machine(row), !machine.health.isReachable { return nil }
        guard let status = row.liveness.status, status.shownWord(status.word).isEmpty else { return nil }
        return status.word
    }

    /// Puts a tooltip over the status column of each row whose status shows its dot alone.
    private func resetStatusTips() {
        removeAllToolTips()
        for case .row(let row, let top) in entries where statusTip(of: row) != nil {
            let columns = columns(in: rowRect(of: row.id, top: top), actionsWidth: 0)
            addToolTip(columns.status, owner: self, userData: nil)
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        row(at: point).flatMap { statusTip(of: $0.row) } ?? ""
    }

    // MARK: - Mouse and keys

    private func row(at point: NSPoint) -> (row: SessionRow, top: CGFloat)? {
        for case .row(let row, let top) in entries where rowRect(of: row.id, top: top).contains(point) {
            return (row, top)
        }
        return nil
    }

    override func resetCursorRects() {
        for case .row(let row, let top) in entries { addPointingHand(over: rowRect(of: row.id, top: top)) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        resetTrackingArea([.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect])
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(at: nil)
    }

    /// Moves the hover to the row at `point`, redrawing the rows it leaves and enters.
    private func updateHover(at point: NSPoint?) {
        let hit = point.flatMap { row(at: $0) }
        var starHovered = false
        if let point, let (row, top) = hit {
            let before = hoveredID
            hoveredID = row.id
            starHovered = starRect(of: row, top: top)?.contains(point) == true
            hoveredID = before
        }
        let newID = hit?.row.id
        guard newID != hoveredID || starHovered != isStarHovered else { return }
        for case .row(let row, let top) in entries where row.id == hoveredID || row.id == newID {
            setNeedsDisplay(rowRect(of: row.id, top: top))
        }
        hoveredID = newID
        isStarHovered = starHovered
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let (row, top) = row(at: point) else { return }
        if starRect(of: row, top: top)?.contains(point) == true {
            // The second click of a double click would take the star off again.
            if event.clickCount == 1 { actions.toggleFavourite(row) }
        } else if event.clickCount == 2 {
            actions.open(row)
        } else {
            actions.select(row)
        }
    }

    /// Selects the row and opens its menu: the row's buttons, then the favourite item.
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let window, let (row, _) = row(at: convert(event.locationInWindow, from: nil)) else { return }
        actions.select(row)
        let favourite = MenuItem(FavouriteStar.menuTitle(isFavourite: row.isFavourite)) { [actions] in
            actions.toggleFavourite(row)
        }
        let items = buttonSpecs(for: row).map { spec in
            var item = MenuItem(spec.title, key: spec.key, hint: spec.hint, action: spec.run)
            item.isEnabled = spec.isEnabled
            return MenuEntry.item(item)
        }
        PopupMenu(items + [.divider, .item(favourite)], width: SessionListMetrics.rowMenuWidth)
            .show(in: window, anchor: nil, placement: .at(event.locationInWindow))
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .list }

    override func accessibilityLabel() -> String? { "Sessions" }

    /// A ``DrawnRowElement`` a row, named by its title, then the selected row's buttons.
    override func accessibilityChildren() -> [Any]? {
        let rows: [DrawnRowElement]
        if let rowElements {
            rows = rowElements.map(\.element)
        } else {
            let made = entries.compactMap { entry -> (id: String, element: DrawnRowElement)? in
                guard case .row(let row, let top) = entry else { return nil }
                let id = row.id
                let element = DrawnRowElement(
                    label: row.summary.title,
                    frame: rowRect(of: row.id, top: top),
                    parent: self,
                    isSelected: id == selectedID,
                    // The tag VoiceOver reads after the title: `ask conn.py · +1 file`.
                    value: row.ask.map { ["ask", $0.placesLabel].filter { !$0.isEmpty }.joined(separator: " ") }
                ) { [weak self] in self?.pick(id) ?? false }
                return (id, element)
            }
            rowElements = made
            rows = made.map(\.element)
        }
        return rows + (super.accessibilityChildren() ?? [])
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resetStatusTips()
        guard let rowElements else { return }
        let tops = Dictionary(
            entries.compactMap { entry -> (String, CGFloat)? in
                guard case .row(let row, let top) = entry else { return nil }
                return (row.id, top)
            },
            uniquingKeysWith: { first, _ in first }
        )
        for (id, element) in rowElements {
            if let top = tops[id] { element.setAccessibilityFrameInParentSpace(rowRect(of: id, top: top)) }
        }
    }

    /// Selects the row `id` as a click does; false when the list no longer shows it.
    private func pick(_ id: String) -> Bool {
        for case .row(let row, _) in entries where row.id == id {
            window?.makeFirstResponder(self)
            actions.select(row)
            return true
        }
        return false
    }
}

/// The tag after a row's title and, for a conversation about code, the code it was about.
private struct RowTag {
    var text: NSAttributedString
    /// Space on each side of the text inside the outline.
    var padding: CGFloat
    /// `conn.py · +1 file`, muted, after the tag.
    var places: NSAttributedString?
}
