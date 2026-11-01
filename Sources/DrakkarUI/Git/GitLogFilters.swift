import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the filters: chips 26 tall with `padding: 0 8px`, × 20,
/// popovers 270 wide (Paths 280), at most 262 tall, `padding: 6px`, 30 below the chip.
private enum FilterMetrics {
    static let chipHeight = Scale.length(26)
    static let chipPadding = Scale.length(8)
    static let chipClearPadding = Scale.length(4)
    static let clear: CGFloat = 20
    static let clearIcon: CGFloat = 10
    static let clearRight = Scale.length(3)
    static let chevron: CGFloat = 10
    static let valueMaxWidth = Scale.length(150)
    static let popoverWidth = Scale.length(270)
    static let pathsWidth = Scale.length(280)
    static let popoverMaxHeight = Scale.length(262)
    static let popoverPadding = Scale.length(6)
    static let popoverOffset = Scale.length(30)
    static let searchRow = Scale.length(30)
    static let labelRow = Scale.length(22)
    static let optionRow = Scale.length(28)
    static let checkRow = Scale.length(26)
    static let dividerMargin = Scale.length(4)
    static let icon: CGFloat = 13
    static let checkMark: CGFloat = 14
    /// A nested path row: files 24 in, folders 4.
    static let folderIndent = Scale.length(4)
    static let fileIndent = Scale.length(24)
    /// The date range: two fields 26 tall sharing the row, From/To labels above, Apply beside, `padding: 4px 8px 6px`,
    /// the fields under the rows' icons.
    static let rangeFieldHeight = Scale.length(26)
    static let rangeFont = Scale.font(11.5)
    static let rangeLabel = Scale.length(16)
    static let rangeInsets = NSEdgeInsets(
        top: Scale.length(4),
        left: 0,
        bottom: Scale.length(6),
        right: Scale.length(8)
    )
    static let hintPadding = NSEdgeInsets(
        top: Scale.length(6),
        left: Scale.length(8),
        bottom: Scale.length(2),
        right: Scale.length(8)
    )
}

/// One filter over a list: `Branch ▾`, or `Branch: main ×` once set.
///
/// Without its name (``showsName``) it shows the value alone, `main ×`, and names the filter in its tooltip.
package final class FilterChip: ClickableSurface {
    /// How a chip draws its value.
    enum ValueStyle: Equatable {
        /// Strong small text in text-primary: `Branch: main`.
        case strong
        /// Mono small text in a colour of its own, such as a label's: `Label: bug`.
        case mono(RGBA)
    }

    var onClear: (() -> Void)?
    /// Value shown while the filter is off, as `Branch: All ▾`; `nil` shows the name alone.
    var emptyValue: String?
    /// Shows `Branch:` before the value; off, the value stands alone and the tooltip reads `Branch: main`.
    var showsName = true {
        didSet {
            guard showsName != oldValue else { return }
            apply()
        }
    }
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let value = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: FilterMetrics.chevron, color: Theme.Color.textMuted)
    private let clear = ChromeButton(icon: .close, style: .toolbar)
    /// The value shown, or `emptyValue` while the filter is off.
    private var shown: String?
    package let name: String

    init(name: String) {
        self.name = name
        super.init(cornerRadius: DesignTokens.Radius.sm)
        use(.strong)
        clear.iconSize = FilterMetrics.clearIcon
        clear.toolTip = "Clear"
        clear.onPress = { [weak self] in self?.onClear?() }
        [label, value, chevron, clear].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the filter's value, `nil` while it is off, lit while it is set or its menu is open.
    func show(value text: String?, isOpen: Bool, style: ValueStyle = .strong) {
        shown = text ?? emptyValue
        use(style)
        value.stringValue = shown ?? ""
        chevron.isHidden = text != nil
        clear.isHidden = text == nil
        background = isOpen || text != nil ? Theme.Color.surfaceSelected : nil
        apply()
    }

    private func use(_ style: ValueStyle) {
        switch style {
        case .strong:
            value.use(DesignTokens.Text.small)
            value.font = DesignTokens.Text.bodyStrong.resized(to: DesignTokens.Text.small.size)
            value.color = Theme.Color.textPrimary
        case .mono(let color):
            value.use(DesignTokens.Text.monoSmall)
            value.color = color
        }
    }

    /// Puts the name before the value or into the tooltip.
    private func apply() {
        let spelled = shown.map { "\(name): \($0)" } ?? name
        label.stringValue = shown == nil ? name : "\(name):"
        label.isHidden = !showsName && shown != nil
        value.isHidden = shown == nil
        toolTip = showsName ? nil : spelled
        needsLayout = true
    }

    var fittingWidth: CGFloat { fittingWidth(showingName: showsName) }

    /// The width the chip fits with its name shown or not, as it shows now; `cuttingValue` leaves the value
    /// out: the narrowest the chip gets.
    func fittingWidth(showingName: Bool, cuttingValue: Bool = false) -> CGFloat {
        typealias Dims = FilterMetrics
        let showsLabel = showingName || shown == nil
        var width = Dims.chipPadding
        if showsLabel { width += label.fittingWidth }
        if shown != nil {
            if showsLabel { width += DesignTokens.Space.s4 }
            if !cuttingValue { width += min(value.fittingWidth, Dims.valueMaxWidth) }
        }
        if clear.isHidden {
            width += DesignTokens.Space.s4 + Dims.chevron + Dims.chipPadding
        } else {
            width += Dims.chipClearPadding + Dims.clear + Dims.clearRight
        }
        return ceil(width)
    }

    override package var fittingSize: NSSize {
        NSSize(width: fittingWidth, height: FilterMetrics.chipHeight)
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilterMetrics
        var x = Dims.chipPadding
        if !label.isHidden {
            place(label, x: x, height: bounds.height, width: label.fittingWidth)
            x += label.fittingWidth + DesignTokens.Space.s4
        }
        if !value.isHidden {
            // A chip narrower than it fits, in a narrow log, cuts its value.
            let width = max(0, min(value.fittingWidth, Dims.valueMaxWidth) - max(0, fittingWidth - bounds.width))
            place(value, x: x, height: bounds.height, width: width)
            x += width + DesignTokens.Space.s4
        }
        if clear.isHidden {
            chevron.frame = NSRect(
                x: x,
                y: (bounds.height - Dims.chevron) / 2,
                width: Dims.chevron,
                height: Dims.chevron
            )
        } else {
            clear.frame = NSRect(
                x: bounds.width - Dims.clearRight - Dims.clear,
                y: (bounds.height - Dims.clear) / 2,
                width: Dims.clear,
                height: Dims.clear
            )
        }
    }

    // VoiceOver names the filter even while the name is hidden, and reads the value apart from it.
    override package func isAccessibilityElement() -> Bool { true }
    override package func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    override package func accessibilityLabel() -> String? { name }
    override package func accessibilityValue() -> Any? { shown }
    override package func accessibilityChildren() -> [Any]? { clear.isHidden ? [] : [clear] }
}

/// What a filter popover shows: a search field on top, the rows, and a footer under them.
struct PopoverContent {
    /// The placeholder of the search field on top; `nil` for a popover without one.
    var search: String?
    var rows: [PopoverRow]
    var footer: PopoverFooter?
}

/// A row of a filter popover, drawn.
enum PopoverRow {
    case divider
    case label(String)
    /// A choice: check mark when on, icon, title, mono note.
    case option(title: String, icon: GitIcon, iconColor: RGBA, note: String?, isOn: Bool, action: () -> Void)
    /// A choice that changes the popover instead of closing it, such as `Select…` for a range.
    case expander(title: String, icon: GitIcon, note: String?, isOn: Bool, action: () -> Void)
    /// A choice with a checkbox that keeps the popover open, as several can be on: `☑ 📁 web  4`; without
    /// an icon its column stays empty.
    case tick(title: String, icon: GitIcon?, note: String?, isOn: Bool, toggle: () -> Void)
    /// A path with a checkbox; folders expand to their files.
    case check(
        title: String,
        icon: GitIcon,
        indent: CGFloat,
        state: GroupCheck,
        isOpen: Bool?,
        toggle: () -> Void,
        expand: () -> Void
    )
}

/// The end of a filter popover, made of views.
enum PopoverFooter {
    /// From and To fields with Apply, for a range of days; Apply passes the two days once both read as days.
    case range(from: String, to: String, apply: (Date, Date) -> Void)
    case hint(String)
}

/// A popover under a filter chip; its content comes from `content(query)` and is read again on demand.
package final class FilterPopover: Surface, NSTextFieldDelegate, OverlayMenu {
    private let contentFor: (String) -> PopoverContent
    private let width: CGFloat
    /// The rows, drawn: the Branch filter lists hundreds of branches and tags.
    private let list: DrawnList
    private let painter: PopoverRowPainter
    private var query = ""
    private let searchField = NSTextField()
    private weak var host: OverlayHost?
    private var onClose: (() -> Void)?
    private var pendingRebuild: Task<Void, Never>?
    /// The From and To fields shown under the rows, kept while their days stay the same.
    private var range: ShownRange?

    private struct ShownRange {
        let from: String
        let to: String
        let view: RangeRow
    }
    /// How long typing in the search pauses before the rows are read again.
    private static let typingPause = Duration.milliseconds(100)

    /// Creates the popover.
    ///
    /// - Parameters:
    ///   - width: The popover's width.
    ///   - label: What VoiceOver calls its rows, the name of the filter.
    ///   - content: The search field, rows and footer for the typed search.
    init(width: CGFloat, label: String, content: @escaping (String) -> PopoverContent) {
        contentFor = content
        self.width = width
        list = DrawnList(label: label)
        painter = PopoverRowPainter()
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        list.drawItem = { [weak self] index, rect, isSelected, view in
            self?.painter.draw(index, in: rect, isSelected: isSelected, view: view)
        }
        list.itemValue = { [weak self] index in self?.painter.spokenValue(index) }
        list.onPick = { [weak self] id, x in self?.pick(id, x: x) }
        list.itemActions = { [weak self] index in self?.painter.actions(index) ?? [] }
        list.onAction = { [weak self] id, _ in self?.disclose(id) }
        list.onHover = { [weak self] id in self?.hover(id) }
        addSubview(list)
        searchField.font = Typography.row
        searchField.textColor = Theme.Color.textPrimary.nsColor
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func width(paths: Bool) -> CGFloat {
        paths ? FilterMetrics.pathsWidth : FilterMetrics.popoverWidth
    }

    /// Shows the popover under `chip` in its window.
    func show(under chip: NSView, onClose: @escaping () -> Void) {
        guard let window = chip.window, let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        self.onClose = onClose
        rebuild()
        let origin = host.convert(NSPoint(x: chip.bounds.minX, y: chip.bounds.minY), from: chip)
        let height = min(FilterMetrics.popoverMaxHeight, list.contentHeight + FilterMetrics.popoverPadding * 2)
        var x = origin.x
        x = min(x, host.bounds.width - width - DesignTokens.Space.s8)
        var y = origin.y + FilterMetrics.popoverOffset
        if y + height > host.bounds.height - DesignTokens.Space.s8 {
            y = max(DesignTokens.Space.s8, origin.y - height - DesignTokens.Space.s4)
        }
        frame = NSRect(x: x, y: y, width: width, height: height)
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: searchField)
    }

    /// Closes the popover.
    package func close() {
        pendingRebuild?.cancel()
        guard let host else { return }
        self.host = nil
        host.dismiss(self)
        onClose?()
        onClose = nil
    }

    /// Reads the content again, keeping the typed search; rows drawn the same as before are not drawn again.
    func rebuild() {
        pendingRebuild?.cancel()
        let content = contentFor(query)
        if let placeholder = content.search {
            searchField.placeholderAttributedString = GitFormat.text(placeholder, Typography.row, Theme.Color.textMuted)
            list.header = (searchRow, FilterMetrics.searchRow)
        } else {
            list.header = nil
        }
        let redraw = painter.show(content.rows)
        list.footer = makeFooter(content.footer)
        if let hovered = hoveredID, !painter.hasRow(hovered) { hoveredID = nil }
        list.show(painter.items, selectedID: hoveredID, redraw: redraw)
        resizeToContent()
        needsLayout = true
    }

    private lazy var searchRow = SearchRow(field: searchField)

    /// The row under the pointer, lit as a menu lights it; the choice that is on keeps only its ✓.
    private var hoveredID: String?

    private func hover(_ id: String?) {
        hoveredID = id
        list.show(painter.items, selectedID: id)
    }

    private func pick(_ id: String, x: CGFloat?) {
        switch painter.row(id) {
        case .option(_, _, _, _, _, let action):
            close()
            action()
        case .expander(_, _, _, _, let action):
            action()
            rebuild()
        case .check(_, _, _, _, _, let toggle, let expand):
            // A click on the chevron opens the folder; VoiceOver opens it with its own action.
            if let x, painter.isDisclosure(x: x, of: id) { expand() } else { toggle() }
            rebuild()
        case .tick(_, _, _, _, let toggle):
            toggle()
            rebuild()
        case .divider, .label, nil:
            break
        }
    }

    /// Opens or closes the folder `id` for VoiceOver's `Expand` or `Collapse`.
    private func disclose(_ id: String) {
        guard case .check(_, _, _, _, _, _, let expand) = painter.row(id) else { return }
        expand()
        rebuild()
    }

    private func makeFooter(_ footer: PopoverFooter?) -> (view: NSView, height: CGFloat)? {
        typealias Dims = FilterMetrics
        switch footer {
        case .range(let from, let to, let apply):
            // The same days keep the fields, with what is typed there and the focus, through a git refresh.
            let view = range.flatMap { $0.from == from && $0.to == to ? $0.view : nil } ?? RangeRow(from: from, to: to)
            range = ShownRange(from: from, to: to, view: view)
            view.left = painter.iconX
            view.onApply = { [weak self] start, end in
                self?.close()
                apply(start, end)
            }
            return (view, Dims.rangeInsets.top + Dims.rangeLabel + Dims.rangeFieldHeight + Dims.rangeInsets.bottom)
        case .hint(let text):
            range = nil
            let hint = HintRow(text)
            // The list's own width, less a legacy scroller, once it is laid out.
            let rowWidth = list.rowWidth > 0 ? list.rowWidth : width - Dims.popoverPadding * 2
            return (hint, hint.height(forWidth: rowWidth))
        case nil:
            range = nil
            return nil
        }
    }

    private func resizeToContent() {
        guard let host else { return }
        let height = min(FilterMetrics.popoverMaxHeight, list.contentHeight + FilterMetrics.popoverPadding * 2)
        let maxY = host.bounds.height - DesignTokens.Space.s8
        frame = NSRect(x: frame.minX, y: min(frame.minY, maxY - height), width: frame.width, height: height)
    }

    override package func layout() {
        super.layout()
        let padding = FilterMetrics.popoverPadding
        list.frame = bounds.insetBy(dx: padding, dy: padding)
    }

    package func controlTextDidChange(_ notification: Notification) {
        query = searchField.stringValue
        pendingRebuild?.cancel()
        pendingRebuild = Task { [weak self] in
            try? await Task.sleep(for: Self.typingPause)
            guard !Task.isCancelled else { return }
            self?.rebuild()
        }
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        close()
        return true
    }

    override package func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// `⌕ Search branches` at the top of a popover.
private final class SearchRow: FlippedView {
    private let icon = IconView(.search, size: FilterMetrics.icon, color: Theme.Color.textMuted)
    private let field: NSTextField

    init(field: NSTextField) {
        self.field = field
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let size = FilterMetrics.icon
        icon.frame = NSRect(x: DesignTokens.Space.s8, y: (bounds.height - size) / 2, width: size, height: size)
        let x = DesignTokens.Space.s8 * 2 + size
        let height = field.fittingSize.height
        field.frame = NSRect(
            x: x,
            y: (bounds.height - height) / 2,
            width: bounds.width - x - DesignTokens.Space.s8,
            height: height
        )
    }
}

/// `Shows commits that touch any checked path` under the rows, wrapped to the width it is given.
private final class HintRow: FlippedView {
    private let label: TextLabel
    private static let padding = FilterMetrics.hintPadding

    init(_ text: String) {
        label = TextLabel(text, style: DesignTokens.Text.caption, color: Theme.Color.textMuted).wraps()
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let padding = Self.padding
        return padding.top + label.fittingHeight(width: width - padding.left - padding.right) + padding.bottom
    }

    override func layout() {
        super.layout()
        let padding = Self.padding
        label.frame = NSRect(
            x: padding.left,
            y: padding.top,
            width: bounds.width - padding.left - padding.right,
            height: bounds.height - padding.top - padding.bottom
        )
    }
}

/// How a row of a filter popover looks, without what it does: rows that look the same are not drawn again.
private enum PopoverLine: Equatable {
    case divider
    case label(String)
    case option(OptionLook)
    case tick(TickLook)
    case check(CheckLook)

    /// `✓ ⎇ main  HEAD`: a choice or an expander.
    struct OptionLook: Equatable {
        var title: String
        var icon: GitIcon
        var iconColor: RGBA
        var note: String?
        var isOn: Bool
    }

    /// `☑ 📁 web  4`: one of several choices.
    struct TickLook: Equatable {
        var title: String
        var icon: GitIcon?
        var note: String?
        var isOn: Bool
    }

    /// `› ☑ 📁 daemon/`: a path of the Paths filter.
    struct CheckLook: Equatable {
        var title: String
        var icon: GitIcon
        var indent: CGFloat
        var state: GroupCheck
        var isOpen: Bool?
    }

    init(_ row: PopoverRow) {
        switch row {
        case .divider:
            self = .divider
        case .label(let text):
            self = .label(text)
        case .option(let title, let icon, let iconColor, let note, let isOn, _):
            self = .option(OptionLook(title: title, icon: icon, iconColor: iconColor, note: note, isOn: isOn))
        case .expander(let title, let icon, let note, let isOn, _):
            self = .option(
                OptionLook(title: title, icon: icon, iconColor: Theme.Color.textMuted, note: note, isOn: isOn)
            )
        case .tick(let title, let icon, let note, let isOn, _):
            self = .tick(TickLook(title: title, icon: icon, note: note, isOn: isOn))
        case .check(let title, let icon, let indent, let state, let isOpen, _, _):
            self = .check(CheckLook(title: title, icon: icon, indent: indent, state: state, isOpen: isOpen))
        }
    }
}

/// Draws the rows of a filter popover: a divider, a group label, a choice, or a path with a checkbox.
private final class PopoverRowPainter {
    private(set) var items: [DrawnListItem] = []
    private var rows: [PopoverRow] = []
    private var lines: [PopoverLine] = []
    private var indexByID: [String: Int] = [:]
    /// Whether a choice is on, so the choices keep a column for its ✓; without one their icons start at the edge.
    private var hasCheckColumn = false
    private let label = TextStamp(style: DesignTokens.Text.labelCaps)
    private let title = TextStamp(font: Typography.row)
    private let note = TextStamp(style: DesignTokens.Text.monoSmall)
    private let tick = TextStamp(style: DesignTokens.Text.small)

    /// Takes the rows; true when they look different from the last ones.
    func show(_ rows: [PopoverRow]) -> Bool {
        self.rows = rows
        let lines = rows.map(PopoverLine.init)
        guard lines != self.lines else { return false }
        self.lines = lines
        hasCheckColumn = lines.contains { line in
            if case .option(let look) = line { look.isOn } else { false }
        }
        var items: [DrawnListItem] = []
        items.reserveCapacity(lines.count)
        var indexByID: [String: Int] = [:]
        for (index, line) in lines.enumerated() {
            switch line {
            case .divider:
                items.append(.heading("", height: FilterMetrics.dividerMargin * 2 + 1))
            case .label(let text):
                items.append(.heading(text, height: FilterMetrics.labelRow))
            case .option(let look):
                // With the title, a VoiceOver element that outlived its row cannot press the row now there.
                let id = "\(index):\(look.title)"
                items.append(.row(id, height: FilterMetrics.optionRow, label: look.title))
                indexByID[id] = index
            case .tick(let look):
                let id = "\(index):\(look.title)"
                items.append(.row(id, height: FilterMetrics.optionRow, label: look.title))
                indexByID[id] = index
            case .check(let look):
                let id = "\(index):\(look.title)"
                items.append(.row(id, height: FilterMetrics.checkRow, label: look.title))
                indexByID[id] = index
            }
        }
        self.items = items
        self.indexByID = indexByID
        return true
    }

    func row(_ id: String) -> PopoverRow? {
        indexByID[id].map { rows[$0] }
    }

    /// True while the rows have the row `id`.
    func hasRow(_ id: String) -> Bool {
        indexByID[id] != nil
    }

    /// The note of a choice, or the state of a path, as VoiceOver reads it after the name.
    func spokenValue(_ index: Int) -> String? {
        switch lines[index] {
        case .option(let look):
            // The list's selection is the row under the pointer; the choice that is on says so itself.
            let words = [look.isOn ? "selected" : nil, look.note].compactMap(\.self)
            return words.isEmpty ? nil : words.joined(separator: ", ")
        case .tick(let look):
            return [look.isOn ? "checked" : "not checked", look.note].compactMap(\.self).joined(separator: ", ")
        case .check(let look):
            let checked =
                switch look.state {
                case .all: "checked"
                case .some: "partly checked"
                case .none: "not checked"
                }
            guard let isOpen = look.isOpen else { return checked }
            return "\(checked), \(isOpen ? "expanded" : "collapsed")"
        case .divider, .label:
            return nil
        }
    }

    func draw(_ index: Int, in rect: NSRect, isSelected: Bool, view: NSView) {
        let margin = FilterMetrics.dividerMargin
        switch lines[index] {
        case .divider:
            Theme.Color.borderDivider.nsColor.setFill()
            NSRect(x: rect.minX + margin, y: rect.minY + margin, width: rect.width - margin * 2, height: 1).fill()
        case .label(let text):
            label.set(text, color: Theme.Color.textMuted)
            let x = rect.minX + DesignTokens.Space.s8
            label.draw(x: x, top: rect.minY, height: rect.height, width: rect.maxX - x, in: view)
        case .option(let look):
            drawOption(look, in: rect, view: view)
        case .tick(let look):
            drawTick(look, in: rect, view: view)
        case .check(let look):
            drawCheck(look, in: rect, view: view)
        }
    }

    private func drawTick(_ look: PopoverLine.TickLook, in rect: NSRect, view: NSView) {
        typealias Dims = FilterMetrics
        var x = rect.minX + DesignTokens.Space.s8
        GitTickBox.draw(look.isOn ? .all : .none, in: Self.square(GitMetrics.tickBox, x: x, in: rect))
        x += GitMetrics.tickBox + DesignTokens.Space.s8
        if let icon = look.icon {
            GitIconView.draw(icon, color: Theme.Color.textMuted, in: Self.square(Dims.icon, x: x, in: rect))
        }
        x += Dims.icon + DesignTokens.Space.s8
        let right = rect.maxX - DesignTokens.Space.s8
        var noteWidth: CGFloat = 0
        if let text = look.note, !text.isEmpty {
            note.set(text, color: Theme.Color.textMuted)
            noteWidth = note.fittingWidth
            note.draw(x: right - noteWidth, top: rect.minY, height: rect.height, width: noteWidth, in: view)
        }
        title.set(look.title, color: Theme.Color.textPrimary)
        let titleWidth = max(0, right - noteWidth - DesignTokens.Space.s8 - x)
        title.draw(x: x, top: rect.minY, height: rect.height, width: titleWidth, in: view)
    }

    /// Where the icons of the choices start in a row.
    var iconX: CGFloat {
        DesignTokens.Space.s8 + (hasCheckColumn ? FilterMetrics.checkMark + DesignTokens.Space.s8 : 0)
    }

    private func drawOption(_ look: PopoverLine.OptionLook, in rect: NSRect, view: NSView) {
        typealias Dims = FilterMetrics
        if look.isOn {
            // The ✓ of the menus of Settings and Workspace settings.
            tick.set("✓", color: Theme.Color.textBody)
            tick.draw(
                x: rect.minX + DesignTokens.Space.s8,
                top: rect.minY,
                height: rect.height,
                width: Dims.checkMark,
                in: view
            )
        }
        var x = rect.minX + iconX
        // A favourite's star and the current favourite's tag are solid, as in the branch menu.
        let fill = look.icon == .star || look.icon == .currentBranchFavourite ? look.iconColor : nil
        GitIconView.draw(look.icon, color: look.iconColor, fill: fill, in: Self.square(Dims.icon, x: x, in: rect))
        x += Dims.checkMark + DesignTokens.Space.s8
        let right = rect.maxX - DesignTokens.Space.s8
        var noteWidth: CGFloat = 0
        if let text = look.note, !text.isEmpty {
            note.set(text, color: look.isOn ? Theme.Color.textBody : Theme.Color.textMuted)
            noteWidth = note.fittingWidth
            note.draw(x: right - noteWidth, top: rect.minY, height: rect.height, width: noteWidth, in: view)
        }
        title.set(look.title, color: Theme.Color.textPrimary)
        let titleWidth = max(0, right - noteWidth - DesignTokens.Space.s8 - x)
        title.draw(x: x, top: rect.minY, height: rect.height, width: titleWidth, in: view)
    }

    /// `Expand` or `Collapse` for a folder, which VoiceOver offers beside the press that checks it.
    func actions(_ index: Int) -> [String] {
        guard case .check(let look) = lines[index], let isOpen = look.isOpen else { return [] }
        return [isOpen ? "Collapse" : "Expand"]
    }

    /// True when `x`, from the left edge of the row `id`, falls on the chevron of a folder or just past it.
    func isDisclosure(x: CGFloat, of id: String) -> Bool {
        guard let index = indexByID[id], case .check(let look) = lines[index], look.isOpen != nil else { return false }
        return x < look.indent + Self.chevronColumn + DesignTokens.Space.s4
    }

    /// The column of a path row that holds a folder's chevron.
    private static let chevronColumn = FilterMetrics.checkMark

    private func drawCheck(_ look: PopoverLine.CheckLook, in rect: NSRect, view: NSView) {
        typealias Dims = FilterMetrics
        var x = rect.minX + look.indent
        if let isOpen = look.isOpen {
            let chevron = Self.square(Dims.chevron, x: x + (Self.chevronColumn - Dims.chevron) / 2, in: rect)
            IconView.draw(isOpen ? .chevronDown : .chevronRight, color: Theme.Color.textMuted, in: chevron)
        }
        x += Self.chevronColumn + DesignTokens.Space.s6
        GitTickBox.draw(look.state, in: Self.square(GitMetrics.tickBox, x: x, in: rect))
        x += GitMetrics.tickBox + DesignTokens.Space.s8
        GitIconView.draw(look.icon, color: Theme.Color.textMuted, in: Self.square(Dims.icon, x: x, in: rect))
        x += Dims.icon + DesignTokens.Space.s8
        title.set(look.title, color: look.icon == .folder ? Theme.Color.textPrimary : Theme.Color.textBody)
        let titleWidth = max(0, rect.maxX - x - DesignTokens.Space.s8)
        title.draw(x: x, top: rect.minY, height: rect.height, width: titleWidth, in: view)
    }

    /// A square of `size` at `x`, centred in the height of `rect`.
    private static func square(_ size: CGFloat, x: CGFloat, in rect: NSRect) -> NSRect {
        NSRect(x: x, y: rect.minY + (rect.height - size) / 2, width: size, height: size)
    }
}

/// From and To fields of the date range, with Apply.
private final class RangeRow: FlippedView, NSTextFieldDelegate {
    /// Called with both days once they read as days; a field that does not gets a red border instead.
    var onApply: ((Date, Date) -> Void)?
    /// Where the fields start, under the icons of the rows above.
    var left: CGFloat = 0 {
        didSet { if left != oldValue { needsLayout = true } }
    }
    private let fromLabel = TextLabel("From", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let toLabel = TextLabel("To", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let from: FieldBox
    private let to: FieldBox
    private let apply = ChromeButton("Apply", style: .primary)

    init(from: String, to: String) {
        let font = DesignTokens.Text.monoSmall.resized(to: FilterMetrics.rangeFont)
        self.from = FieldBox(text: from, placeholder: "dd.mm.yy", font: font, padding: DesignTokens.Space.s6)
        self.to = FieldBox(text: to, placeholder: "dd.mm.yy", font: font, padding: DesignTokens.Space.s6)
        super.init(frame: .zero)
        apply.textFont = DesignTokens.Text.title.resized(to: DesignTokens.Text.small.size)
        apply.onPress = { [weak self] in self?.submit() }
        self.from.field.delegate = self
        self.to.field.delegate = self
        [fromLabel, toLabel, self.from, self.to, apply].forEach(addSubview)
    }

    private func submit() {
        let start = GitFormat.parseDay(from.field.stringValue)
        let end = GitFormat.parseDay(to.field.stringValue)
        from.isInvalid = start == nil
        to.isInvalid = end == nil
        guard let start, let end else { return }
        onApply?(start, end)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        for box in [from, to] where box.field === field { box.isInvalid = false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = FilterMetrics
        let gap = DesignTokens.Space.s6
        let applyWidth = apply.intrinsicContentSize.width
        // The fields share what Apply leaves, so it ends at the right inset as the rows' notes do.
        let fieldWidth = max(0, (bounds.width - left - Dims.rangeInsets.right - applyWidth - gap * 2) / 2).rounded(
            .down
        )
        let height = Dims.rangeFieldHeight
        var x = left
        let labelTop = Dims.rangeInsets.top
        let fieldTop = labelTop + Dims.rangeLabel
        for (label, box) in [(fromLabel, from), (toLabel, to)] {
            place(label, x: x, top: labelTop, height: Dims.rangeLabel, width: fieldWidth)
            box.frame = NSRect(x: x, y: fieldTop, width: fieldWidth, height: height)
            x += fieldWidth + gap
        }
        let applyX = bounds.width - Dims.rangeInsets.right - applyWidth
        apply.frame = NSRect(x: applyX, y: fieldTop, width: applyWidth, height: height)
    }
}
