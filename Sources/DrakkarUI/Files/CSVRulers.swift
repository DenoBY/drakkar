import AppKit
import DrakkarCore

/// The header of a table: the first record's names over the columns, held at the top as the rows scroll.
///
/// A click sorts by the column; the zone at a column's right edge drags its width, and a double click there fits
/// it to its content again.
final class CSVHeaderRuler: NSRulerView, NSViewToolTipOwner {
    weak var owner: CSVTableView?
    weak var grid: CSVGrid?
    var layout: CSVLayout? {
        didSet { needsDisplay = true }
    }
    private var hoverArea: NSTrackingArea?
    /// The column whose width the pointer drags, while the button is down on its edge.
    private var dragged: Drag?

    /// A column's edge under a held button: where the press started and the width then.
    private struct Drag {
        var column: Int
        var startX: CGFloat
        var startWidth: CGFloat
        var hasMoved = false

        func width(at x: CGFloat) -> CGFloat {
            max(FilesMetrics.csvColumnDraggedMinWidth, (startWidth + x - startX).rounded())
        }
    }

    init(scrollView: NSScrollView) {
        super.init(scrollView: scrollView, orientation: .horizontalRuler)
        ruleThickness = FilesMetrics.csvHeaderHeight
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    override package var requiredThickness: CGFloat { ruleThickness }

    /// The width of the corner over the row numbers.
    private var cornerWidth: CGFloat {
        scrollView?.verticalRulerView?.ruleThickness ?? 0
    }

    /// The x in the header of an x in the grid.
    private func headerX(_ x: CGFloat) -> CGFloat {
        guard let grid else { return x }
        return convert(NSPoint(x: x, y: 0), from: grid).x
    }

    /// The x in the grid of an x in the header.
    private func gridX(_ x: CGFloat) -> CGFloat {
        guard let grid else { return x }
        return grid.convert(NSPoint(x: x, y: 0), from: self).x
    }

    // MARK: - Drawing

    override package func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override package func drawHashMarksAndLabels(in rect: NSRect) {
        Theme.Color.surfaceChrome.nsColor.setFill()
        bounds.intersection(rect).fill()
        let divider = Theme.Color.borderDivider.nsColor
        if let layout {
            for column in layout.columns(from: gridX(cornerWidth), to: gridX(bounds.maxX)) {
                drawColumn(column, in: layout, divider: divider)
            }
        }
        // The corner over the numbers covers the columns that scrolled under it.
        Theme.Color.surfaceChrome.nsColor.setFill()
        NSRect(x: 0, y: 0, width: cornerWidth, height: bounds.height).fill()
        if let number = layout?.table.headerNumber {
            let room = NSRect(x: 0, y: 0, width: cornerWidth - FilesMetrics.gutterDivider, height: bounds.height - 1)
            CSVText.draw(
                String(number),
                in: room.insetBy(dx: FilesMetrics.numberPadding, dy: 0),
                font: CSVText.cellFont,
                color: Theme.Color.textFaint,
                alignsRight: true
            )
        }
        divider.setFill()
        NSRect(x: cornerWidth - 1, y: 0, width: 1, height: bounds.height).fill(using: .sourceOver)
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    private func drawColumn(_ column: Int, in layout: CSVLayout, divider: NSColor) {
        let x = headerX(layout.columnLeft[column])
        let width = layout.columnWidth(column)
        let cell = NSRect(x: x, y: 0, width: width, height: bounds.height - 1)
        if layout.hoveredColumn == column {
            Theme.Color.surfaceSelected.nsColor.setFill()
            cell.fill()
        }
        let isExtra = column >= layout.table.header.count
        let font = isExtra ? CSVText.cellFont : CSVText.headerFont
        let color = isExtra ? Theme.Color.textMuted : Theme.Color.textPrimary
        let label = layout.table.label(ofColumn: column)
        let alignsRight = layout.table.numericColumns[column]
        var room = cell.insetBy(dx: FilesMetrics.csvCellPadding, dy: 0)
        if let sort = layout.sort, sort.column == column {
            let arrow = FilesMetrics.csvSortArrow
            let gap = FilesMetrics.csvSortArrowGap
            let labelWidth = min(CSVText.width(of: label, font: font), max(0, room.width - arrow - gap))
            // A number column's name stands right over its numbers, so its arrow goes before the name.
            let arrowX = alignsRight ? room.maxX - labelWidth - gap - arrow : room.minX + labelWidth + gap
            let icon: Icon = sort.direction == .ascending ? .arrowUp : .arrowDown
            let iconRect = NSRect(x: arrowX, y: ((cell.height - arrow) / 2).rounded(), width: arrow, height: arrow)
            IconView.draw(icon, color: Theme.Color.textBody, in: iconRect)
            room.size.width -= arrow + gap
            if alignsRight { room.origin.x += arrow + gap }
        }
        CSVText.draw(label, in: room, font: font, color: color, alignsRight: alignsRight)
        divider.setFill()
        NSRect(x: cell.maxX - 1, y: 0, width: 1, height: cell.height).fill(using: .sourceOver)
    }

    // MARK: - Pointer

    /// The column whose right edge is within the drag zone of `x` in the grid.
    private func edge(near x: CGFloat) -> Int? {
        guard let layout else { return nil }
        let half = FilesMetrics.csvResizeZone / 2
        return (0..<layout.columnCount).first { abs(layout.columnLeft[$0 + 1] - x) <= half }
    }

    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override package func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let column = point.x < cornerWidth ? nil : layout?.column(at: gridX(point.x))
        hover(column)
    }

    override package func mouseExited(with event: NSEvent) {
        hover(nil)
    }

    private func hover(_ column: Int?) {
        guard let layout, layout.hoveredColumn != column else { return }
        layout.hoveredColumn = column
        needsDisplay = true
    }

    override package func resetCursorRects() {
        guard let layout else { return }
        let visible = visibleRect
        for column in 0..<layout.columnCount {
            let left = max(cornerWidth, headerX(layout.columnLeft[column]))
            let right = headerX(layout.columnLeft[column + 1])
            guard right > visible.minX, left < visible.maxX, right > left else { continue }
            let half = FilesMetrics.csvResizeZone / 2
            addCursorRect(
                NSRect(x: left, y: 0, width: max(0, right - left - half), height: bounds.height),
                cursor: .pointingHand
            )
            addCursorRect(
                NSRect(x: right - half, y: 0, width: half * 2, height: bounds.height),
                cursor: .resizeLeftRight
            )
        }
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= cornerWidth, let layout else { return }
        let x = gridX(point.x)
        if let column = edge(near: x) {
            if event.clickCount == 2 {
                dragged = nil
                owner?.fitColumn(column)
            } else {
                dragged = Drag(column: column, startX: point.x, startWidth: layout.columnWidth(column))
            }
            return
        }
        if let column = layout.column(at: x) { owner?.sort(by: column) }
    }

    override package func mouseDragged(with event: NSEvent) {
        guard var dragged else { return }
        let x = convert(event.locationInWindow, from: nil).x
        dragged.hasMoved = true
        self.dragged = dragged
        owner?.resizeColumn(dragged.column, to: dragged.width(at: x), isDone: false)
    }

    override package func mouseUp(with event: NSEvent) {
        guard let dragged else { return }
        self.dragged = nil
        guard dragged.hasMoved else { return }
        let x = convert(event.locationInWindow, from: nil).x
        owner?.resizeColumn(dragged.column, to: dragged.width(at: x), isDone: true)
    }

    // MARK: - Tooltips

    /// Gives each column's header its tooltip: the whole name when it is cut, and what a click does; and the corner
    /// of a worksheet the header's row.
    func updateToolTips() {
        removeAllToolTips()
        guard let layout else { return }
        if layout.table.headerNumber != nil {
            addToolTip(NSRect(x: 0, y: 0, width: cornerWidth, height: bounds.height), owner: self, userData: nil)
        }
        let half = FilesMetrics.csvResizeZone / 2
        for column in 0..<layout.columnCount {
            let left = max(cornerWidth, headerX(layout.columnLeft[column]) + half)
            let right = headerX(layout.columnLeft[column + 1]) - half
            guard right > left, right > 0, left < bounds.maxX else { continue }
            addToolTip(NSRect(x: left, y: 0, width: right - left, height: bounds.height), owner: self, userData: nil)
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let layout else { return "" }
        if point.x < cornerWidth, let number = layout.table.headerNumber { return "Row \(number): the header" }
        guard let column = layout.column(at: gridX(point.x)) else { return "" }
        let label = layout.table.label(ofColumn: column)
        var parts: [String] = []
        let room = layout.columnWidth(column) - FilesMetrics.csvCellPadding * 2
        if CSVText.width(of: label, font: CSVText.headerFont) > room { parts.append(label) }
        if column >= layout.table.header.count {
            parts.append("Not in the header: rows with more fields than the header")
        }
        switch layout.sort {
        case let sort? where sort.column == column && sort.direction == .ascending:
            parts.append("Sorted ascending · click: descending")
        case let sort? where sort.column == column:
            parts.append("Sorted descending · click: file order")
        default:
            parts.append("Click to sort")
        }
        return parts.joined(separator: " · ")
    }
}

/// The row numbers left of a table: each row's number in the file, or a worksheet's row as Excel numbers it, which
/// goes with it through a sort and a filter.
///
/// A malformed row's number is in the warning colour; a click on a number selects its row.
final class CSVNumberRuler: NSRulerView, NSViewToolTipOwner {
    weak var owner: CSVTableView?
    weak var grid: CSVGrid?
    var layout: CSVLayout? {
        didSet {
            let largest = layout?.table.largestNumber ?? 0
            let thickness = FilesMetrics.numberColumn(lineCount: largest) + FilesMetrics.gutterDivider
            if ruleThickness != thickness { ruleThickness = thickness }
            needsDisplay = true
        }
    }

    init(scrollView: NSScrollView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        ruleThickness = FilesMetrics.numberColumn + FilesMetrics.gutterDivider
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isFlipped: Bool { true }

    override package var requiredThickness: CGFloat { ruleThickness }

    /// The y in the ruler of a y in the grid.
    private func rulerY(_ y: CGFloat) -> CGFloat {
        guard let grid else { return y }
        return convert(NSPoint(x: 0, y: y), from: grid).y
    }

    /// The y in the grid of a y in the ruler.
    private func gridY(_ y: CGFloat) -> CGFloat {
        guard let grid else { return y }
        return grid.convert(NSPoint(x: 0, y: y), from: self).y
    }

    override package func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override package func drawHashMarksAndLabels(in rect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.intersection(rect).fill()
        let divider = Theme.Color.borderDivider.nsColor
        let width = bounds.width - FilesMetrics.gutterDivider
        if let layout {
            for position in layout.positions(from: gridY(rect.minY), to: gridY(rect.maxY)) {
                let row = layout.order[position]
                let top = rulerY(CGFloat(position) * CSVLayout.rowHeight)
                let band = NSRect(x: 0, y: top, width: width, height: CSVLayout.rowHeight)
                let isSelected = layout.selection?.row == row
                if isSelected {
                    Theme.Color.diffCursorLine.nsColor.setFill()
                    band.fill()
                }
                let color =
                    isSelected
                    ? Theme.Color.textBody
                    : layout.isMalformed(row) ? Theme.Color.statusWaiting : Theme.Color.textFaint
                let numbers = band.insetBy(dx: FilesMetrics.numberPadding, dy: 0)
                let number = String(layout.table.number(ofRow: row))
                CSVText.draw(number, in: numbers, font: CSVText.cellFont, color: color, alignsRight: true)
                divider.setFill()
                NSRect(x: 0, y: band.maxY - 1, width: width, height: 1).fill(using: .sourceOver)
            }
        }
        divider.setFill()
        NSRect(x: width, y: rect.minY, width: FilesMetrics.gutterDivider, height: rect.height).fill(using: .sourceOver)
    }

    override package func mouseDown(with event: NSEvent) {
        guard let layout else { return }
        let y = gridY(convert(event.locationInWindow, from: nil).y)
        let position = Int(y / CSVLayout.rowHeight)
        guard y >= 0, position < layout.order.count else { return }
        if let grid { window?.makeFirstResponder(grid) }
        owner?.select(CSVSelection(row: layout.order[position], column: nil))
    }

    override package func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    // MARK: - Tooltips

    /// Gives each number in view its tooltip: the row's line in the file, and what is wrong with a malformed row; a
    /// worksheet's row, that its number is Excel's.
    func updateToolTips() {
        removeAllToolTips()
        guard let layout else { return }
        let width = bounds.width - FilesMetrics.gutterDivider
        for position in layout.positions(from: gridY(visibleRect.minY), to: gridY(visibleRect.maxY)) {
            let top = rulerY(CGFloat(position) * CSVLayout.rowHeight)
            addToolTip(NSRect(x: 0, y: top, width: width, height: CSVLayout.rowHeight), owner: self, userData: nil)
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let layout else { return "" }
        let position = Int(gridY(point.y) / CSVLayout.rowHeight)
        guard position >= 0, position < layout.order.count else { return "" }
        let row = layout.order[position]
        let table = layout.table
        if table.isSheet { return "Row \(table.number(ofRow: row)) of the sheet, as Excel numbers it" }
        let line = "line \(table.lines[row]) in the file"
        guard layout.isMalformed(row) else { return "Line \(layout.table.lines[row]) in the file" }
        let fields = layout.table.fieldCount(ofRow: row)
        return "Row \(row + 1): \(fields) of \(layout.table.header.count) fields · \(line)"
    }
}
