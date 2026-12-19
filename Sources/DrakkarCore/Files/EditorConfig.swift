import DrakkarModel
import Foundation

/// One `.editorconfig` file: whether the search upwards stops at it, and its sections in order.
package struct EditorConfigFile: Sendable {
    /// One section: a mask, `nil` when it cannot be read and so matches nothing, and its properties.
    struct Section: Sendable {
        var mask: EditorConfigMask?
        var properties: [String: String] = [:]
    }

    /// Files above this size are not read: a real one is a few lines, and a cloned repository is not to be trusted.
    package static let largestRead = EditorConfigRead.largestRead
    /// The name of the file in every folder.
    package static let fileName = EditorConfigRead.fileName

    /// `root = true` in the preamble: no file above this one counts.
    package private(set) var isRoot = false
    private(set) var sections: [Section] = []

    /// Reads a file; a line it cannot understand is skipped, as the format asks.
    package init(parsing text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let line = Self.trimmed(line)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                sections.append(Section(mask: EditorConfigMask(String(line.dropFirst().dropLast()))))
            } else if let equals = line.firstIndex(of: "=") {
                let key = Self.trimmed(line[..<equals]).lowercased()
                let value = Self.trimmed(line[line.index(after: equals)...])
                if key.isEmpty || value.isEmpty { continue }
                if sections.isEmpty {
                    if key == "root" { isRoot = value.lowercased() == "true" }
                } else {
                    sections[sections.count - 1].properties[key] = value
                }
            }
        }
    }

    /// Reads what the sections say about a file; a later section wins over an earlier one.
    ///
    /// - Parameter path: The file's path from the folder of this `.editorconfig`, separated by `/`.
    /// - Returns: The properties, with their names in lower case.
    package func properties(forPath path: String) -> [String: String] {
        var result: [String: String] = [:]
        for section in sections where section.mask?.matches(path) == true {
            result.merge(section.properties) { _, later in later }
        }
        return result
    }

    private static func trimmed(_ text: some StringProtocol) -> String {
        // A byte order mark counts as nothing, and only the first line can have one.
        text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    }
}

/// What the `.editorconfig` files say about one file; `nil` where they say nothing or `unset`.
package struct EditorConfigSettings: Sendable, Hashable {
    /// What `indent_style` asks for.
    package enum IndentStyle: String, Sendable, Hashable {
        case tab
        case space
    }

    /// What `end_of_line` asks for.
    package enum EndOfLine: String, Sendable, Hashable {
        case lf
        case crlf
        case cr
    }

    /// Widest `indent_size` taken: a larger one is a typo, and a level of indentation is typed as that many spaces.
    private static let widestIndent = 32
    /// The width of a level when the settings ask for spaces and nothing tells how many.
    private static let defaultIndent = 4

    package var indentStyle: IndentStyle?
    /// Columns of one level of indentation.
    package var indentSize: Int?
    package var endOfLine: EndOfLine?
    package var insertsFinalNewline: Bool?
    package var trimsTrailingWhitespace: Bool?
    /// The `charset` in lower case.
    package var charset: String?

    package init() {}

    /// Takes the properties of all the files, merged.
    ///
    /// Names are in lower case; a value that the format does not know, such as `unset`, says nothing.
    package init(properties: [String: String]) {
        func value(_ key: String) -> String? { properties[key]?.lowercased() }
        func flag(_ key: String) -> Bool? {
            switch value(key) {
            case "true": true
            case "false": false
            default: nil
            }
        }
        func columns(_ key: String) -> Int? {
            value(key).flatMap(Int.init).flatMap { (1...Self.widestIndent).contains($0) ? $0 : nil }
        }
        indentStyle = value("indent_style").flatMap(IndentStyle.init(rawValue:))
        indentSize = value("indent_size") == "tab" ? columns("tab_width") : columns("indent_size")
        endOfLine = value("end_of_line").flatMap(EndOfLine.init(rawValue:))
        insertsFinalNewline = flag("insert_final_newline")
        trimsTrailingWhitespace = flag("trim_trailing_whitespace")
        charset = value("charset").flatMap { $0 == "unset" ? nil : $0 }
    }

    /// Works out one level of indentation: what the settings ask for, the guess for what they leave out.
    ///
    /// - Parameter guessed: The level found in the text: a tab or some spaces.
    /// - Returns: A tab or some spaces.
    package func indentUnit(guessed: String) -> String {
        let guessedTab = guessed == "\t"
        guard (indentStyle ?? (guessedTab ? .tab : .space)) == .space else { return "\t" }
        return String(repeating: " ", count: indentSize ?? (guessedTab ? Self.defaultIndent : guessed.count))
    }

    /// True when the settings name a charset other than UTF-8, the only one the editor reads and writes.
    package var asksForOtherCharset: Bool {
        guard let charset else { return false }
        return charset != "utf-8" && charset != "utf-8-bom"
    }
}
