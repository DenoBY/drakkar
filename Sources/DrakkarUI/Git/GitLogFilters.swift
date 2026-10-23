import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the filters: chips 26 tall with `padding: 0 8px`, × 20,
/// popovers 270 wide (Paths 280), at most 262 tall, `padding: 6px`, 30 below the chip.
private enum FilterMetrics {
    static let chipHeight: CGFloat = 26
    static let chipPadding: CGFloat = 8
    static let chipClearPadding: CGFloat = 4
    static let clear: CGFloat = 20
    static let clearIcon: CGFloat = 10
    static let clearRight: CGFloat = 3
    static let chevron: CGFloat = 10
    static let valueMaxWidth: CGFloat = 150
    static let popoverWidth: CGFloat = 270
    static let pathsWidth: CGFloat = 280
    static let popoverMaxHeight: CGFloat = 262
    static let popoverPadding: CGFloat = 6
    static let popoverOffset: CGFloat = 30
    static let searchRow: CGFloat = 30
    static let labelRow: CGFloat = 22
    static let optionRow: CGFloat = 28
    static let checkRow: CGFloat = 26
    static let dividerMargin: CGFloat = 4
    static let icon: CGFloat = 13
    static let checkMark: CGFloat = 14
    /// A nested path row: files 24 in, folders 4.
    static let folderIndent: CGFloat = 4
    static let fileIndent: CGFloat = 24
    /// The date range: two 76×26 fields, From/To labels above, Apply beside, `padding: 4px 8px 6px 30px`.
    static let rangeField = NSSize(width: 76, height: 26)
    static let rangeFont: Double = 11.5
    static let rangeLabel: CGFloat = 16
    static let rangeInsets = NSEdgeInsets(top: 4, left: 30, bottom: 6, right: 8)
    static let hintPadding = NSEdgeInsets(top: 6, left: 8, bottom: 2, right: 8)
}

/// One filter of the log: `Branch ▾`, or `Branch: main ×` once set.
package final class FilterChip: ClickableSurface {
    var onClear: (() -> Void)?
    /// Value shown while the filter is off, as `Branch: All ▾`; `nil` shows the name alone.
    var emptyValue: String?
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let value = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: FilterMetrics.chevron, color: Theme.Color.textMuted)
    private let clear = ChromeButton(icon: .close, style: .toolbar)
    private let name: String

    init(name: String, hint: String) {
        self.name = name
        super.init(cornerRadius: DesignTokens.Radius.sm)
        toolTip = hint
        value.font = DesignTokens.Text.bodyStrong.resized(to: DesignTokens.Text.small.size)
        clear.iconSize = FilterMetrics.clearIcon
        clear.toolTip = "Clear"
        clear.onPress = { [weak self] in self?.onClear?() }
        [label, value, chevron, clear].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(value text: String?, isOpen: Bool) {
        let shown = text ?? emptyValue
        label.stringValue = shown == nil ? name : "\(name):"
        value.stringValue = shown ?? ""
        value.isHidden = shown == nil
        chevron.isHidden = text != nil
        clear.isHidden = text == nil
        background = isOpen || text != nil ? Theme.Color.surfaceSelected : nil
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        typealias Dims = FilterMetrics
        var width = Dims.chipPadding + label.fittingWidth
        if !value.isHidden {
            width += DesignTokens.Space.s4 + min(value.fittingWidth, Dims.valueMaxWidth)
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
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
        x += label.fittingWidth + DesignTokens.Space.s4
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
}

/// A row of a filter popover.
enum PopoverRow {
    case search(String)
    case divider
    case label(String)
    /// A choice: check mark when on, icon, title, mono note.
    case option(title: String, icon: GitIcon, iconColor: RGBA, note: String?, isOn: Bool, action: () -> Void)
    /// A choice that changes the popover instead of closing it, such as `Select…` for a range.
    case expander(title: String, icon: GitIcon, note: String?, isOn: Bool, action: () -> Void)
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
    /// From and To fields with Apply, for a range of days; Apply passes the two days once both read as days.
    case range(from: String, to: String, apply: (Date, Date) -> Void)
    case hint(String)
}

/// A popover under a filter chip; its rows come from `rows(query)` and are built again on demand.
package final class FilterPopover: Surface, NSTextFieldDelegate, OverlayMenu {
    private let rowsFor: (String) -> [PopoverRow]
    private let width: CGFloat
    private let scroll = ChromeScrollView()
    private let content = FlippedView()
    private var views: [(NSView, CGFloat)] = []
    private var query = ""
    private let searchField = NSTextField()
    private weak var host: OverlayHost?
    private var onClose: (() -> Void)?
    private var pendingRebuild: Task<Void, Never>?
    /// How long typing in the search pauses before the rows are built: the Paths popover makes
    /// up to hundreds of rows, too many to make again on every key.
    private static let typingPause = Duration.milliseconds(100)

    init(width: CGFloat, rows: @escaping (String) -> [PopoverRow]) {
        rowsFor = rows
        self.width = width
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        dropShadow = DesignTokens.Shadow.menu
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        addSubview(scroll)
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
        let height = min(FilterMetrics.popoverMaxHeight, contentHeight + FilterMetrics.popoverPadding * 2)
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

    /// Builds the rows again, keeping the typed search.
    func rebuild() {
        pendingRebuild?.cancel()
        // The search row stays in place: taking it out of the window would end the typing in it.
        views.forEach { if $0.0 !== searchRow { $0.0.removeFromSuperview() } }
        views = rowsFor(query).map(makeView)
        views.forEach { if $0.0.superview !== content { content.addSubview($0.0) } }
        resizeToContent()
        needsLayout = true
    }

    private lazy var searchRow = SearchRow(field: searchField)

    private var contentHeight: CGFloat {
        views.reduce(0) { $0 + $1.1 }
    }

    private func makeView(_ row: PopoverRow) -> (NSView, CGFloat) {
        typealias Dims = FilterMetrics
        switch row {
        case .search(let placeholder):
            searchField.placeholderAttributedString = GitFormat.text(placeholder, Typography.row, Theme.Color.textMuted)
            return (searchRow, Dims.searchRow)
        case .divider:
            let line = Surface(background: Theme.Color.borderDivider)
            let holder = FlippedView()
            holder.addSubview(line)
            line.frame = NSRect(
                x: Dims.dividerMargin,
                y: Dims.dividerMargin,
                width: width - Dims.popoverPadding * 2 - Dims.dividerMargin * 2,
                height: 1
            )
            return (holder, Dims.dividerMargin * 2 + 1)
        case .label(let text):
            let label = TextLabel(text, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
            let holder = FlippedView()
            holder.addSubview(label)
            holder.place(label, x: DesignTokens.Space.s8, height: Dims.labelRow, width: width)
            return (holder, Dims.labelRow)
        case .option(let title, let icon, let iconColor, let note, let isOn, let action):
            let view = OptionRow(title: title, icon: icon, iconColor: iconColor, note: note, isOn: isOn)
            view.onClick = { [weak self] in
                self?.close()
                action()
            }
            return (view, Dims.optionRow)
        case .expander(let title, let icon, let note, let isOn, let action):
            let view = OptionRow(title: title, icon: icon, iconColor: Theme.Color.textMuted, note: note, isOn: isOn)
            view.onClick = { [weak self] in
                action()
                self?.rebuild()
                self?.resizeToContent()
            }
            return (view, Dims.optionRow)
        case .check(let title, let icon, let indent, let state, let isOpen, let toggle, let expand):
            let view = CheckRow(title: title, icon: icon, indent: indent, state: state, isOpen: isOpen)
            view.onToggle = { [weak self] in
                toggle()
                self?.rebuild()
            }
            view.onExpand = { [weak self] in
                expand()
                self?.rebuild()
                self?.resizeToContent()
            }
            return (view, Dims.checkRow)
        case .range(let from, let to, let apply):
            let view = RangeRow(from: from, to: to)
            view.onApply = { [weak self] start, end in
                self?.close()
                apply(start, end)
            }
            return (view, Dims.rangeInsets.top + Dims.rangeLabel + Dims.rangeField.height + Dims.rangeInsets.bottom)
        case .hint(let text):
            let label = TextLabel(text, style: DesignTokens.Text.caption, color: Theme.Color.textMuted).wraps()
            let holder = FlippedView()
            holder.addSubview(label)
            let inner = width - Dims.popoverPadding * 2 - Dims.hintPadding.left - Dims.hintPadding.right
            let height = label.fittingHeight(width: inner)
            label.frame = NSRect(x: Dims.hintPadding.left, y: Dims.hintPadding.top, width: inner, height: height)
            return (holder, Dims.hintPadding.top + height + Dims.hintPadding.bottom)
        }
    }

    private func resizeToContent() {
        guard let host else { return }
        let height = min(FilterMetrics.popoverMaxHeight, contentHeight + FilterMetrics.popoverPadding * 2)
        let maxY = host.bounds.height - DesignTokens.Space.s8
        frame = NSRect(x: frame.minX, y: min(frame.minY, maxY - height), width: frame.width, height: height)
    }

    override package func layout() {
        super.layout()
        let padding = FilterMetrics.popoverPadding
        scroll.frame = bounds.insetBy(dx: padding, dy: padding)
        let inner = scroll.frame.width
        var y: CGFloat = 0
        for (view, height) in views {
            view.frame = NSRect(x: 0, y: y, width: inner, height: height)
            y += height
        }
        content.frame = NSRect(x: 0, y: 0, width: inner, height: y)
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

/// `✓ ⎇ main  HEAD`: a choice of a popover.
private final class OptionRow: ClickableSurface {
    private let check = GitIconView(.check, color: Theme.Color.accent)
    private let icon: GitIconView
    private let title: TextLabel
    private let note: TextLabel

    init(title: String, icon: GitIcon, iconColor: RGBA, note: String?, isOn: Bool) {
        self.icon = GitIconView(icon, color: iconColor)
        self.title = TextLabel(title, font: Typography.row, color: Theme.Color.textPrimary)
        self.note = TextLabel(
            note ?? "",
            style: DesignTokens.Text.monoSmall,
            color: isOn ? Theme.Color.textBody : Theme.Color.textMuted
        )
        super.init(background: isOn ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        check.isHidden = !isOn
        [check, self.icon, self.title, self.note].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = FilterMetrics
        var x = DesignTokens.Space.s8
        check.frame = NSRect(
            x: x,
            y: (bounds.height - Dims.checkMark) / 2,
            width: Dims.checkMark,
            height: Dims.checkMark
        )
        x += Dims.checkMark + DesignTokens.Space.s8
        icon.frame = NSRect(x: x, y: (bounds.height - Dims.icon) / 2, width: Dims.icon, height: Dims.icon)
        x += Dims.checkMark + DesignTokens.Space.s8
        let noteWidth = note.stringValue.isEmpty ? 0 : note.fittingWidth
        let right = bounds.width - DesignTokens.Space.s8
        place(note, x: right - noteWidth, height: bounds.height, width: noteWidth)
        place(title, x: x, height: bounds.height, width: max(0, right - noteWidth - DesignTokens.Space.s8 - x))
    }
}

/// `› ☑ 📁 daemon/`: a path of the Paths filter.
private final class CheckRow: ClickableSurface {
    var onToggle: (() -> Void)?
    var onExpand: (() -> Void)?
    private let chevron: IconView
    private let box = GitTickBox()
    private let icon: GitIconView
    private let title: TextLabel
    private let indent: CGFloat
    private let expandable: Bool

    init(title: String, icon: GitIcon, indent: CGFloat, state: GroupCheck, isOpen: Bool?) {
        chevron = IconView(
            isOpen == true ? .chevronDown : .chevronRight,
            size: FilterMetrics.chevron,
            color: Theme.Color.textMuted
        )
        self.icon = GitIconView(icon, color: Theme.Color.textMuted)
        self.title = TextLabel(
            title,
            font: Typography.row,
            color: icon == .folder ? Theme.Color.textPrimary : Theme.Color.textBody
        )
        self.indent = indent
        expandable = isOpen != nil
        super.init(cornerRadius: DesignTokens.Radius.sm)
        box.state = state
        chevron.isHidden = !expandable
        [chevron, box, self.icon, self.title].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var chevronColumn: CGFloat { FilterMetrics.checkMark }

    override func layout() {
        super.layout()
        typealias Dims = FilterMetrics
        var x = indent
        chevron.frame = NSRect(
            x: x + (chevronColumn - Dims.chevron) / 2,
            y: (bounds.height - Dims.chevron) / 2,
            width: Dims.chevron,
            height: Dims.chevron
        )
        x += chevronColumn + DesignTokens.Space.s6
        box.frame = NSRect(
            x: x,
            y: (bounds.height - GitMetrics.tickBox) / 2,
            width: GitMetrics.tickBox,
            height: GitMetrics.tickBox
        )
        x += GitMetrics.tickBox + DesignTokens.Space.s8
        icon.frame = NSRect(x: x, y: (bounds.height - Dims.icon) / 2, width: Dims.icon, height: Dims.icon)
        x += Dims.icon + DesignTokens.Space.s8
        place(title, x: x, height: bounds.height, width: max(0, bounds.width - x - DesignTokens.Space.s8))
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        if expandable, point.x < indent + chevronColumn + DesignTokens.Space.s4 {
            onExpand?()
        } else {
            onToggle?()
        }
    }
}

/// From and To fields of the date range, with Apply.
private final class RangeRow: FlippedView, NSTextFieldDelegate {
    /// Called with both days once they read as days; a field that does not gets a red border instead.
    var onApply: ((Date, Date) -> Void)?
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
        let field = Dims.rangeField
        var x = Dims.rangeInsets.left
        let labelTop = Dims.rangeInsets.top
        let fieldTop = labelTop + Dims.rangeLabel
        for (label, box) in [(fromLabel, from), (toLabel, to)] {
            place(label, x: x, top: labelTop, height: Dims.rangeLabel, width: field.width)
            box.frame = NSRect(x: x, y: fieldTop, width: field.width, height: field.height)
            x += field.width + DesignTokens.Space.s6
        }
        apply.frame = NSRect(x: x, y: fieldTop, width: apply.intrinsicContentSize.width, height: field.height)
    }
}
