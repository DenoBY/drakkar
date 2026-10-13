import Foundation

/// Finds the definition (function, class…) that encloses a line, for the sticky header.
///
/// A language-agnostic heuristic like familiar's: a definition is a line starting with
/// a keyword such as `def`, `func` or `class`, and it encloses the lines below it that
/// are indented deeper.
package struct DiffScopes: Sendable {
    /// A line that starts a function, class or similar block.
    package struct Definition: Sendable, Hashable {
        /// Line number in the new file.
        package var line: Int
        package var text: String
        package var indent: Int
    }

    /// Definitions sorted by line.
    package let definitions: [Definition]

    // A literal pattern: a mistake in it fails the scope tests, not a user.
    // swiftlint:disable:next force_try
    private static let pattern = try! NSRegularExpression(
        pattern: #"""
            ^\s*(?:@\w+\s+)*(?:(?:export|default|public|private|protected|internal|fileprivate|package|open|
            static|class(?=\s+(?:func|var))|async|final|abstract|override|mutating|nonisolated|pub)\s+)*
            (?:def|class|func|function|fn|module|interface|type|struct|impl|trait|enum|namespace|sub|method|
            extension|protocol|actor|init|deinit)\b
            """#,
        options: [.allowCommentsAndWhitespace]
    )

    /// Collects the definitions among numbered lines of the new file.
    package init(lines: some Sequence<(number: Int, text: String)>) {
        var definitions: [Definition] = []
        for (number, text) in lines where Self.isDefinition(text) {
            definitions.append(Definition(line: number, text: text, indent: Self.indent(of: text)))
        }
        self.definitions = definitions.sorted { $0.line < $1.line }
    }

    /// Returns the definition that encloses `line`, the line itself excluded.
    ///
    /// - Parameters:
    ///   - line: A line number in the new file.
    ///   - text: Its text; blank text means any definition above encloses it.
    /// - Returns: The nearest definition above that is indented less, `nil` at the top level.
    package func enclosing(line: Int, text: String) -> Definition? {
        var low = 0
        var high = definitions.count
        while low < high {
            let middle = (low + high) / 2
            if definitions[middle].line < line {
                low = middle + 1
            } else {
                high = middle
            }
        }
        let isBlank = text.allSatisfy(\.isWhitespace)
        let indent = Self.indent(of: text)
        return definitions[..<low].last { isBlank || $0.indent < indent }
    }

    static func isDefinition(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: text.utf16.count)
        return pattern.firstMatch(in: text, options: [.anchored], range: range) != nil
    }

    /// Leading whitespace width, a tab counted as four spaces.
    static func indent(of text: String) -> Int {
        var width = 0
        for character in text {
            switch character {
            case " ": width += 1
            case "\t": width += 4
            default: return width
            }
        }
        return width
    }
}
