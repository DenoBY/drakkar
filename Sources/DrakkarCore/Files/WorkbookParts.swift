import Foundation

/// A part of a workbook package read as XML, one event at a time: the readers keep only what they need.
///
/// Element names come without their namespace prefix: some writers prefix every element (`x:row`).
class PartReader: NSObject, XMLParserDelegate {
    /// Why a reader stopped the parser; it wins over the parser's own error.
    private(set) var failure: WorkbookError?

    /// Reads `data` to the end.
    ///
    /// - Parameters:
    ///   - data: The part's XML.
    ///   - part: The part's path, for the reason of an error.
    /// - Throws: The reader's own failure, or ``WorkbookError/unreadable(_:)`` for XML that is not well-formed.
    final func read(_ data: Data, part: String) throws(WorkbookError) {
        let parser = XMLParser(data: data)
        parser.delegate = self
        let parsed = parser.parse()
        if let failure { throw failure }
        guard parsed else {
            throw .unreadable(
                "\(part) is not valid XML (line \(max(parser.lineNumber, 1)), column \(max(parser.columnNumber, 1)))"
            )
        }
    }

    /// Stops the parser with an error of the reader's.
    final func fail(_ error: WorkbookError, _ parser: XMLParser) {
        failure = error
        parser.abortParsing()
    }

    func start(_ name: String, attributes: [String: String], parser: XMLParser) {}

    func end(_ name: String, parser: XMLParser) {}

    func text(_ string: String) {}

    final func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        start(Self.localName(elementName), attributes: attributes, parser: parser)
    }

    final func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        end(Self.localName(elementName), parser: parser)
    }

    final func parser(_ parser: XMLParser, foundCharacters string: String) {
        text(string)
    }

    final func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text(String(bytes: CDATABlock, encoding: .utf8) ?? "")
    }

    private static func localName(_ name: String) -> String {
        guard let colon = name.utf8.lastIndex(of: UInt8(ascii: ":")) else { return name }
        return String(name[name.index(after: colon)...])
    }

    /// Decodes the `_xHHHH_` escapes Office writes for characters XML cannot hold, such as `_x000D_`.
    static func unescaped(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        var result = ""
        var rest = Substring(text)
        while let start = rest.firstRange(of: "_x") {
            let code = rest[start.upperBound...].prefix(5)
            guard code.count == 5, code.last == "_", let value = UInt32(code.dropLast(), radix: 16),
                let scalar = Unicode.Scalar(value)
            else {
                result += rest[..<start.upperBound]
                rest = rest[start.upperBound...]
                continue
            }
            result += rest[..<start.lowerBound]
            result.unicodeScalars.append(scalar)
            rest = rest[code.endIndex...]
        }
        return result + rest
    }
}

/// The attribute named `id` in any namespace, such as `r:id`.
func relationshipID(in attributes: [String: String]) -> String? {
    attributes.first { $0.key == "id" || $0.key.hasSuffix(":id") }?.value
}

/// `_rels/*.rels`: the parts a part points to.
final class RelationshipsReader: PartReader {
    struct Relationship {
        var id: String
        var type: String
        var target: String
        var isExternal: Bool
    }

    private(set) var relationships: [Relationship] = []

    override func start(_ name: String, attributes: [String: String], parser: XMLParser) {
        guard name == "Relationship", let id = attributes["Id"], let target = attributes["Target"] else { return }
        relationships.append(
            Relationship(
                id: id,
                type: attributes["Type"] ?? "",
                target: target,
                isExternal: attributes["TargetMode"] == "External"
            )
        )
    }
}

/// `xl/workbook.xml`: the sheets, the tab open when the book was saved, the date system.
final class WorkbookReader: PartReader {
    struct SheetEntry {
        var name: String
        var isVisible: Bool
        var relationship: String?
    }

    private(set) var sheets: [SheetEntry] = []
    /// The index of the open tab among all sheets, hidden ones and chart sheets too.
    private(set) var activeTab = 0
    private(set) var date1904 = false
    private var sawView = false
    private var inSheets = false

    override func start(_ name: String, attributes: [String: String], parser: XMLParser) {
        switch name {
        case "workbookPr":
            date1904 = ["1", "true"].contains(attributes["date1904"])
        case "workbookView" where !sawView:
            sawView = true
            activeTab = attributes["activeTab"].flatMap { Int($0) } ?? 0
        case "sheets":
            inSheets = true
        case "sheet" where inSheets:
            let state = attributes["state"] ?? "visible"
            sheets.append(
                SheetEntry(
                    name: attributes["name"] ?? "",
                    isVisible: state == "visible",
                    relationship: relationshipID(in: attributes)
                )
            )
        default:
            break
        }
    }

    override func end(_ name: String, parser: XMLParser) {
        if name == "sheets" { inSheets = false }
    }
}

/// `xl/sharedStrings.xml`: the strings cells of type `s` point to by number.
///
/// Rich text is its runs' text joined; phonetic guides (`rPh`) are left out.
final class SharedStringsReader: PartReader {
    private(set) var strings: [String] = []
    private var current = ""
    private var inText = false
    private var phonetic = 0

    override func start(_ name: String, attributes: [String: String], parser: XMLParser) {
        switch name {
        case "si": current = ""
        case "t": inText = phonetic == 0
        case "rPh": phonetic += 1
        default: break
        }
    }

    override func end(_ name: String, parser: XMLParser) {
        switch name {
        case "si": strings.append(Self.unescaped(current))
        case "t": inText = false
        case "rPh": phonetic -= 1
        default: break
        }
    }

    override func text(_ string: String) {
        if inText { current += string }
    }
}

/// `xl/styles.xml`: the number format of each cell style.
final class StylesReader: PartReader {
    /// The format codes the workbook declares, by number.
    private(set) var declared: [Int: String] = [:]
    /// The number format of each cell style, in the order cells point to them by `s`.
    private(set) var formatIDs: [Int] = []
    private var inCellStyles = false

    override func start(_ name: String, attributes: [String: String], parser: XMLParser) {
        switch name {
        case "numFmt":
            if let id = attributes["numFmtId"].flatMap({ Int($0) }), let code = attributes["formatCode"] {
                declared[id] = code
            }
        case "cellXfs":
            inCellStyles = true
        case "xf" where inCellStyles:
            formatIDs.append(attributes["numFmtId"].flatMap { Int($0) } ?? 0)
        default:
            break
        }
    }

    override func end(_ name: String, parser: XMLParser) {
        if name == "cellXfs" { inCellStyles = false }
    }
}
