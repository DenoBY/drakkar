import DrakkarModel
import Foundation

/// A position in a document as LSP counts it: zero-based line and a character offset in the
/// server's position encoding (UTF-16 code units unless negotiated otherwise).
package struct LSPPosition: Sendable, Hashable, Codable, Comparable {
    package var line: Int
    package var character: Int

    package init(line: Int, character: Int) {
        self.line = line
        self.character = character
    }

    package static func < (lhs: LSPPosition, rhs: LSPPosition) -> Bool {
        (lhs.line, lhs.character) < (rhs.line, rhs.character)
    }
}

/// A range between two positions, end exclusive.
package struct LSPRange: Sendable, Hashable, Codable {
    package var start: LSPPosition
    package var end: LSPPosition

    package init(start: LSPPosition, end: LSPPosition) {
        self.start = start
        self.end = end
    }

    /// Whether the range starts and ends on the same line.
    package var isSingleLine: Bool { start.line == end.line }
}

/// A document URI: `file://` plus a percent-encoded absolute path.
package struct DocumentURI: Sendable, Hashable, Codable, CustomStringConvertible {
    package var rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Makes the URI of a file or folder without touching the file system.
    ///
    /// Folders get no trailing slash, the way VS Code sends `rootUri`.
    package init(path: String) {
        rawValue = URL(filePath: path, directoryHint: .notDirectory).absoluteString
    }

    package init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The file path, or `nil` for schemes other than `file` (`jdt://`, `untitled:`).
    package var path: String? {
        guard let url = URL(string: rawValue), url.isFileURL else { return nil }
        return url.path(percentEncoded: false)
    }

    package var description: String { rawValue }
}

/// A place in a document, as returned by `textDocument/definition`.
package struct LSPLocation: Sendable, Hashable, Codable {
    package var uri: DocumentURI
    package var range: LSPRange

    package init(uri: DocumentURI, range: LSPRange) {
        self.uri = uri
        self.range = range
    }
}

/// A replacement of a range with text.
package struct LSPTextEdit: Sendable, Hashable, Codable {
    package var range: LSPRange
    package var newText: String

    package init(range: LSPRange, newText: String) {
        self.range = range
        self.newText = newText
    }
}

/// A command the server attaches to a completion item.
package struct LSPCommand: Sendable, Hashable, Codable {
    package var title: String
    package var command: String
    package var arguments: [JSONValue]?

    /// The VS Code command that asks the editor to show signature help.
    package static let triggerParameterHints = "editor.action.triggerParameterHints"
    /// The VS Code command that asks the editor to show completion again.
    package static let triggerSuggest = "editor.action.triggerSuggest"
}

/// Text in plain text or Markdown, flattened from `string | MarkupContent`.
package struct LSPMarkup: Sendable, Hashable, Codable {
    /// The format of `value`.
    package enum Kind: String, Sendable, Codable {
        case plaintext, markdown
    }

    package var kind: Kind
    package var value: String

    package init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self.init(kind: .plaintext, value: text)
            return
        }
        let object = try container.decode([String: JSONValue].self)
        let kind = object["kind"]?.stringValue.flatMap(Kind.init(rawValue:)) ?? .plaintext
        self.init(kind: kind, value: object["value"]?.stringValue ?? "")
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(["kind": kind.rawValue, "value": value])
    }
}

/// How positions count characters, negotiated in `initialize`.
package enum PositionEncoding: String, Sendable, Hashable, Codable {
    case utf8 = "utf-8"
    case utf16 = "utf-16"
    case utf32 = "utf-32"
}

extension [String] {
    /// The UTF-16 offset each line starts at in the text these lines were split from by `\n`.
    var utf16LineStarts: [Int] {
        var starts: [Int] = []
        var offset = 0
        for line in self {
            starts.append(offset)
            offset += line.utf16.count + 1
        }
        return starts
    }
}
