import DrakkarModel
import Foundation

/// How the Files viewer shows a file as a picture, found by the file's extension.
package enum PictureKind: Sendable, Hashable {
    /// PNG, JPEG, GIF, WebP, BMP, TIFF, HEIC, ICO and ICNS: shown, never edited.
    case raster
    /// SVG: text in the editor, and its picture in Split and Preview.
    case svg
    /// PDF: its pages, never edited.
    case pdf

    /// Bytes the viewer reads at most: a larger image or PDF is only measured.
    package static let largestRead = 50 * 1024 * 1024

    /// Finds the kind of a file by its extension, case ignored.
    ///
    /// - Parameter path: A file name or a path; only the last component counts.
    /// - Returns: The kind, or `nil` for a file the viewer does not show.
    package static func of(_ path: String) -> PictureKind? {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix(".") || name.dropFirst().contains(".") else { return nil }
        return byExtension[(name as NSString).pathExtension.lowercased()]
    }

    /// True for the kinds read as bytes and only viewed: raster images and PDF; an SVG is text.
    package var isViewOnly: Bool {
        self != .svg
    }

    private static let byExtension: [String: PictureKind] = {
        var kinds: [String: PictureKind] = ["svg": .svg, "pdf": .pdf]
        for raster in ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic", "ico", "icns"] {
            kinds[raster] = .raster
        }
        return kinds
    }()
}

/// Why the Files viewer shows words in place of a picture.
package enum UnviewablePicture: Error, Sendable, Hashable {
    /// The bytes do not decode as an image.
    case notImage
    /// The bytes do not open as a PDF.
    case notPDF
    /// The PDF opens only with a password.
    case locked
    /// The SVG has broken XML, draws nothing or has no size; the detail says where or why.
    case notSVG(detail: String?)

    /// Says why an SVG that parses has nothing to show: it has no size.
    package static let noSize = "it has no width, height or viewBox"

    /// Returns the sentence shown in place of the picture: `broken.png can't be shown as an image`.
    ///
    /// - Parameter name: The file name.
    /// - Returns: The sentence, without a final period.
    package func sentence(name: String) -> String {
        switch self {
        case .notImage: "\(name) can't be shown as an image"
        case .notPDF: "\(name) can't be shown as a PDF"
        case .locked: "\(name) is locked with a password"
        case .notSVG: "\(name) is not valid SVG"
        }
    }

    /// The line under the sentence, such as the place and reason of broken XML; `nil` when there is none.
    package var detail: String? {
        if case .notSVG(let detail) = self { return detail }
        return nil
    }
}

/// Where and why the XML of an SVG is broken.
package struct SVGSyntaxError: Sendable, Hashable {
    /// One-based line of the place the parser stopped.
    package var line: Int
    /// One-based column of that place, in bytes, as the parser counts it.
    package var column: Int
    package var reason: String

    /// The place and the reason: `Line 5, column 7: <circle> is not closed before </svg>`.
    package var description: String {
        "Line \(line), column \(column): \(reason)"
    }

    /// Finds where the XML of an SVG breaks.
    ///
    /// The parser names no reason of its own, only a code that is the same for every break, so the
    /// reason is told from what was open where it stopped: an element not closed, content after the
    /// root, or else XML that is not well-formed.
    ///
    /// - Parameter data: The bytes of the SVG.
    /// - Returns: The place and reason, or `nil` when the XML is well-formed.
    package static func find(in data: Data) -> SVGSyntaxError? {
        guard data.contains(where: { !isSpace($0) }) else {
            return SVGSyntaxError(line: 1, column: 1, reason: "the file is empty")
        }
        let parser = XMLParser(data: data)
        let elements = OpenElements()
        parser.delegate = elements
        guard !parser.parse() else { return nil }
        let place = Place(line: max(parser.lineNumber, 1), column: max(parser.columnNumber, 1))
        return SVGSyntaxError(line: place.line, column: place.column, reason: reason(in: data, at: place, elements))
    }

    private static func reason(in data: Data, at place: Place, _ elements: OpenElements) -> String {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let wellFormed = "the XML is not well-formed"
        guard lines.indices.contains(place.line - 1) else { return wellFormed }
        let text = Data(lines[place.line - 1])
        guard let innermost = elements.stack.last else {
            return elements.sawRoot ? "content after the root element" : wellFormed
        }
        // An end tag the parser met but did not take: it closes another element than the open one.
        if let closing = lastEndTag(in: text.prefix(place.column - 1), line: place.line),
            elements.lastEnd.map({ closing.place >= $0 }) ?? true
        {
            return closing.name == innermost ? wellFormed : "<\(innermost)> is not closed before </\(closing.name)>"
        }
        let after =
            text.dropFirst(place.column - 1) + lines.dropFirst(place.line).joined(separator: [UInt8(ascii: "\n")])
        return after.allSatisfy(isSpace) ? "<\(innermost)> is not closed" : wellFormed
    }

    /// The name and place of the last `</name` in the start of a line.
    private static func lastEndTag(in bytes: Data, line: Int) -> (name: String, place: Place)? {
        guard let start = bytes.lastRange(of: Data("</".utf8)) else { return nil }
        let name = bytes[start.upperBound...].prefix { !isSpace($0) && $0 != UInt8(ascii: ">") }
        guard !name.isEmpty, let text = String(data: Data(name), encoding: .utf8) else { return nil }
        return (text, Place(line: line, column: start.lowerBound - bytes.startIndex + 1))
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r")
            || byte == UInt8(ascii: "\t")
    }
}

/// A place in a text as the parser counts it: one-based line, one-based column in bytes.
private struct Place: Comparable {
    var line: Int
    var column: Int

    static func < (lhs: Place, rhs: Place) -> Bool {
        (lhs.line, lhs.column) < (rhs.line, rhs.column)
    }
}

/// The elements open while the parser reads, innermost last.
private final class OpenElements: NSObject, XMLParserDelegate {
    var stack: [String] = []
    var sawRoot = false
    /// Where the parser stood after the last end tag it took.
    var lastEnd: Place?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        stack.append(elementName)
        sawRoot = true
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
        lastEnd = Place(line: parser.lineNumber, column: parser.columnNumber)
    }
}

extension UnreadableText {
    /// Names a file's type for the status bar: its extension in capitals.
    ///
    /// - Parameter path: A file name or a path.
    /// - Returns: `PNG`, `ZIP`; `nil` without an extension.
    package static func typeName(of path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, !(name.hasPrefix(".") && !name.dropFirst().contains(".")) else { return nil }
        return ext.uppercased()
    }
}
