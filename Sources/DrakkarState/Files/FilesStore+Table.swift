import DrakkarCore
import Foundation

extension FilesStore {
    /// The delimiter picked in the status bar for a CSV or TSV file; `nil` while it is found in the text.
    package func tableDelimiter(of document: EditorDocument) -> CSVDelimiter? {
        tableDelimiters[document.modeKey]
    }

    /// Reads a CSV or TSV file with `delimiter` until Drakkar quits, or finds it in the text again for `nil`.
    ///
    /// Widths dragged for the old columns go, and the warning starts again from the first malformed row.
    package func setTableDelimiter(_ delimiter: CSVDelimiter?, for document: EditorDocument) {
        guard document.isTable else { return }
        tableDelimiters[document.modeKey] = delimiter
        tableWidths[document.modeKey] = nil
        document.facts.nextMalformed = 0
    }

    /// The widths dragged in a file's table, by column.
    package func columnWidths(of document: EditorDocument) -> [Int: Double] {
        tableWidths[document.modeKey] ?? [:]
    }

    /// Keeps the widths dragged in a file's table until Drakkar quits.
    package func setColumnWidths(_ widths: [Int: Double], for document: EditorDocument) {
        tableWidths[document.modeKey] = widths.isEmpty ? nil : widths
    }

    /// Takes what the table of a file shows, for the status bar.
    ///
    /// - Parameters:
    ///   - facts: Its rows, columns and delimiter; `nil` when no table is shown.
    ///   - document: The file shown.
    package func tableShowed(_ facts: TableFacts?, in document: EditorDocument) {
        if document.facts.table?.malformedLines != facts?.malformedLines { document.facts.nextMalformed = 0 }
        if document.facts.table != facts { document.facts.table = facts }
    }

    /// Puts the caret at the start of the next malformed row in the source, from the first again after the last.
    ///
    /// Preview gives way to Editor so the source shows; Split already shows it beside the table.
    package func goToNextMalformedRow(in document: EditorDocument) {
        guard let lines = document.facts.table?.malformedLines, !lines.isEmpty else { return }
        let line = lines[document.facts.nextMalformed % lines.count]
        document.facts.nextMalformed = (document.facts.nextMalformed + 1) % lines.count
        if markdownMode(of: document) == .preview { setMarkdownMode(.editor, for: document) }
        document.show(.line(line, column: 0, length: 0))
    }
}
