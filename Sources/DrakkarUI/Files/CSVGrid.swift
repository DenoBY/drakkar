import AppKit
import DrakkarCore

/// The cells of a table: only the rows in view are drawn, so a file of hundreds of thousands of rows shows at once.
///
/// The header and the row numbers are the scroll view's rulers, which stay in place as the cells scroll under them.
final class CSVGrid: NSView, NSViewToolTipOwner, NSMenuItemValidation {
    weak var owner: CSVTableView?
    var layout: CSVLayout? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { layout != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The rectangle of the cell, or of the whole row for a `nil` column, at a place in the order.
    func rect(position: Int, column: Int?) -> NSRect {
        let y = CGFloat(position) * CSVLayout.rowHeight
        guard let layout, let column else {
            return NSRect(x: 0, y: y, width: bounds.width, height: CSVLayout.rowHeight)
        }
        return NSRect(
            x: layout.columnLeft[column],
            y: y,
            width: layout.columnWidth(column),
            height: CSVLayout.rowHeight
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        dirtyRect.fill()
        guard let layout else { return }
        let columns = layout.columns(from: dirtyRect.minX, to: dirtyRect.maxX)
        for position in layout.positions(from: dirtyRect.minY, to: dirtyRect.maxY) {
            drawRow(at: position, columns: columns, in: layout, dirtyRect: dirtyRect)
        }
    }

    private func drawRow(at position: Int, columns: Range<Int>, in layout: CSVLayout, dirtyRect: NSRect) {
        let row = layout.order[position]
        let band = rect(position: position, column: nil)
        let selection = layout.selection?.row == row ? layout.selection : nil
        if selection != nil {
            Theme.Color.diffCursorLine.nsColor.setFill()
            band.intersection(dirtyRect).fill()
        }
        let divider = Theme.Color.borderDivider.nsColor
        for column in columns {
            let cell = rect(position: position, column: column)
            if let selection, selection.column == nil || selection.column == column {
                Theme.Color.termSelection.nsColor.setFill()
                cell.fill()
            }
            drawText(row, column, in: cell, layout: layout)
            divider.setFill()
            NSRect(x: cell.maxX - 1, y: cell.minY, width: 1, height: cell.height).fill(using: .sourceOver)
        }
        divider.setFill()
        NSRect(x: dirtyRect.minX, y: band.maxY - 1, width: dirtyRect.width, height: 1).fill(using: .sourceOver)
    }

    private func drawText(_ row: Int, _ column: Int, in cell: NSRect, layout: CSVLayout) {
        let text = layout.shownText(row, column)
        guard !text.isEmpty else { return }
        let padding = FilesMetrics.csvCellPadding
        let room = cell.insetBy(dx: padding, dy: 0)
        let alignsRight = layout.table.numericColumns[column]
        if let query = layout.query { drawMatches(of: query, in: text, room: room, alignsRight: alignsRight) }
        CSVText.draw(text, in: room, font: CSVText.cellFont, color: Theme.Color.textTerminal, alignsRight: alignsRight)
    }

    /// Lights each place the filter's text is found in a cell, where the cell shows it.
    private func drawMatches(of query: String, in text: String, room: NSRect, alignsRight: Bool) {
        let font = CSVText.cellFont
        let string = text as NSString
        let full = CSVText.width(of: text, font: font)
        let isCut = full > room.width
        let visible = isCut ? room.width - CSVText.width(of: "…", font: font) : room.width
        let start = isCut || !alignsRight ? room.minX : room.maxX - full
        let height = ceil(font.ascender - font.descender)
        let top = room.minY + ((room.height - height) / 2).rounded()
        Theme.Color.searchMatch.nsColor.setFill()
        var searched = NSRange(location: 0, length: string.length)
        while true {
            let found = string.range(of: query, options: [.caseInsensitive], range: searched)
            guard found.location != NSNotFound, found.length > 0 else { return }
            let left = CSVText.width(of: string.substring(to: found.location), font: font)
            let right = CSVText.width(of: string.substring(to: NSMaxRange(found)), font: font)
            guard right <= visible else { return }
            let pill = NSRect(x: start + left, y: top, width: right - left, height: height)
            NSBezierPath(roundedRect: pill, xRadius: FilesMetrics.csvMatchRadius, yRadius: FilesMetrics.csvMatchRadius)
                .fill()
            searched = NSRange(location: NSMaxRange(found), length: string.length - NSMaxRange(found))
        }
    }

    // MARK: - Tooltips

    /// Gives each cell in view whose text is cut its whole text as a tooltip, and a worksheet's cell with a formula
    /// its formula.
    func updateToolTips() {
        removeAllToolTips()
        guard let layout else { return }
        let visible = visibleRect
        let advance = CSVText.advance
        let padding = FilesMetrics.csvCellPadding * 2
        let columns = layout.columns(from: visible.minX, to: visible.maxX)
        for position in layout.positions(from: visible.minY, to: visible.maxY) {
            let row = layout.order[position]
            for column in columns {
                let characters = layout.table.cell(row, column).count
                let isCut = CGFloat(characters) * advance > layout.columnWidth(column) - padding
                guard isCut || layout.table.formula(row, column) != nil else { continue }
                addToolTip(rect(position: position, column: column), owner: self, userData: nil)
            }
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let layout, let column = layout.column(at: point.x) else { return "" }
        let position = Int(point.y / CSVLayout.rowHeight)
        guard position >= 0, position < layout.order.count else { return "" }
        let row = layout.order[position]
        return layout.table.formula(row, column) ?? layout.table.cell(row, column)
    }

    // MARK: - Mouse and keys

    override func mouseDown(with event: NSEvent) {
        guard let layout else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let position = Int(point.y / CSVLayout.rowHeight)
        guard position >= 0, position < layout.order.count, let column = layout.column(at: point.x) else {
            owner?.select(nil)
            return
        }
        owner?.select(CSVSelection(row: layout.order[position], column: column))
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isEmpty || flags == [.shift] else {
            super.keyDown(with: event)
            return
        }
        switch Int(event.keyCode) {
        case CSVKey.up: owner?.moveSelection(rows: -1, columns: 0)
        case CSVKey.down: owner?.moveSelection(rows: 1, columns: 0)
        case CSVKey.left: owner?.moveSelection(rows: 0, columns: -1)
        case CSVKey.right: owner?.moveSelection(rows: 0, columns: 1)
        case FilesKeyCode.escape: owner?.escapeInTable()
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        owner?.copySelection()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(copy(_:)) ? layout?.selection != nil : true
    }
}

/// Arrow key codes the table reads.
enum CSVKey {
    static let left = 123
    static let right = 124
    static let down = 125
    static let up = 126
}
