import AppKit
import DrakkarCore
import DrakkarState

/// The table of a CSV or TSV file beside or over its code.
extension EditorPane {
    func makeTable() {
        let table = CSVTableView()
        table.onFacts = { [weak self] facts in
            guard let self else { return }
            self.store.tableShowed(facts, in: self.document)
        }
        table.onWidths = { [weak self] widths in
            guard let self else { return }
            self.store.setColumnWidths(widths, for: self.document)
        }
        table.onScrolled = { [weak self] line in
            guard let self, self.markdownMode == .split else { return }
            self.scrollCode(toLine: line)
        }
        table.onEscape = { [weak self] in _ = self?.owner?.paneCancelled() }
        addSubview(table, positioned: .below, relativeTo: modeSwitch)
        tableView = table
        tableDelimiter = store.tableDelimiter(of: document)
        addDivider()
    }

    /// Reads the text again when another delimiter was picked in the status bar, or Detect again asked for.
    func followDelimiter() {
        let picked = store.tableDelimiter(of: document)
        guard tableView != nil, picked != tableDelimiter else { return }
        tableDelimiter = picked
        renderTable(after: nil, resets: true)
    }

    /// Reads the text as a table, now or after a pause in typing, and shows it.
    ///
    /// - Parameters:
    ///   - delay: The pause; `nil` reads at once.
    ///   - resets: True for another delimiter: the sort goes and the rows start at the top.
    func renderTable(after delay: Duration?, resets: Bool = false) {
        guard markdownMode != .editor, let table = tableView, loaded else { return }
        previewRender?.cancel()
        if resets { tableNeedsReset = true }
        let text = codeView.string
        let path = document.path
        let picked = tableDelimiter
        previewRender = Task { [weak self, weak table] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let read = await Self.read(text, path: path, delimiter: picked)
            // Re-check after await: the mode, the text, the delimiter or the pane may have changed meanwhile.
            guard !Task.isCancelled, let self, let table, self.tableView === table, self.markdownMode != .editor,
                self.tableDelimiter == picked
            else { return }
            let isFirst = table.shown == nil
            table.show(
                read,
                isDetected: picked == nil,
                widths: self.store.columnWidths(of: self.document),
                resets: self.tableNeedsReset
            )
            self.tableNeedsReset = false
            if isFirst, self.markdownMode == .split { table.follow(line: self.codeTopLine) }
        }
    }

    /// Takes ⌘F into the table's filter while the table has the keyboard or shows alone.
    ///
    /// - Returns: False when ⌘F should open the find bar over the code.
    func takeFindIntoTable() -> Bool {
        guard let tableView, markdownMode == .preview || markdownMode == .split && tableView.hasKeyboard else {
            return false
        }
        tableView.focusFilter()
        return true
    }

    @concurrent
    nonisolated private static func read(_ text: String, path: String, delimiter: CSVDelimiter?) async -> CSVTable {
        CSVTable(text, delimiter: delimiter ?? CSVDelimiter.detect(in: text, path: path))
    }
}
