import AppKit
import DrakkarCore
import DrakkarState

/// The viewer of an Excel workbook: the table of the sheet shown, as a CSV file's in Preview, and the strip of its
/// visible sheets under it; or words in the middle when the workbook does not read.
///
/// Only for viewing: no editor, no Editor | Split | Preview. It opens on the sheet that was active when the workbook
/// was saved. Each sheet keeps its own filter, sort, scroll and selection while the tab is open, also through a new
/// read of the file, which goes back to the sheet of the same name.
final class SpreadsheetViewer: FlippedView {
    /// A sheet as read: its name and its table.
    private struct Sheet {
        var name: String
        var table: CSVTable
    }

    /// Runs with what the table of the sheet shown holds, for the status bar, and with `nil` when none is shown.
    var onFacts: ((SpreadsheetFacts?) -> Void)?

    private let words = ViewerWords()
    private let strip = SheetStrip()
    private var sheets: [Sheet] = []
    private var selected = 0
    /// The table view of each sheet shown so far, by its name: it holds the sheet's filter, sort, scroll and
    /// selection.
    private var tables: [String: CSVTableView] = [:]
    /// Widths dragged in each sheet's header, by its name, for a new read of the sheet.
    private var widths: [String: [Int: Double]] = [:]
    /// What each sheet's table last reported, by its name, for the status bar as the sheet comes in front.
    private var facts: [String: SpreadsheetFacts] = [:]
    /// The read of the file shown or being read, ``PictureBytes/version``.
    private var readVersion: Int?
    private var reading: Task<Void, Never>?
    private var name = ""
    /// Why the workbook is not shown; `nil` while it is, or while it is read.
    private var problem: WorkbookError?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        strip.isHidden = true
        words.isHidden = true
        strip.onPick = { [weak self] index in self?.pick(index) }
        [words, strip].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        reading?.cancel()
    }

    /// Takes the keyboard until the table is read, then hands it to the table.
    override var acceptsFirstResponder: Bool { true }

    /// The view that takes the keyboard when the tab is shown: the rows of the sheet, or the viewer while it reads.
    var keyView: NSView {
        shownTable?.keyView ?? self
    }

    /// The table view of the sheet in front; `nil` while nothing reads or the workbook does not.
    var shownTable: CSVTableView? {
        guard problem == nil, sheets.indices.contains(selected) else { return nil }
        return tables[sheets[selected].name]
    }

    /// True when ⌘F has a filter to go to: the sheet in front has cells.
    var canFilter: Bool {
        shownTable?.shownTable?.isEmpty == false
    }

    /// Puts the keyboard in the filter of the sheet in front (⌘F).
    func focusFilter() {
        shownTable?.focusFilter()
    }

    // MARK: - Reading

    /// Reads the workbook of a read of the file off the main actor and shows it; the same read again reads nothing.
    ///
    /// - Parameters:
    ///   - picture: The bytes of the file as last read.
    ///   - name: The file name, for the words when it does not read.
    func show(_ picture: PictureBytes, name: String) {
        if name != self.name {
            self.name = name
            if let problem { showWords(problem) }
        }
        guard picture.version != readVersion else { return }
        let version = picture.version
        let data = picture.data
        readVersion = version
        reading?.cancel()
        reading = Task { [weak self] in
            let read = await Self.read(data)
            // Re-check after await: a newer read of the file or the tab's close came meanwhile.
            guard !Task.isCancelled, let self, self.readVersion == version else { return }
            self.showRead(read)
        }
    }

    /// The visible worksheets of a workbook, each as a table, and the index of the one to open on.
    nonisolated private struct ReadBook: Sendable {
        var sheets: [(name: String, table: CSVTable)]
        var active: Int
    }

    @concurrent
    nonisolated private static func read(_ data: Data) async -> Result<ReadBook, WorkbookError> {
        do {
            let book = try Workbook(data: data)
            let sheets = book.worksheets.map { (name: $0.name, table: CSVTable(sheet: $0)) }
            return .success(ReadBook(sheets: sheets, active: book.activeWorksheet))
        } catch {
            return .failure(error)
        }
    }

    private func showRead(_ read: Result<ReadBook, WorkbookError>) {
        switch read {
        case .success(let book):
            let previous = sheets.indices.contains(selected) && problem == nil ? sheets[selected].name : nil
            problem = nil
            words.isHidden = true
            sheets = book.sheets.map { Sheet(name: $0.name, table: $0.table) }
            let names = Set(sheets.map(\.name))
            for (name, table) in tables where !names.contains(name) { dropTable(table, named: name) }
            for sheet in sheets {
                tables[sheet.name]?.show(
                    sheet.table,
                    isDetected: true,
                    widths: widths[sheet.name] ?? [:],
                    resets: false
                )
            }
            let index = previous.flatMap { name in sheets.firstIndex { $0.name == name } } ?? book.active
            strip.isHidden = sheets.count < 2
            strip.show(sheets.map(\.name), selected: index)
            select(index)
        case .failure(let error):
            problem = error
            sheets = []
            for (name, table) in tables { dropTable(table, named: name) }
            strip.isHidden = true
            showWords(error)
            onFacts?(nil)
        }
        needsLayout = true
    }

    private func showWords(_ problem: WorkbookError) {
        words.show(problem.sentence(name: name), detail: problem.detail)
        words.isHidden = false
    }

    private func dropTable(_ table: CSVTableView, named name: String) {
        table.removeFromSuperview()
        tables[name] = nil
        widths[name] = nil
        facts[name] = nil
    }

    // MARK: - Sheets

    /// Shows the sheet a click on its tab picks, with the keyboard in its rows.
    private func pick(_ index: Int) {
        guard index != selected else { return }
        select(index)
        strip.select(index)
        window?.makeFirstResponder(keyView)
    }

    /// Shows the sheet at `index`, its table made the first time it is shown.
    private func select(_ index: Int) {
        guard sheets.indices.contains(index) else { return }
        let hadKeyboard = window?.firstResponder === self || shownTable?.hasKeyboard == true
        selected = index
        let sheet = sheets[index]
        let shown = tables[sheet.name] ?? makeTable(for: sheet)
        for table in tables.values { table.isHidden = table !== shown }
        onFacts?(facts[sheet.name])
        if hadKeyboard { window?.makeFirstResponder(shown.keyView) }
    }

    private func makeTable(for sheet: Sheet) -> CSVTableView {
        let table = CSVTableView()
        let name = sheet.name
        table.emptyWords = (title: "Empty sheet", hint: "“\(name)” has no cells.")
        table.onFacts = { [weak self, weak table] facts in
            guard let self, let table else { return }
            let sheetFacts = facts.map { SpreadsheetFacts(rows: $0.rows, columns: $0.columns, shownRows: $0.shownRows) }
            self.facts[name] = sheetFacts
            if self.shownTable === table { self.onFacts?(sheetFacts) }
        }
        table.onWidths = { [weak self] widths in self?.widths[name] = widths }
        table.frame = tableFrame
        addSubview(table, positioned: .below, relativeTo: strip)
        tables[name] = table
        table.show(sheet.table, isDetected: true, widths: [:], resets: false)
        return table
    }

    // MARK: - Layout

    private var tableFrame: NSRect {
        let strip = strip.isHidden ? 0 : FilesMetrics.sheetStripHeight
        return NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - strip))
    }

    override func layout() {
        super.layout()
        let tables = tableFrame
        for table in self.tables.values { table.frame = tables }
        strip.frame = NSRect(x: 0, y: tables.maxY, width: bounds.width, height: bounds.height - tables.maxY)
        words.frame = bounds
    }

    // MARK: - What a scenario reads

    /// The sheet names on the strip, and the one in front.
    var shownSheets: (names: [String], selected: Int)? {
        problem == nil && !sheets.isEmpty ? (sheets.map(\.name), selected) : nil
    }

    /// The strip of sheets; hidden for a workbook of one sheet.
    var sheetStrip: SheetStrip { strip }
}
