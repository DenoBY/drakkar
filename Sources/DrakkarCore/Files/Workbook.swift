import Foundation

/// An Excel workbook (`.xlsx`, `.xlsm`, `.xltx`) read for viewing: its sheets and the values Excel saved in them.
///
/// Formulas are not calculated: a cell shows the value the writer saved, and none when it saved none. Only the
/// visible worksheets are read; hidden sheets and chart sheets are listed and skipped, as Excel does not show them.
package struct Workbook: Sendable {
    /// A sheet of the workbook, as its list of sheets has it.
    package struct Sheet: Sendable, Hashable {
        /// What a sheet holds.
        package enum Kind: Sendable, Hashable {
            case worksheet
            case chartsheet
            /// A dialog or macro sheet of old Excel.
            case other
        }

        package var name: String
        package var kind: Kind
        package var isVisible: Bool
    }

    /// How much a workbook may unpack to before it reads as too large.
    package struct Limits: Sendable {
        /// The bytes all parts of the archive may unpack to together.
        package var unpackedBytes: Int
        /// The cells a shown sheet may span, from A1 to its last value, and that all shown sheets may hold together.
        package var cells: Int

        package static let standard = Limits(unpackedBytes: 512 * 1024 * 1024, cells: 20_000_000)

        package init(unpackedBytes: Int, cells: Int) {
            self.unpackedBytes = unpackedBytes
            self.cells = cells
        }
    }

    /// Every sheet in the workbook's order, hidden ones and chart sheets too.
    package let sheets: [Sheet]
    /// The visible worksheets in the workbook's order: the sheets to show.
    package let worksheets: [Worksheet]
    /// The index in ``worksheets`` of the sheet open when the workbook was saved; the first one when that sheet is
    /// hidden or a chart sheet.
    package let activeWorksheet: Int
    /// True when the workbook counts dates from 1904, as old Excel for Mac did.
    package let date1904: Bool

    /// Reads a workbook.
    ///
    /// - Parameters:
    ///   - data: The bytes of the file.
    ///   - limits: How much the workbook may unpack to.
    /// - Throws: ``WorkbookError/locked`` for a file locked with a password, ``WorkbookError/tooLarge(reason:)``
    ///   past `limits`, and ``WorkbookError/unreadable(_:)`` with the reason for anything else that does not read.
    package init(data: Data, limits: Limits = .standard) throws(WorkbookError) {
        if CompoundFile.starts(data) {
            if CompoundFile.isEncryptedPackage(data) { throw .locked }
            throw .unreadable("The file is an OLE document, such as an old .xls workbook, not an .xlsx one")
        }
        var package = try Package(data, limits: limits)
        let book = try package.workbook()
        let relationships = try package.relationships(of: book.path)
        date1904 = book.reader.date1904
        let listed = try Package.sheets(of: book, relationships: relationships)
        let sheets = listed.map(\.sheet)
        let parts = listed.map(\.part)
        guard parts.contains(where: { $0 != nil }) else { throw .unreadable("The workbook has no visible worksheets") }
        let shared = try package.sharedStrings(relationships.values.first { $0.type.hasSuffix("/sharedStrings") })
        let formats = try package.formats(relationships.values.first { $0.type.hasSuffix("/styles") })
        var worksheets: [Worksheet] = []
        var cellsSoFar = 0
        var shownIndex: [Int: Int] = [:]
        for (position, part) in parts.enumerated() {
            guard let part else { continue }
            let reader = WorksheetReader(
                part: part,
                sharedStringCount: shared.count,
                cellLimit: limits.cells,
                cellsBefore: cellsSoFar,
                date1904: date1904
            )
            try reader.read(try package.part(part), part: part)
            cellsSoFar = reader.cellTotal
            guard reader.rowCount * reader.columnCount <= limits.cells else {
                throw .tooLarge(reason: WorkbookError.cellsReason(limits.cells, sheet: sheets[position].name))
            }
            shownIndex[position] = worksheets.count
            worksheets.append(
                Worksheet(
                    name: sheets[position].name,
                    reader: reader,
                    shared: shared,
                    formats: formats,
                    date1904: date1904
                )
            )
        }
        self.sheets = sheets
        self.worksheets = worksheets
        activeWorksheet = shownIndex[book.reader.activeTab] ?? 0
    }
}

/// Why a workbook is not shown.
package enum WorkbookError: Error, Sendable, Hashable {
    /// The file is locked with a password: an Office encrypted package.
    case locked
    /// The workbook unpacks to more than the viewer holds; the reason says what.
    case tooLarge(reason: String)
    /// The file does not read as a workbook; the reason says which part and what is wrong with it:
    /// `The ZIP archive is damaged: xl/workbook.xml is missing`.
    case unreadable(String)

    /// Returns the sentence shown in place of the table: `broken.xlsx can't be shown as a spreadsheet`.
    ///
    /// - Parameter name: The file name.
    /// - Returns: The sentence, without a final period.
    package func sentence(name: String) -> String {
        switch self {
        case .locked: "\(name) is locked with a password"
        case .tooLarge: "\(name) is too large to show"
        case .unreadable: "\(name) can't be shown as a spreadsheet"
        }
    }

    /// The line under the sentence: the reason; `nil` for a locked file.
    package var detail: String? {
        switch self {
        case .locked: nil
        case .tooLarge(let reason), .unreadable(let reason): reason
        }
    }

    static func cellsReason(_ limit: Int, sheet: String? = nil) -> String {
        let count = limit.formatted(.number.locale(Locale(identifier: "en_US")))
        return sheet.map { "“\($0)” has more than \(count) cells" } ?? "The sheets have more than \(count) cells"
    }
}

/// The parts of a workbook package and the reading of the ones every sheet needs.
private struct Package {
    var archive: ZipArchive
    let limits: Workbook.Limits

    struct Relationship {
        var type: String
        /// The part it points to, from the root of the package.
        var path: String
    }

    init(_ data: Data, limits: Workbook.Limits) throws(WorkbookError) {
        self.limits = limits
        do {
            archive = try ZipArchive(data, unpackLimit: limits.unpackedBytes)
        } catch {
            throw Self.workbookError(error, limit: limits.unpackedBytes)
        }
    }

    mutating func part(_ path: String) throws(WorkbookError) -> Data {
        guard let entry = archive.entry(named: path) else {
            throw .unreadable("The ZIP archive is damaged: \(path) is missing")
        }
        do {
            return try archive.contents(of: entry)
        } catch {
            throw Self.workbookError(error, limit: limits.unpackedBytes)
        }
    }

    /// Finds the workbook part through the package's relationships, and reads it.
    mutating func workbook() throws(WorkbookError) -> (path: String, reader: WorkbookReader) {
        let root = try relationships(of: "")
        let path =
            root.values.first { $0.type.hasSuffix("/officeDocument") }?.path ?? "xl/workbook.xml"
        guard archive.entry(named: path) != nil || archive.entry(named: "[Content_Types].xml") != nil else {
            throw .unreadable("The file is a ZIP archive, not an Excel workbook")
        }
        let reader = WorkbookReader()
        try reader.read(try part(path), part: path)
        return (path, reader)
    }

    /// Reads the relationships of a part, by their ids; none when the part has no relationships part.
    mutating func relationships(of path: String) throws(WorkbookError) -> [String: Relationship] {
        let folder = Self.folder(of: path)
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        let relsPath = (folder.isEmpty ? "" : folder + "/") + "_rels/" + name + ".rels"
        guard archive.entry(named: relsPath) != nil else { return [:] }
        let reader = RelationshipsReader()
        try reader.read(try part(relsPath), part: relsPath)
        var relationships: [String: Relationship] = [:]
        for relationship in reader.relationships where !relationship.isExternal {
            relationships[relationship.id] = Relationship(
                type: relationship.type,
                path: Self.resolve(relationship.target, from: folder)
            )
        }
        return relationships
    }

    /// A sheet of the workbook and the part to read for it: only a visible worksheet's is read.
    struct ListedSheet {
        var sheet: Workbook.Sheet
        var part: String?
    }

    /// Lists the sheets of the workbook with their kinds, from the type of the relationship each points to.
    static func sheets(
        of book: (path: String, reader: WorkbookReader),
        relationships: [String: Relationship]
    ) throws(WorkbookError) -> [ListedSheet] {
        var listed: [ListedSheet] = []
        for entry in book.reader.sheets {
            guard let id = entry.relationship, let relationship = relationships[id] else {
                throw .unreadable("\(book.path) names the sheet “\(entry.name)” without its part")
            }
            let kind: Workbook.Sheet.Kind =
                switch relationship.type.split(separator: "/").last {
                case "worksheet": .worksheet
                case "chartsheet": .chartsheet
                default: .other
                }
            let sheet = Workbook.Sheet(name: entry.name, kind: kind, isVisible: entry.isVisible)
            listed.append(
                ListedSheet(sheet: sheet, part: kind == .worksheet && entry.isVisible ? relationship.path : nil)
            )
        }
        return listed
    }

    mutating func sharedStrings(_ relationship: Relationship?) throws(WorkbookError) -> [String] {
        guard let path = relationship?.path, archive.entry(named: path) != nil else { return [] }
        let reader = SharedStringsReader()
        try reader.read(try part(path), part: path)
        return reader.strings
    }

    /// Reads the number format of each cell style; none without a styles part, and every cell reads as General.
    mutating func formats(_ relationship: Relationship?) throws(WorkbookError) -> [CellFormat] {
        guard let path = relationship?.path, archive.entry(named: path) != nil else { return [] }
        let reader = StylesReader()
        try reader.read(try part(path), part: path)
        var compiled: [Int: CellFormat] = [:]
        return reader.formatIDs.map { id in
            if let format = compiled[id] { return format }
            let format = CellFormat(id: id, declared: reader.declared)
            compiled[id] = format
            return format
        }
    }

    private static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// Resolves a relationship's target: from the root when it starts with `/`, else from the source's folder.
    static func resolve(_ target: String, from folder: String) -> String {
        let target = target.removingPercentEncoding ?? target
        var components = target.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for component in target.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": _ = components.popLast()
            default: components.append(String(component))
            }
        }
        return components.joined(separator: "/")
    }

    private static func workbookError(_ error: ZipError, limit: Int) -> WorkbookError {
        switch error {
        case .notArchive: .unreadable("The file is not a ZIP archive")
        case .damaged(let reason): .unreadable("The ZIP archive is damaged: \(reason)")
        case .unsupported(let reason): .unreadable("The ZIP archive is not supported: \(reason)")
        case .tooLarge: .tooLarge(reason: "It unpacks to more than \(limit / 1024 / 1024) MB")
        }
    }
}
