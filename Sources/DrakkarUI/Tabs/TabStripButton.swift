import AppKit
import DrakkarCore
import DrakkarModel

struct TabFace {
    enum Mark: Equatable {
        case agent(AgentKind)
        case shell
        case file(String)
        case glyph(String)
    }

    struct Note {
        var text: String
        var color = Theme.Color.textMuted
        var tip: String?
    }

    enum Reach: Equatable {
        case row
        case places(ClosedRange<Int>)
        case fixed
    }

    let id: UUID
    var mark: Mark
    var name: String
    var isPreview = false
    var note: Note?
    /// What the dot of ▾ counts while the tab is out of sight.
    var status = AgentStatus.idle
    var dot = DotStyle.hidden
    var unseenRing: DotStyle?
    var dotTip: String?
    var paneCount = 1
    var hasUnsavedEdits = false
    /// The tooltip; without one a name that is cut shows whole.
    var tip: String?
    var closeTip = "Close tab"
    /// Set while the tab is renamed: the automatic name, which an emptied field gives back.
    var renamePlaceholder: String?
    var reach = Reach.row
}

/// The text and selection of a rename field, for the field that takes its place.
struct RenameDraft: Equatable {
    let text: String
    /// The selection, while the field had the keyboard.
    let selection: NSRange?

    static func selectingAll(of text: String) -> RenameDraft {
        RenameDraft(text: text, selection: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Puts the text into `field`; focus and selection too when the old field had them, so a field
    /// left for another view does not take the keyboard back.
    func restore(into field: NSTextField) {
        field.stringValue = text
        guard let selection, field.window?.makeFirstResponder(field) == true else { return }
        field.currentEditor()?.selectedRange = selection
    }
}

extension RenameDraft {
    init(of field: NSTextField) {
        self.init(text: field.stringValue, selection: field.currentEditor()?.selectedRange)
    }
}

final class TabButton: Surface {
    let face: TabFace
    private weak var row: TabStripRow?
    private let icon: NSView
    private let name: TextLabel
    private let note: TextLabel
    private let dot = StatusDotView(diameter: Metrics.dotMedium)
    private let count: TextLabel
    private let accentLine = Surface(background: Theme.Color.accent)
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private var renameField: FieldBox?
    private let isSelected: Bool
    var isDropTarget = false {
        didSet {
            guard isDropTarget != oldValue else { return }
            background = isDropTarget ? Theme.Color.surfaceSelected : (isSelected ? Theme.Color.surfaceTerminal : nil)
            border = isDropTarget ? Theme.Color.accent : nil
        }
    }
    /// How far a dragged pane's wait to open this tab has gone, as a bar filling along the bottom.
    var hoverFraction: CGFloat? {
        didSet {
            guard hoverFraction != oldValue else { return }
            hoverBar.isHidden = hoverFraction == nil
            needsLayout = true
        }
    }
    private let hoverBar = Surface(background: Theme.Color.statusWaiting)
    private var hovering = false {
        didSet { updateClose() }
    }

    init(_ face: TabFace, isSelected: Bool, renameDraft draft: RenameDraft?, row: TabStripRow) {
        self.face = face
        self.row = row
        self.isSelected = isSelected
        let isAgent = if case .agent = face.mark { true } else { false }
        let nameColor =
            isSelected ? Theme.Color.textPrimary : (isAgent ? Theme.Color.textBody : Theme.Color.textMuted)
        icon = Self.icon(of: face.mark, nameColor: nameColor)
        let nameFont = DesignTokens.Text.body.nsFont
        name = TextLabel(
            face.name,
            font: face.isPreview ? NSFontManager.shared.convert(nameFont, toHaveTrait: .italicFontMask) : nameFont,
            color: nameColor
        )
        note = TextLabel(
            face.note?.text ?? "",
            style: DesignTokens.Text.monoSmall,
            color: face.note?.color ?? Theme.Color.textMuted
        )
        count = TextLabel(
            face.paneCount > 1 ? "\(face.paneCount) panes" : "",
            style: DesignTokens.Text.caption,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceTerminal : nil)
        showsPointingHand = true
        dividers = [.right]
        note.toolTip = face.note?.tip
        dot.style = face.dot
        // The ring draws in the gap around the dot, so the tab keeps its width when it goes.
        dot.unseenRing = face.unseenRing
        dot.toolTip = face.dotTip
        close.iconSize = StripMetrics.closeIcon
        close.toolTip = face.closeTip
        close.takesFirstClick = row.takesFirstClick
        close.onPress = { [weak self] in self?.send(.close) }
        close.restingDot = face.hasUnsavedEdits ? Theme.Color.textMuted : nil
        toolTip = face.tip ?? (name.fittingWidth > StripMetrics.nameMaxWidth ? face.name : nil)
        [icon, name, note, dot, count, close, accentLine, hoverBar].forEach(addSubview)
        accentLine.isHidden = !isSelected
        hoverBar.isHidden = true
        if let placeholder = face.renamePlaceholder {
            startRename(draft ?? .selectingAll(of: face.name), placeholder: placeholder)
        }
        updateClose()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func icon(of mark: TabFace.Mark, nameColor: RGBA) -> NSView {
        switch mark {
        case .agent(let kind):
            TextLabel(mark: kind, font: Typography.glyph)
        case .shell:
            IconView(.terminal, size: StripMetrics.icon, color: Theme.Color.textMuted)
        case .file(let name):
            FileIconView(
                FileIconContent(fileName: name),
                outlineSize: FilesMetrics.tabIcon,
                outlineColor: nameColor
            )
        case .glyph(let glyph):
            TextLabel(glyph, font: Typography.glyph, color: Theme.Color.textMuted)
        }
    }

    private func send(_ action: TabAction) {
        row?.send(.tab(face.id, action))
    }

    var renameDraft: RenameDraft? {
        pendingDraft ?? renameField.map { RenameDraft(of: $0.field) }
    }

    /// The draft the field takes once in the window; a button made again before that passes it on.
    private var pendingDraft: RenameDraft?

    private func startRename(_ draft: RenameDraft, placeholder: String) {
        let field = FieldBox(
            text: draft.text,
            placeholder: placeholder,
            font: DesignTokens.Text.body.nsFont,
            padding: DesignTokens.Space.s6
        )
        field.showsFocus = true
        field.field.delegate = self
        addSubview(field)
        renameField = field
        pendingDraft = draft
        updateClose()
        // In the window only once the row adds the button.
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field else { return }
            self.pendingDraft = nil
            draft.restore(into: field.field)
        }
    }

    private var iconColumn: CGFloat {
        icon is FileIconView ? FileIcon.slot : StripMetrics.glyphColumn
    }

    var fittingWidth: CGFloat {
        typealias Dims = StripMetrics
        // The × keeps its room on every tab, so names do not move when it shows.
        var width =
            Dims.tabPadding + iconColumn + DesignTokens.Space.s8 + min(name.fittingWidth, Dims.nameMaxWidth)
            + Dims.closeGap
            + Dims.closeButton + Dims.closeRightPadding
        if !note.stringValue.isEmpty { width += DesignTokens.Space.s6 + note.fittingWidth }
        if dot.style != .hidden { width += DesignTokens.Space.s8 + Metrics.dotMedium }
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        if renameField != nil { width = max(width, Dims.renameMinWidth) }
        return ceil(width)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        accentLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activeTabLine)
        let bar = PaneDragMetrics.hoverBarHeight
        hoverBar.frame = NSRect(x: 0, y: height - bar, width: bounds.width * (hoverFraction ?? 0), height: bar)
        typealias Dims = StripMetrics
        var x = Dims.tabPadding
        let iconSize = icon is IconView ? Dims.icon : iconColumn
        if let label = icon as? TextLabel {
            place(label, x: x, height: height, width: Dims.glyphColumn)
        } else {
            icon.frame = NSRect(x: x, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        }
        x += iconColumn + DesignTokens.Space.s8
        let closeX = bounds.width - Dims.closeRightPadding - Dims.closeButton
        close.frame = NSRect(
            x: closeX,
            y: (height - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )
        if let renameField {
            renameField.frame = NSRect(
                x: x - Dims.renamePull,
                y: (height - Dims.renameHeight) / 2,
                width: bounds.width - x - Dims.renameRight,
                height: Dims.renameHeight
            )
            name.isHidden = true
            note.isHidden = true
            return
        }
        let noteWidth = note.stringValue.isEmpty ? 0 : DesignTokens.Space.s6 + note.fittingWidth
        let trailing =
            noteWidth + (dot.style == .hidden ? 0 : DesignTokens.Space.s8 + Metrics.dotMedium)
            + (count.stringValue.isEmpty ? 0 : DesignTokens.Space.s8 + count.fittingWidth)
        let nameWidth = min(name.fittingWidth, Dims.nameMaxWidth, max(0, closeX - Dims.closeGap - x - trailing))
        place(name, x: x, height: height, width: nameWidth)
        x += nameWidth
        if noteWidth > 0 {
            place(note, x: x + DesignTokens.Space.s6, height: height, width: note.fittingWidth)
            x += noteWidth
        }
        if dot.style != .hidden {
            x += DesignTokens.Space.s8
            dot.frame = NSRect(
                x: x,
                y: (height - Metrics.dotMedium) / 2,
                width: Metrics.dotMedium,
                height: Metrics.dotMedium
            )
            x += Metrics.dotMedium
        }
        if !count.stringValue.isEmpty {
            place(count, x: x + DesignTokens.Space.s8, height: height, width: count.fittingWidth)
        }
    }

    private func updateClose() {
        close.isHidden = renameField != nil || !(isSelected || hovering || close.restingDot != nil)
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
        hovering = isMouseInside
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        guard renameField == nil else { return }
        send(.activate)
        if event.clickCount == 2 { send(.keep) }
        row?.trackPress(on: face, from: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { row?.takesFirstClick == true }

    override var mouseDownCanMoveWindow: Bool { false }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        note.stringValue.isEmpty ? name.stringValue : "\(name.stringValue) \(note.stringValue)"
    }

    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityPerformPress() -> Bool {
        guard renameField == nil else { return false }
        send(.activate)
        return true
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, renameField == nil { send(.close) }
    }

    override func rightMouseDown(with event: NSEvent) {
        send(.showMenu(at: event.locationInWindow))
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

extension TabButton: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            send(.rename(to: control.stringValue))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            send(.cancelRename)
            return true
        default:
            return false
        }
    }
}
