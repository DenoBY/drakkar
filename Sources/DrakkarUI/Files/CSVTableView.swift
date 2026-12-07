import AppKit
import DrakkarCore
import DrakkarState

/// The table of a CSV or TSV file in Split and Preview: the filter strip, then the rows under their header.
///
/// The header sorts, the filter keeps the rows with its text, a click selects a cell or a row's number its row,
/// and ⌘C copies what is selected. The text is read elsewhere and handed in with ``show(_:isDetected:widths:resets:)``.
package final class CSVTableView: FlippedView, NSTextFieldDelegate {
    /// The pasteboard ⌘C copies to; a scenario gives its own, to leave the user's alone.
    package var pasteboard: NSPasteboard = .general
    /// Runs with what the table shows, for the status bar.
    var onFacts: ((TableFacts?) -> Void)?
    /// Runs with the widths dragged, by column, once a drag ends or a column fits again.
    var onWidths: (([Int: Double]) -> Void)?
    /// Runs as the user scrolls the rows, with the source line that goes at the top of the code beside them.
    var onScrolled: ((Double) -> Void)?
    /// Runs on Esc in the rows with nothing selected.
    var onEscape: (() -> Void)?
    /// The words in place of an empty table: a CSV file's by default.
    var emptyWords = (title: "Nothing to preview", hint: "The file is empty; what you type shows up here.") {
        didSet { if shown != nil { showEmptyWords() } }
    }

    let grid = CSVGrid()
    private let scroll = ChromeScrollView()
    private let header: CSVHeaderRuler
    private let numbers: CSVNumberRuler
    private let filterBar = Surface(background: Theme.Color.surfaceTerminal)
    private let fieldBox = FieldSurface()
    private let searchIcon = IconView(.search, size: FilesMetrics.tabIcon, color: Theme.Color.textMuted)
    private let field = PlainField(font: FilesFonts.findField, placeholder: "Filter rows")
    private let findKey = TextLabel("⌘F", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let clear = ChromeButton(icon: .close, style: .tabClose)
    private let emptyTitle = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    private let emptyHint = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)

    /// What is shown; `nil` until the first text is read.
    private(set) var shown: CSVLayout?
    private var isDetected = true
    /// The filter's index of the shown table, made the first time the filter has text.
    private var search: CSVSearch?
    /// Each column's width by its content.
    private var fittedWidths: [CGFloat] = []
    /// Widths dragged, by column.
    private var draggedWidths: [Int: Double] = [:]
    private var orderTask: Task<Void, Never>?
    /// True while the rows scroll to follow the code, so they do not drive it back.
    private var isFollowing = false

    /// Tables up to this many rows sort and filter at once; larger ones off the main actor.
    private static let rowsOrderedAtOnce = 5000

    override init(frame: NSRect) {
        header = CSVHeaderRuler(scrollView: scroll)
        numbers = CSVNumberRuler(scrollView: scroll)
        super.init(frame: frame)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = grid
        scroll.horizontalRulerView = header
        scroll.verticalRulerView = numbers
        scroll.hasHorizontalRuler = true
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        for ruler in [header, numbers] as [NSRulerView] { ruler.clientView = nil }
        header.owner = self
        header.grid = grid
        numbers.owner = self
        numbers.grid = grid
        grid.owner = self
        filterBar.dividers = [.bottom]
        fieldBox.input = field
        field.delegate = self
        field.setAccessibilityLabel("Filter rows")
        clear.iconSize = FilesMetrics.tabCloseIcon
        clear.toolTip = "Clear (Esc)"
        clear.setAccessibilityLabel("Clear the filter")
        clear.onPress = { [weak self] in
            self?.setFilter("")
            self?.focusFilter()
        }
        [searchIcon, field, findKey, clear].forEach(fieldBox.addSubview)
        filterBar.addSubview(fieldBox)
        [scroll, filterBar, emptyTitle, emptyHint].forEach(addSubview)
        emptyTitle.alignment = .center
        emptyHint.alignment = .center
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        paintField()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        orderTask?.cancel()
    }

    /// The view that takes the keyboard: the rows.
    package var keyView: NSView { grid }

    /// True while the keyboard is in the table: its rows or its filter.
    var hasKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    // MARK: - Showing a table

    /// Shows `table`, keeping the filter, and the sort while the column is still there.
    ///
    /// - Parameters:
    ///   - table: The text read as a table.
    ///   - isDetected: True when its delimiter was found in the text, false when it was picked.
    ///   - widths: Widths dragged, by column.
    ///   - resets: True for another delimiter: the sort goes and the rows scroll to the top.
    func show(_ table: CSVTable, isDetected: Bool, widths: [Int: Double], resets: Bool) {
        let old = shown
        let layout = CSVLayout(table: table)
        if !resets, let sort = old?.sort, sort.column < table.columnCount { layout.sort = sort }
        layout.query = CSVSearch.query(field.stringValue)
        self.isDetected = isDetected
        search = nil
        draggedWidths = widths
        fittedWidths = table.widestCharacters.map { CSVText.fittedWidth(characters: $0) }
        shown = layout
        layout.setWidths(columnWidths())
        grid.layout = layout
        header.layout = layout
        numbers.layout = layout
        needsLayout = true
        layoutSubtreeIfNeeded()
        if old == nil || resets { scrollToStart() }
        reorder()
    }

    private func columnWidths() -> [CGFloat] {
        fittedWidths.indices.map { column in draggedWidths[column].map { CGFloat($0) } ?? fittedWidths[column] }
    }

    /// Puts the rows in the filter's and the sort's order: at once for a small table, off the main actor for a large
    /// one, which keeps its old order until the new one is ready.
    private func reorder() {
        guard let layout = shown else { return }
        orderTask?.cancel()
        let table = layout.table
        let query = layout.query
        let sort = layout.sort
        let search = search
        guard query != nil || sort != nil else {
            apply(Array(0..<table.rowCount), to: layout)
            return
        }
        guard table.rowCount > Self.rowsOrderedAtOnce else {
            let result = Self.order(table, search: search, query: query, sort: sort)
            self.search = result.search
            apply(result.rows, to: layout)
            return
        }
        orderTask = Task { [weak self] in
            let result = await Self.orderAway(table, search: search, query: query, sort: sort)
            // Re-check after await: another text, filter or sort may be shown now.
            guard !Task.isCancelled, let self, self.shown === layout, layout.query == query, layout.sort == sort
            else { return }
            self.search = result.search
            self.apply(result.rows, to: layout)
        }
    }

    @concurrent
    nonisolated private static func orderAway(
        _ table: CSVTable,
        search: CSVSearch?,
        query: String?,
        sort: CSVSort?
    ) async -> (rows: [Int], search: CSVSearch?) {
        order(table, search: search, query: query, sort: sort)
    }

    /// The rows that hold `query`, in the order of `sort`, and the filter's index, made if it was not.
    nonisolated private static func order(
        _ table: CSVTable,
        search: CSVSearch?,
        query: String?,
        sort: CSVSort?
    ) -> (rows: [Int], search: CSVSearch?) {
        var search = search
        var rows = Array(0..<table.rowCount)
        if let query {
            let index = search ?? CSVSearch(table)
            search = index
            rows = index.rows(matching: query)
        }
        if let sort { rows = table.sorted(rows, by: sort) }
        return (rows, search)
    }

    private func apply(_ rows: [Int], to layout: CSVLayout) {
        layout.order = rows
        if let selection = layout.selection, layout.position(of: selection.row) == nil { layout.selection = nil }
        sizeGrid()
        redraw()
        showEmptyWords()
        paintField()
        reportFacts()
    }

    private func reportFacts() {
        guard let layout = shown else {
            onFacts?(nil)
            return
        }
        let table = layout.table
        onFacts?(
            TableFacts(
                rows: table.rowCount,
                columns: table.isEmpty ? 0 : table.columnCount,
                shownRows: layout.query == nil ? nil : layout.order.count,
                malformedRows: table.malformedRows.map { $0 + 1 },
                malformedLines: table.malformedRows.map { table.lines[$0] },
                delimiter: table.delimiter,
                isDetected: isDetected
            )
        )
    }

    private func redraw() {
        grid.needsDisplay = true
        header.needsDisplay = true
        numbers.needsDisplay = true
        updateToolTips()
    }

    private func updateToolTips() {
        grid.updateToolTips()
        header.updateToolTips()
        numbers.updateToolTips()
        window?.invalidateCursorRects(for: header)
        window?.invalidateCursorRects(for: numbers)
    }

    // MARK: - Sort, widths, selection

    /// Sorts by `column`: ascending, then descending, then the file's order.
    func sort(by column: Int) {
        guard let layout = shown else { return }
        layout.sort = CSVSort.next(after: layout.sort, column: column)
        header.needsDisplay = true
        reorder()
    }

    /// Gives `column` the width its content needs again.
    func fitColumn(_ column: Int) {
        draggedWidths[column] = nil
        placeColumns()
        onWidths?(draggedWidths)
    }

    /// Gives `column` a width dragged in the header; `isDone` once the button goes up.
    func resizeColumn(_ column: Int, to width: CGFloat, isDone: Bool) {
        draggedWidths[column] = Double(width)
        placeColumns()
        if isDone { onWidths?(draggedWidths) }
    }

    private func placeColumns() {
        guard let layout = shown else { return }
        layout.setWidths(columnWidths())
        sizeGrid()
        redraw()
    }

    /// Selects a cell or a row, or nothing for `nil`, and brings it into view.
    func select(_ selection: CSVSelection?) {
        guard let layout = shown else { return }
        layout.selection = selection
        grid.needsDisplay = true
        numbers.needsDisplay = true
        if let selection, let position = layout.position(of: selection.row) {
            reveal(grid.rect(position: position, column: selection.column))
        }
    }

    /// Moves the selection by rows and columns, as the arrow keys do; from a whole row, → goes to its first cell.
    func moveSelection(rows: Int, columns: Int) {
        guard let layout = shown, let selection = layout.selection, !layout.order.isEmpty else { return }
        let position = min(max(0, (layout.position(of: selection.row) ?? 0) + rows), layout.order.count - 1)
        var column = selection.column
        if columns != 0 {
            column =
                if let current = column {
                    min(max(0, current + columns), layout.columnCount - 1)
                } else {
                    columns > 0 ? 0 : nil
                }
        }
        select(CSVSelection(row: layout.order[position], column: column))
    }

    /// Esc in the rows: drops the selection, or tells the pane when there is none.
    func escapeInTable() {
        if shown?.selection != nil {
            select(nil)
        } else {
            onEscape?()
        }
    }

    /// Copies the selected cell, or the selected row as a line of the file, a worksheet's as its cells joined by tabs,
    /// with the notice that says so.
    func copySelection() {
        guard let layout = shown, let selection = layout.selection else { return }
        let table = layout.table
        if let column = selection.column {
            CopyNotice.copy(table.cell(selection.row, column), as: .cell, in: window, pasteboard: pasteboard)
        } else {
            let line = table.line(ofRow: selection.row)
            let number = table.number(ofRow: selection.row)
            CopyNotice.copy(line, as: .row(number: number, line: line), in: window, pasteboard: pasteboard)
        }
    }

    // MARK: - Filter

    /// Puts the keyboard in the filter with its text selected (⌘F).
    func focusFilter() {
        guard shown?.table.isEmpty == false else { return }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func setFilter(_ text: String) {
        field.stringValue = text
        filterChanged()
    }

    private func filterChanged() {
        guard let layout = shown else { return }
        let query = CSVSearch.query(field.stringValue)
        paintField()
        guard query != layout.query else { return }
        layout.query = query
        scrollToStart()
        reorder()
    }

    /// The filter's look: ⌘F while it is empty, × once it has text, a red edge when no row holds the text.
    private func paintField() {
        let hasText = !field.stringValue.isEmpty
        findKey.isHidden = hasText
        clear.isHidden = !hasText
        let found = shown.map { $0.query == nil || !$0.order.isEmpty } ?? true
        fieldBox.isInvalid = !found
        fieldBox.needsLayout = true
        needsLayout = true
    }

    package func controlTextDidChange(_ notification: Notification) {
        filterChanged()
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)):
            if field.stringValue.isEmpty {
                window?.makeFirstResponder(grid)
            } else {
                setFilter("")
            }
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            window?.makeFirstResponder(grid)
            if let layout = shown, layout.selection == nil, let first = layout.order.first {
                select(CSVSelection(row: first, column: 0))
            }
        default:
            return false
        }
        return true
    }

    // MARK: - Empty

    /// Words in place of rows: for an empty file, and for a filter no row matches.
    private func showEmptyWords() {
        let title: String?
        let hint: String
        if shown?.table.isEmpty ?? true {
            title = emptyWords.title
            hint = emptyWords.hint
        } else if let layout = shown, layout.query != nil, layout.order.isEmpty {
            let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            title = "No matching rows"
            hint = "No cell contains “\(typed)”."
        } else {
            title = nil
            hint = ""
        }
        emptyTitle.stringValue = title ?? ""
        emptyHint.stringValue = hint
        emptyTitle.isHidden = title == nil
        emptyHint.isHidden = title == nil
        let isEmptyFile = shown?.table.isEmpty ?? true
        filterBar.isHidden = isEmptyFile
        scroll.isHidden = isEmptyFile
        needsLayout = true
    }

    // MARK: - Layout and scrolling

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let top = filterBar.isHidden ? 0 : Dims.csvFilterBarHeight
        filterBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Dims.csvFilterBarHeight)
        // The switch floats over the strip's right end: the field keeps clear of it.
        let fieldWidth = min(
            Dims.csvFilterFieldWidth,
            max(0, bounds.width - Dims.csvFilterLeft - Dims.csvFilterRightRoom)
        )
        fieldBox.frame = NSRect(
            x: Dims.csvFilterLeft,
            y: Dims.markdownSwitchTop,
            width: fieldWidth,
            height: Dims.csvFilterFieldHeight
        )
        layoutField()
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        sizeGrid()
        let area = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        let titleHeight = emptyTitle.fittingSize.height
        let hintHeight = emptyHint.fittingSize.height
        let gap = DesignTokens.Space.s4
        let block = titleHeight + gap + hintHeight
        let blockTop = (area.midY - Dims.csvEmptyLift / 2 - block / 2).rounded()
        let width = max(0, bounds.width - DesignTokens.Space.s24 * 2)
        emptyTitle.frame = NSRect(x: DesignTokens.Space.s24, y: blockTop, width: width, height: titleHeight)
        emptyHint.frame = NSRect(
            x: DesignTokens.Space.s24,
            y: blockTop + titleHeight + gap,
            width: width,
            height: hintHeight
        )
    }

    private func layoutField() {
        let box = fieldBox.bounds
        let iconSize = FilesMetrics.tabIcon
        let gap = DesignTokens.Space.s8
        searchIcon.frame = NSRect(x: gap, y: (box.height - iconSize) / 2, width: iconSize, height: iconSize)
        var right = box.width - DesignTokens.Space.s4
        if !findKey.isHidden {
            let width = findKey.fittingWidth
            fieldBox.place(findKey, x: right - width, height: box.height, width: width)
            right -= width + DesignTokens.Space.s4
        }
        if !clear.isHidden {
            let size = FilesMetrics.bannerIcon + DesignTokens.Space.s6
            clear.frame = NSRect(x: right - size, y: (box.height - size) / 2, width: size, height: size)
            right -= size + DesignTokens.Space.s4
        }
        let x = gap + iconSize + gap
        let height = field.fittingSize.height
        field.frame = NSRect(x: x, y: (box.height - height) / 2, width: max(0, right - x), height: height)
    }

    /// Sizes the grid to its rows and columns, and at least to the view, so the rows' lines reach its edges.
    private func sizeGrid() {
        guard let layout = shown else { return }
        scroll.tile()
        let clip = scroll.contentView
        let visible = NSSize(
            width: max(0, clip.bounds.width - clip.contentInsets.left),
            height: max(0, clip.bounds.height - clip.contentInsets.top)
        )
        let size = NSSize(
            width: max(layout.width, visible.width),
            height: max(CGFloat(layout.order.count) * CSVLayout.rowHeight, visible.height)
        )
        if grid.frame.size != size { grid.setFrameSize(size) }
    }

    private func scrollToStart() {
        let clip = scroll.contentView
        scrollRows(to: NSPoint(x: -clip.contentInsets.left, y: -clip.contentInsets.top))
    }

    /// Scrolls the least that brings `rect` of the grid into view, clear of the header and the numbers.
    private func reveal(_ rect: NSRect) {
        let clip = scroll.contentView
        let insets = clip.contentInsets
        var origin = clip.bounds.origin
        let visible = NSRect(
            x: origin.x + insets.left,
            y: origin.y + insets.top,
            width: clip.bounds.width - insets.left,
            height: clip.bounds.height - insets.top
        )
        if rect.minY < visible.minY {
            origin.y = rect.minY - insets.top
        } else if rect.maxY > visible.maxY {
            origin.y = rect.maxY - clip.bounds.height
        }
        if rect.width < bounds.width {
            if rect.minX < visible.minX {
                origin.x = rect.minX - insets.left
            } else if rect.maxX > visible.maxX {
                origin.x = rect.maxX - clip.bounds.width
            }
        }
        if origin != clip.bounds.origin { scrollRows(to: origin) }
    }

    private func scrollRows(to origin: NSPoint) {
        let clip = scroll.contentView
        let kept = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
        clip.scroll(to: kept)
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        header.needsDisplay = true
        numbers.needsDisplay = true
        updateToolTips()
        guard !isFollowing, let line = topLine else { return }
        onScrolled?(line)
    }

    /// The source line that goes at the top of the code beside the rows: the one before the top row's, as the
    /// header stands over the rows where the code's first line stands over the rest.
    private var topLine: Double? {
        guard let layout = shown, !layout.table.isSheet, !layout.order.isEmpty else { return nil }
        let clip = scroll.contentView
        let offset = max(0, clip.bounds.minY + clip.contentInsets.top) / CSVLayout.rowHeight
        let position = min(Int(offset), layout.order.count - 1)
        let row = layout.order[position]
        let lines = layout.table.lines
        let span = row + 1 < lines.count ? lines[row + 1] - lines[row] : 1
        return Double(lines[row]) + (offset - Double(position)) * Double(max(1, span)) - 1
    }

    /// Scrolls the rows so the one under the code's top line sits at the top, as the code scrolls beside them.
    ///
    /// - Parameter line: The code's top line, one-based and fractional.
    func follow(line: Double) {
        guard let layout = shown, !layout.table.isSheet, !layout.order.isEmpty else { return }
        let lines = layout.table.lines
        let target = line + 1
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if Double(lines[mid]) <= target { low = mid } else { high = mid - 1 }
        }
        guard let position = layout.position(of: low) else { return }
        let span = low + 1 < lines.count ? lines[low + 1] - lines[low] : 1
        let fraction = min(1, max(0, (target - Double(lines[low])) / Double(max(1, span))))
        let clip = scroll.contentView
        isFollowing = true
        defer { isFollowing = false }
        let y = (Double(position) + fraction) * CSVLayout.rowHeight - clip.contentInsets.top
        scrollRows(to: NSPoint(x: clip.bounds.minX, y: y))
    }

    // MARK: - What a scenario reads

    /// The table shown; `nil` before the first text is read.
    package var shownTable: CSVTable? { shown?.table }

    /// The rows shown top to bottom, by their index in the table.
    package var shownRows: [Int] { shown?.order ?? [] }

    /// The sort the header shows.
    package var shownSort: CSVSort? { shown?.sort }

    /// The selected row and column, the column `nil` for a whole row.
    package var selectedCell: (row: Int, column: Int?)? {
        shown?.selection.map { ($0.row, $0.column) }
    }

    /// The filter's field.
    package var filterField: NSTextField { field }

    /// The width of each column.
    package var columnWidthsShown: [CGFloat] {
        guard let shown else { return [] }
        return (0..<shown.columnCount).map(shown.columnWidth)
    }

    /// The middle of a column's header, in window coordinates.
    package func headerPoint(ofColumn column: Int) -> NSPoint? {
        guard let shown, column < shown.columnCount else { return nil }
        let x = shown.columnLeft[column] + shown.columnWidth(column) / 2
        let inHeader = header.convert(NSPoint(x: x, y: 0), from: grid)
        return header.convert(NSPoint(x: inHeader.x, y: header.bounds.midY), to: nil)
    }

    /// The right edge of a column's header, which drags its width, in window coordinates.
    package func headerEdge(ofColumn column: Int) -> NSPoint? {
        guard let shown, column < shown.columnCount else { return nil }
        let inHeader = header.convert(NSPoint(x: shown.columnLeft[column + 1], y: 0), from: grid)
        return header.convert(NSPoint(x: inHeader.x, y: header.bounds.midY), to: nil)
    }

    /// The middle of the cell at a place in the order, in window coordinates.
    package func cellPoint(position: Int, column: Int) -> NSPoint? {
        guard let shown, position < shown.order.count, column < shown.columnCount else { return nil }
        let rect = grid.rect(position: position, column: column)
        return grid.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// The middle of a row's number at a place in the order, in window coordinates.
    package func numberPoint(position: Int) -> NSPoint? {
        guard let shown, position < shown.order.count else { return nil }
        let y = numbers.convert(NSPoint(x: 0, y: (CGFloat(position) + 0.5) * CSVLayout.rowHeight), from: grid).y
        return numbers.convert(NSPoint(x: numbers.bounds.midX, y: y), to: nil)
    }

    /// The top of the rows in view: how far the rows have scrolled.
    package var scrolledTo: CGFloat {
        scroll.contentView.bounds.minY + scroll.contentView.contentInsets.top
    }
}
