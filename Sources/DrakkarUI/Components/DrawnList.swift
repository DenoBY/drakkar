import AppKit
import DrakkarCore

/// A row or a heading of a ``DrawnList``.
struct DrawnListItem: Equatable {
    /// The row's identity; `nil` for a heading, which a click passes by.
    var id: String?
    var height: CGFloat
    /// Space above the item.
    var gap: CGFloat = 0
    /// The name VoiceOver reads for the row, or the text of a heading.
    var label = ""
    var toolTip: String?
    /// False for a row a click does not pick, such as a branch another copy holds.
    var isEnabled = true

    /// A row a click picks, or one that is off and says why in `toolTip`.
    static func row(
        _ id: String,
        height: CGFloat,
        label: String,
        toolTip: String? = nil,
        isEnabled: Bool = true
    ) -> DrawnListItem {
        DrawnListItem(id: id, height: height, label: label, toolTip: toolTip, isEnabled: isEnabled)
    }

    /// A heading between rows, which VoiceOver reads as text.
    static func heading(_ text: String, height: CGFloat, gap: CGFloat = 0) -> DrawnListItem {
        DrawnListItem(id: nil, height: height, gap: gap, label: text)
    }
}

/// A scrolling list whose rows are drawn rather than made of views, for lists of thousands of rows.
///
/// Only the rows in view are drawn; another selection redraws two rows and moves the selected-row fill,
/// a real ``Surface`` under the drawing. A click picks a row on mouse up, as ``ClickableSurface`` does,
/// and leaves the keyboard where it was. To VoiceOver each row is a ``DrawnRowElement`` and each heading
/// with text a text. A header and a footer, such as a search field, are views that scroll with the rows.
final class DrawnList: NSView {
    /// Runs when a click or VoiceOver picks the row of that id, with where the click landed from the row's
    /// left edge; `nil` when VoiceOver picks it.
    var onPick: ((_ id: String, _ x: CGFloat?) -> Void)? {
        get { canvas.onPick }
        set { canvas.onPick = newValue }
    }
    /// A view above the rows that scrolls with them, and its height; set again, the same view keeps its place,
    /// and the typing in it.
    var header: (view: NSView, height: CGFloat)? {
        didSet { swap(oldValue?.view, for: header?.view) }
    }
    /// A view below the rows that scrolls with them, and its height.
    var footer: (view: NSView, height: CGFloat)? {
        didSet { swap(oldValue?.view, for: footer?.view) }
    }
    /// Draws the item at an index in its rectangle of the view it passes; true for the selected row.
    var drawItem: ((Int, NSRect, Bool, NSView) -> Void)? {
        get { canvas.drawItem }
        set { canvas.drawItem = newValue }
    }
    /// What VoiceOver reads after the name of the row at an index, such as its other columns; asked only
    /// when VoiceOver reads the list.
    var itemValue: ((Int) -> String?)? {
        get { canvas.itemValue }
        set { canvas.itemValue = newValue }
    }
    /// What VoiceOver offers on the row at an index besides the press, such as `Expand`; asked only when
    /// VoiceOver reads the list.
    var itemActions: ((Int) -> [String])? {
        get { canvas.itemActions }
        set { canvas.itemActions = newValue }
    }
    /// Runs when VoiceOver performs the action of that name, one of ``itemActions``, on the row of that id.
    var onAction: ((_ id: String, _ name: String) -> Void)? {
        get { canvas.onAction }
        set { canvas.onAction = newValue }
    }
    /// Runs when the pointer comes onto a row that can be picked, with its id, and `nil` when it leaves
    /// the rows: a list that lights the row under the pointer, as a menu does, selects it here.
    var onHover: ((_ id: String?) -> Void)? {
        get { canvas.onHover }
        set { canvas.onHover = newValue }
    }
    /// The width the rows, the header and the footer get: the list's, less a legacy scroller.
    var rowWidth: CGFloat { scroll.contentSize.width }
    private let scroll = ChromeScrollView()
    private let document = FlippedView()
    private let selection: Surface
    private let canvas: DrawnListCanvas

    /// Creates the list.
    ///
    /// - Parameters:
    ///   - label: What VoiceOver calls the list.
    ///   - selectionFill: The fill under the selected row.
    ///   - selectionRadius: The corner radius of that fill.
    init(
        label: String,
        selectionFill: RGBA = Theme.Color.surfaceSelected,
        selectionRadius: CGFloat = DesignTokens.Radius.sm
    ) {
        selection = Surface(background: selectionFill, cornerRadius: selectionRadius)
        canvas = DrawnListCanvas(label: label)
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // Rows end before a legacy scroller, not under it.
        scroll.tracksContentWidth = true
        scroll.documentView = document
        selection.isHidden = true
        canvas.autoresizingMask = [.width, .height]
        document.addSubview(selection)
        document.addSubview(canvas)
        addSubview(scroll)
        canvas.onSelectionRect = { [weak self] rect in self?.placeSelection(rect) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Shows `items` with the row `selectedID` selected.
    ///
    /// The same items with another selection redraw only the two rows; other items redraw what is in view.
    /// - Parameters:
    ///   - items: The rows and headings, top to bottom.
    ///   - selectedID: The selected row, `nil` for none.
    ///   - redraw: True when the drawing of the same items changed, such as the marked search text.
    func show(_ items: [DrawnListItem], selectedID: String?, redraw: Bool = false) {
        canvas.show(items, selectedID: selectedID, redraw: redraw)
        resizeDocument()
    }

    /// The rectangle of the row `id` in the list's coordinates, as scrolled now; `nil` when it is not shown.
    func rect(of id: String) -> NSRect? {
        canvas.rect(of: id).map { convert($0, from: canvas) }
    }

    /// Scrolls so the selected row is in view.
    func revealSelection() {
        guard let rect = canvas.selectedRect else { return }
        canvas.scrollToVisible(rect)
    }

    /// The height of the header, the items and the footer together.
    var contentHeight: CGFloat {
        (header?.height ?? 0) + canvas.contentHeight + (footer?.height ?? 0)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        resizeDocument()
    }

    private func swap(_ old: NSView?, for new: NSView?) {
        guard old !== new else {
            resizeDocument()
            return
        }
        old?.removeFromSuperview()
        if let new {
            // Follows the document's width as a legacy scroller comes and goes, as the canvas does.
            new.autoresizingMask = .width
            // Under the canvas, which stays the document's last view; the frames do not overlap.
            document.addSubview(new, positioned: .below, relativeTo: canvas)
        }
        resizeDocument()
    }

    private func resizeDocument() {
        let width = scroll.contentSize.width
        let top = header?.height ?? 0
        let height = max(contentHeight, scroll.contentSize.height)
        if document.frame.size != NSSize(width: width, height: height) {
            document.frame = NSRect(x: 0, y: 0, width: width, height: height)
        }
        header.map { setFrame(NSRect(x: 0, y: 0, width: width, height: $0.height), of: $0.view) }
        // Without a footer the canvas runs to the bottom, as the list does.
        let rows = footer == nil ? height - top : canvas.contentHeight
        setFrame(NSRect(x: 0, y: top, width: width, height: rows), of: canvas)
        footer.map { setFrame(NSRect(x: 0, y: top + rows, width: width, height: $0.height), of: $0.view) }
        placeSelection(canvas.selectedRect)
    }

    private func setFrame(_ frame: NSRect, of view: NSView) {
        if view.frame != frame { view.frame = frame }
    }

    private func placeSelection(_ rect: NSRect?) {
        guard let rect = rect?.offsetBy(dx: canvas.frame.minX, dy: canvas.frame.minY) else {
            selection.isHidden = true
            return
        }
        if selection.frame != rect { selection.frame = rect }
        selection.isHidden = false
    }
}

/// Draws the items of a ``DrawnList`` over its selected-row fill and stands in for them to VoiceOver.
private final class DrawnListCanvas: NSView, NSViewToolTipOwner {
    var onPick: ((String, CGFloat?) -> Void)?
    var drawItem: ((Int, NSRect, Bool, NSView) -> Void)?
    var itemValue: ((Int) -> String?)?
    var itemActions: ((Int) -> [String])?
    var onAction: ((String, String) -> Void)?
    var onSelectionRect: ((NSRect?) -> Void)?
    var onHover: ((String?) -> Void)? {
        didSet { updateTrackingAreas() }
    }
    /// The row under the pointer last told to ``onHover``.
    private var hoveredID: String?
    private var hoverArea: NSTrackingArea?
    private let label: String
    private var items: [DrawnListItem] = []
    private var tops: [CGFloat] = []
    private var indexByID: [String: Int] = [:]
    private var selectedID: String?
    /// The row a mouse down landed on; mouse up there picks it.
    private var pressedIndex: Int?
    private(set) var contentHeight: CGFloat = 0
    /// The rows and headings to VoiceOver, kept while the items stay the same; `nil` until asked for.
    private var elements: [(index: Int, element: NSAccessibilityElement)]?

    init(label: String) {
        self.label = label
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(_ items: [DrawnListItem], selectedID: String?, redraw: Bool) {
        let oldSelection = selectedRect
        if items != self.items {
            self.items = items
            var tops: [CGFloat] = []
            tops.reserveCapacity(items.count)
            var indexByID: [String: Int] = [:]
            var y: CGFloat = 0
            for (index, item) in items.enumerated() {
                y += item.gap
                tops.append(y)
                y += item.height
                if let id = item.id, indexByID[id] == nil { indexByID[id] = index }
            }
            self.tops = tops
            self.indexByID = indexByID
            contentHeight = y
            pressedIndex = nil
            // Elements of the old rows would name and press other rows now: VoiceOver reads the list again.
            elements = nil
            NSAccessibility.post(element: self, notification: .layoutChanged)
            self.selectedID = selectedID
            needsDisplay = true
            resetToolTips()
            window?.invalidateCursorRects(for: self)
        } else if redraw {
            self.selectedID = selectedID
            // What a row reads after its name may have changed with its drawing.
            elements = nil
            NSAccessibility.post(element: self, notification: .layoutChanged)
            needsDisplay = true
        } else if selectedID != self.selectedID {
            let wasSelected = self.selectedID.flatMap { indexByID[$0] }
            let isSelected = selectedID.flatMap { indexByID[$0] }
            if let elements {
                for (index, element) in elements where index == wasSelected || index == isSelected {
                    element.setAccessibilitySelected(index == isSelected)
                }
            }
            self.selectedID = selectedID
            if let oldSelection { setNeedsDisplay(oldSelection) }
            if let rect = selectedRect { setNeedsDisplay(rect) }
        }
        onSelectionRect?(selectedRect)
    }

    private func itemRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: tops[index], width: bounds.width, height: items[index].height)
    }

    func rect(of id: String) -> NSRect? {
        indexByID[id].map(itemRect)
    }

    var selectedRect: NSRect? {
        selectedID.flatMap { rect(of: $0) }
    }

    /// The items whose band crosses `minY...maxY`, found by halving: a list holds thousands.
    private func indices(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if tops[mid] + items[mid].height <= minY { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end < items.count, tops[end] < maxY { end += 1 }
        return low..<end
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let drawItem else { return }
        for index in indices(from: dirtyRect.minY, to: dirtyRect.maxY) {
            let isSelected = items[index].id != nil && items[index].id == selectedID
            drawItem(index, itemRect(index), isSelected, self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        guard widthChanged else { return }
        resetToolTips()
        onSelectionRect?(selectedRect)
        if let elements {
            for (index, element) in elements { element.setAccessibilityFrameInParentSpace(itemRect(index)) }
        }
    }

    // MARK: - Tooltips

    private func resetToolTips() {
        removeAllToolTips()
        for (index, item) in items.enumerated() where item.toolTip != nil {
            addToolTip(itemRect(index), owner: self, userData: nil)
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        row(at: point).flatMap { items[$0].toolTip } ?? ""
    }

    // MARK: - Mouse

    /// The row at `point`, off or not; `nil` over a heading or a gap.
    private func row(at point: NSPoint) -> Int? {
        let range = indices(from: point.y, to: point.y + 1)
        return range.first { items[$0].id != nil && itemRect($0).contains(point) }
    }

    override func resetCursorRects() {
        let visible = visibleRect
        for index in indices(from: visible.minY, to: visible.maxY) where isPickable(index) {
            addPointingHand(over: itemRect(index))
        }
    }

    private func isPickable(_ index: Int) -> Bool {
        items[index].id != nil && items[index].isEnabled
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard onHover != nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil)).flatMap { isPickable($0) ? $0 : nil }
        hover(index.flatMap { items[$0].id })
    }

    override func mouseExited(with event: NSEvent) {
        hover(nil)
    }

    private func hover(_ id: String?) {
        guard id != hoveredID else { return }
        hoveredID = id
        onHover?(id)
    }

    override func mouseDown(with event: NSEvent) {
        pressedIndex = row(at: convert(event.locationInWindow, from: nil)).flatMap { isPickable($0) ? $0 : nil }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed = pressedIndex else { return }
        pressedIndex = nil
        let point = convert(event.locationInWindow, from: nil)
        guard itemRect(pressed).contains(point), let id = items[pressed].id else { return }
        onPick?(id, point.x - itemRect(pressed).minX)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .list }

    override func accessibilityLabel() -> String? { label }

    /// A text a heading and a ``DrawnRowElement`` a row, made when VoiceOver first asks; a heading without
    /// text, such as a divider, VoiceOver passes by.
    override func accessibilityChildren() -> [Any]? {
        if let elements { return elements.map(\.element) }
        let made = items.indices.compactMap { index -> (index: Int, element: NSAccessibilityElement)? in
            let item = items[index]
            guard let id = item.id else { return item.label.isEmpty ? nil : (index, heading(index)) }
            let element = DrawnRowElement(
                label: item.label,
                frame: itemRect(index),
                parent: self,
                isSelected: id == selectedID,
                isEnabled: item.isEnabled,
                value: itemValue?(index),
                help: item.toolTip,
                actions: (itemActions?(index) ?? []).map { name in
                    (name, { @MainActor [weak self] in self?.perform(name, on: id) ?? false })
                }
            ) { [weak self] in self?.pick(id) ?? false }
            return (index, element)
        }
        elements = made
        return made.map(\.element)
    }

    private func heading(_ index: Int) -> NSAccessibilityElement {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityLabel(items[index].label)
        element.setAccessibilityParent(self)
        element.setAccessibilityFrameInParentSpace(itemRect(index))
        return element
    }

    /// Picks the row `id` as a click does; false when the list no longer shows it.
    private func pick(_ id: String) -> Bool {
        guard indexByID[id] != nil else { return false }
        onPick?(id, nil)
        return true
    }

    /// Runs the action `name` on the row `id`; false when the list no longer shows it.
    private func perform(_ name: String, on id: String) -> Bool {
        guard indexByID[id] != nil else { return false }
        onAction?(id, name)
        return true
    }
}
