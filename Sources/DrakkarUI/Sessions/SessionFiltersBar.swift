import AppKit
import DrakkarCore
import DrakkarState

/// The filters row above the Sessions list: text ⌘F, branch, Live only, sdk sessions, and the count.
final class SessionFiltersBar: Panel, NSTextFieldDelegate {
    /// Keys typed in the text field that move in the list: ↑ ↓ and ↵.
    var onListKey: ((ListKey) -> Void)?

    enum ListKey {
        case up
        case down
        case open
        /// Esc on an empty field: back to the list.
        case leave
    }

    private let store: SessionsStore
    private let queryBox = Panel(
        fill: Theme.Color.surfaceTerminal,
        border: Theme.Color.borderControl,
        radius: DesignTokens.Radius.sm
    )
    private let queryIcon = GlyphView(SessionGlyph.search, color: Theme.Color.textMuted)
    private let query = BareField(font: Typography.row, placeholder: "Filter by title or branch")
    private let clear = SessionButton(look: .icon, glyph: SessionGlyph.close, glyphSize: SessionListMetrics.clearIcon)
    private let queryKey = TextLabel("⌘F", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let branch = FilterSegments()
    private let liveOnly = FilterToggle("Live only", hint: "Only sessions running now")
    private let sdk = FilterToggle(
        "sdk sessions",
        hint: "Show sessions started by tools through the SDK (entrypoint sdk-cli), such as commit messages "
            + "and titles. Hidden by default."
    )
    private let shown = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init(store: SessionsStore) {
        self.store = store
        super.init(fill: Theme.Color.surfaceChrome, edges: [.bottom])
        query.delegate = self
        query.toolTip = "Filter by title, first prompt or branch (⌘F)"
        clear.iconColor = Theme.Color.textMuted
        clear.toolTip = "Clear text (Esc)"
        clear.onPress = { [weak self] in self?.setText("") }
        [queryIcon, query, clear, queryKey].forEach(queryBox.addSubview)
        branch.onPick = { [weak store] index in
            store?.filter.branch = SessionBranchFilter.allCases[index]
        }
        liveOnly.onFlip = { [weak store] in store?.filter.liveOnly.toggle() }
        sdk.onFlip = { [weak store] in store?.filter.showsSDK.toggle() }
        shown.alignment = .right
        [queryBox, branch, liveOnly, sdk, shown].forEach(addSubview)
    }

    /// Puts the cursor in the text filter (⌘F).
    func focusQuery() {
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    /// Shows the filters and counts of `listing`.
    func show(_ listing: SessionListing, mainName: String, hasBranches: Bool) {
        let filter = store.filter
        if query.stringValue != filter.text, query.currentEditor() == nil { query.stringValue = filter.text }
        let hasText = !filter.text.isEmpty
        clear.isHidden = !hasText
        queryBox.border = hasText ? Theme.Color.accent : Theme.Color.borderControl
        branch.isHidden = !hasBranches
        branch.show(
            ["All branches", mainName, "Workspaces"],
            hints: [
                "Sessions on any branch", "Sessions in your tab on \(mainName)",
                "Sessions in agent workspaces, removed ones included",
            ],
            selected: SessionBranchFilter.allCases.firstIndex(of: filter.branch) ?? 0
        )
        liveOnly.show(isOn: filter.liveOnly, count: listing.live)
        sdk.show(isOn: filter.showsSDK, count: listing.sdk)
        shown.stringValue = "\(listing.rows.count) of \(listing.searched)"
        needsLayout = true
    }

    private func setText(_ text: String) {
        query.stringValue = text
        store.filter.text = text
    }

    // MARK: - Text field

    func controlTextDidChange(_ notification: Notification) {
        store.filter.text = query.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            onListKey?(.up)
        case #selector(NSResponder.moveDown(_:)):
            onListKey?(.down)
        case #selector(NSResponder.insertNewline(_:)):
            onListKey?(.open)
        case #selector(NSResponder.cancelOperation(_:)):
            if query.stringValue.isEmpty { onListKey?(.leave) } else { setText("") }
        default:
            return false
        }
        return true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        typealias Dims = SessionListMetrics
        let height = bounds.height
        var x = Dims.filtersPadding
        queryBox.frame = NSRect(
            x: x,
            y: (height - Dims.queryHeight) / 2,
            width: min(Dims.queryWidth, bounds.width - x * 2),
            height: Dims.queryHeight
        )
        layoutQuery()
        x = queryBox.frame.maxX + Dims.filtersGap
        var controls: [NSView] = branch.isHidden ? [] : [branch]
        controls += [liveOnly, sdk]
        for control in controls {
            let size = control.fittingSize
            control.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            x += size.width + Dims.filtersGap
        }
        let width = shown.fittingWidth
        place(shown, x: bounds.width - Dims.filtersPadding - width, height: height, width: width)
    }

    private func layoutQuery() {
        typealias Dims = SessionListMetrics
        let box = queryBox.bounds
        let gap = Dims.filtersGap
        var x = Dims.queryPadding
        queryIcon.frame = NSRect(
            x: x,
            y: (box.height - Dims.queryIcon) / 2,
            width: Dims.queryIcon,
            height: Dims.queryIcon
        )
        x += Dims.queryIcon + gap
        let keyWidth = queryKey.fittingWidth
        let keyX = box.width - Dims.queryPadding - keyWidth
        queryBox.place(queryKey, x: keyX, height: box.height, width: keyWidth)
        var fieldEnd = keyX - gap
        if !clear.isHidden {
            clear.frame = NSRect(
                x: fieldEnd - Dims.clearSize,
                y: (box.height - Dims.clearSize) / 2,
                width: Dims.clearSize,
                height: Dims.clearSize
            )
            fieldEnd = clear.frame.minX - gap
        }
        let fieldHeight = query.fittingSize.height
        query.frame = NSRect(x: x, y: (box.height - fieldHeight) / 2, width: max(0, fieldEnd - x), height: fieldHeight)
    }

    override func mouseDown(with event: NSEvent) {
        if queryBox.frame.contains(convert(event.locationInWindow, from: nil)) { focusQuery() }
    }
}

/// An SVG icon of ``SessionGlyph`` at a fixed colour.
final class GlyphView: NSView {
    var data: String {
        didSet { needsDisplay = true }
    }
    var color: RGBA {
        didSet { needsDisplay = true }
    }

    init(_ data: String, color: RGBA) {
        self.data = data
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        SessionGlyph.draw(data, in: bounds, color: color.nsColor)
    }
}

/// The Branch filter: segments in a sunken track, the chosen one raised.
private final class FilterSegments: Panel {
    var onPick: ((Int) -> Void)?
    private var buttons: [Segment] = []

    init() {
        super.init(fill: Theme.Color.surfaceTerminal, border: Theme.Color.borderDivider, radius: DesignTokens.Radius.sm)
    }

    func show(_ titles: [String], hints: [String], selected: Int) {
        while buttons.count < titles.count {
            let index = buttons.count
            let segment = Segment()
            segment.onPress = { [weak self] in self?.onPick?(index) }
            buttons.append(segment)
            addSubview(segment)
        }
        for (index, button) in buttons.enumerated() {
            button.title = titles[index]
            button.toolTip = hints[index]
            button.isSelected = index == selected
        }
        needsLayout = true
    }

    override var fittingSize: NSSize {
        typealias Dims = SessionListMetrics
        let inner = buttons.map(\.fittingWidth).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * Dims.trackInset
        let edge = Dims.trackInset + SessionLine.width
        return NSSize(width: inner + edge * 2, height: Dims.segmentHeight + edge * 2)
    }

    override func layout() {
        super.layout()
        typealias Dims = SessionListMetrics
        var x = Dims.trackInset + SessionLine.width
        for button in buttons {
            let width = button.fittingWidth
            button.frame = NSRect(
                x: x,
                y: Dims.trackInset + SessionLine.width,
                width: width,
                height: Dims.segmentHeight
            )
            x += width + Dims.trackInset
        }
    }

    private final class Segment: Panel {
        var onPress: (() -> Void)?
        var title = "" {
            didSet { needsDisplay = true }
        }
        var isSelected = false {
            didSet { fill = isSelected ? Theme.Color.surfacePressed : nil }
        }

        init() {
            super.init(radius: SessionListMetrics.segmentRadius)
        }

        private var attributes: [NSAttributedString.Key: Any] {
            [
                .font: DesignTokens.Text.small.nsFont,
                .foregroundColor: (isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor,
            ]
        }

        var fittingWidth: CGFloat {
            ceil((title as NSString).size(withAttributes: attributes).width) + SessionListMetrics.segmentPadding * 2
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(
                at: NSPoint(x: SessionListMetrics.segmentPadding, y: (bounds.height - size.height) / 2),
                withAttributes: attributes
            )
        }

        override func resetCursorRects() {
            addPointingHand()
        }

        override func mouseDown(with event: NSEvent) {
            onPress?()
        }

        override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }

        override func accessibilityLabel() -> String? { title }
    }
}

/// A toggle button with a checkbox and a count: `☐ Live only 3`.
private final class FilterToggle: Panel {
    var onFlip: (() -> Void)?
    private let title: String
    private var isOn = false
    private var count = 0

    init(_ title: String, hint: String) {
        self.title = title
        super.init(border: Theme.Color.borderControl, radius: DesignTokens.Radius.sm)
        toolTip = hint
    }

    func show(isOn: Bool, count: Int) {
        guard isOn != self.isOn || count != self.count else { return }
        self.isOn = isOn
        self.count = count
        fill = isOn ? Theme.Color.surfacePressed : nil
        superview?.needsLayout = true
    }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [
            .font: DesignTokens.Text.small.nsFont,
            .foregroundColor: (isOn ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor,
        ]
    }

    private var countAttributes: [NSAttributedString.Key: Any] {
        [
            .font: DesignTokens.Text.monoSmall.nsFont,
            .foregroundColor: (isOn ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
        ]
    }

    override var fittingSize: NSSize {
        typealias Dims = SessionListMetrics
        let titleWidth = ceil((title as NSString).size(withAttributes: titleAttributes).width)
        let countWidth = ceil(("\(count)" as NSString).size(withAttributes: countAttributes).width)
        let width = Dims.togglePadding * 2 + Dims.toggleBox + Dims.toggleGap * 2 + titleWidth + countWidth
        return NSSize(width: width, height: Dims.toggleHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        typealias Dims = SessionListMetrics
        let side = Dims.toggleBox
        let box = NSRect(x: Dims.togglePadding, y: (bounds.height - side) / 2, width: side, height: side)
        let inset = Dims.toggleBoxBorder / 2
        let shape = NSBezierPath(
            roundedRect: box.insetBy(dx: inset, dy: inset),
            xRadius: Dims.toggleBoxRadius,
            yRadius: Dims.toggleBoxRadius
        )
        if isOn {
            Theme.Color.accent.nsColor.setFill()
            shape.fill()
        }
        (isOn ? Theme.Color.accent : Theme.Color.statusIdle).nsColor.setStroke()
        shape.lineWidth = Dims.toggleBoxBorder
        shape.stroke()
        if isOn {
            SessionGlyph.draw(
                SessionGlyph.tick,
                in: box.insetBy(dx: Dims.tickInset, dy: Dims.tickInset),
                color: Theme.Color.backdrop.nsColor,
                width: Dims.tickStroke
            )
        }
        var x = box.maxX + Dims.toggleGap
        let titleSize = (title as NSString).size(withAttributes: titleAttributes)
        (title as NSString).draw(
            at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2),
            withAttributes: titleAttributes
        )
        x += ceil(titleSize.width) + Dims.toggleGap
        let countText = "\(count)" as NSString
        let countSize = countText.size(withAttributes: countAttributes)
        countText.draw(at: NSPoint(x: x, y: (bounds.height - countSize.height) / 2), withAttributes: countAttributes)
    }

    override func resetCursorRects() {
        addPointingHand()
    }

    override func mouseDown(with event: NSEvent) {
        onFlip?()
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func accessibilityLabel() -> String? { title }

    override func accessibilityValue() -> Any? { isOn }
}
