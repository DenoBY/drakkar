import Foundation

/// An LSP snippet expanded into plain text plus the places the caret visits after insertion.
///
/// Grammar from LSP 3.17 "Snippet Syntax": `$1`, `${2:name}`, `${3|a,b|}`, `$VAR`, `${VAR:default}`.
/// The editor runs the tab-stop session; this type only parses.
package struct Snippet: Sendable, Hashable {
    /// A placeholder: where the caret goes and what it selects.
    package struct TabStop: Sendable, Hashable {
        /// Tab-stop number; `0` is the final caret position.
        package var index: Int
        /// UTF-16 range in `text`.
        package var range: Range<Int>
    }

    package var text: String
    /// Tab stops in visiting order: by number, `$0` last.
    ///
    /// A repeated number keeps only its first place.
    package var stops: [TabStop]

    /// Expands `source`; a broken snippet becomes its text with escapes removed and no tab stops.
    ///
    /// - Parameters:
    ///   - source: The snippet text from the server.
    ///   - variables: Values for `$NAME` variables; unknown ones stay as typed, since an
    ///     unescaped `$this` in PHP is far more common than a snippet variable.
    package init(parsing source: String, variables: [String: String] = [:]) {
        var parser = Parser(source: Array(source.unicodeScalars), variables: variables)
        do {
            try parser.parse(until: nil)
            text = String(String.UnicodeScalarView(parser.output))
            stops = parser.stops.values.sorted { ($0.index == 0 ? 1 : 0, $0.index) < ($1.index == 0 ? 1 : 0, $1.index) }
        } catch {
            text = Self.unescaped(source)
            stops = []
        }
    }

    package init(text: String, stops: [TabStop]) {
        self.text = text
        self.stops = stops
    }

    private static func unescaped(_ source: String) -> String {
        var out = String.UnicodeScalarView()
        var iterator = source.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            if scalar == "\\" {
                guard let next = iterator.next() else {
                    out.append(scalar)
                    break
                }
                if !"$}\\".unicodeScalars.contains(next) { out.append(scalar) }
                out.append(next)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }
}

private struct SnippetSyntaxError: Error {}

private struct Parser {
    let source: [Unicode.Scalar]
    let variables: [String: String]
    var position = 0
    var output: [Unicode.Scalar] = []
    /// Length of `output` in UTF-16 units, so tab stops come out in editor offsets.
    var outputUnits = 0
    var stops: [Int: Snippet.TabStop] = [:]

    init(source: [Unicode.Scalar], variables: [String: String]) {
        self.source = source
        self.variables = variables
    }

    mutating func emit(_ scalars: some Sequence<Unicode.Scalar>) {
        for scalar in scalars {
            output.append(scalar)
            outputUnits += scalar.utf16.count
        }
    }

    func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        source.indices.contains(position + offset) ? source[position + offset] : nil
    }

    /// Parses up to one of `terminators` (not consumed) or the end.
    mutating func parse(until terminators: Set<Unicode.Scalar>?) throws(SnippetSyntaxError) {
        while let scalar = peek() {
            if let terminators, terminators.contains(scalar) { return }
            if scalar == "\\", let next = peek(1), "$}\\".unicodeScalars.contains(next) {
                emit([next])
                position += 2
            } else if scalar == "$" {
                try dollar()
            } else {
                emit([scalar])
                position += 1
            }
        }
        if terminators != nil { throw SnippetSyntaxError() }
    }

    mutating func dollar() throws(SnippetSyntaxError) {
        position += 1
        if let number = integer() {
            addStop(number, outputUnits..<outputUnits)
            return
        }
        if let name = variableName() {
            emit((variables[name] ?? "$" + name).unicodeScalars)
            return
        }
        if peek() == "{" {
            position += 1
            try braced()
            return
        }
        emit(["$"])
    }

    mutating func braced() throws(SnippetSyntaxError) {
        if let number = integer() {
            try tabStop(number)
        } else {
            try variable()
        }
    }

    /// Parses the rest of `${1}`, `${1:default}` or `${1|a,b|}`.
    mutating func tabStop(_ number: Int) throws(SnippetSyntaxError) {
        let start = outputUnits
        switch peek() {
        case "}":
            position += 1
        case ":":
            position += 1
            try parse(until: ["}"])
            position += 1
        case "|":
            position += 1
            emit(try choice().unicodeScalars)
        default:
            throw SnippetSyntaxError()
        }
        addStop(number, start..<outputUnits)
    }

    /// Parses the rest of `${NAME}`, `${NAME:default}` or `${NAME/regex/format/}`.
    mutating func variable() throws(SnippetSyntaxError) {
        guard let name = variableName() else { throw SnippetSyntaxError() }
        let value = variables[name]
        switch peek() {
        case "}":
            position += 1
            emit((value ?? "").unicodeScalars)
        case ":":
            position += 1
            let mark = (output.count, outputUnits)
            try parse(until: ["}"])
            position += 1
            if let value, !value.isEmpty {
                output.removeSubrange(mark.0...)
                outputUnits = mark.1
                emit(value.unicodeScalars)
            }
        case "/":
            // A regex transform needs the variable's value, which is almost never known: skip it.
            position = try closingBrace() + 1
            emit((value ?? "").unicodeScalars)
        default:
            throw SnippetSyntaxError()
        }
    }

    /// Index of the `}` that closes the current `${…`, skipping nested `${…}` in transform formats.
    func closingBrace() throws(SnippetSyntaxError) -> Int {
        var index = position
        var depth = 1
        while index < source.count {
            if source[index] == "\\" {
                index += 2
                continue
            }
            if source[index] == "$", index + 1 < source.count, source[index + 1] == "{" {
                depth += 1
                index += 2
                continue
            }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        throw SnippetSyntaxError()
    }

    /// Parses `a,b|}` after `${n|` and returns the first option, which is what gets inserted.
    mutating func choice() throws(SnippetSyntaxError) -> String {
        var options: [String] = []
        var current = String.UnicodeScalarView()
        while let scalar = peek() {
            if scalar == "\\", let next = peek(1), "$}\\,|".unicodeScalars.contains(next) {
                current.append(next)
                position += 2
            } else if scalar == "," {
                options.append(String(current))
                current = String.UnicodeScalarView()
                position += 1
            } else if scalar == "|", peek(1) == "}" {
                options.append(String(current))
                position += 2
                return options[0]
            } else {
                current.append(scalar)
                position += 1
            }
        }
        throw SnippetSyntaxError()
    }

    mutating func integer() -> Int? {
        var digits = ""
        while let scalar = peek(), ("0"..."9").contains(scalar) {
            digits.unicodeScalars.append(scalar)
            position += 1
        }
        return Int(digits)
    }

    mutating func variableName() -> String? {
        guard let first = peek(), Self.isNameStart(first) else { return nil }
        var name = ""
        while let scalar = peek(), Self.isNameStart(scalar) || ("0"..."9").contains(scalar) {
            name.unicodeScalars.append(scalar)
            position += 1
        }
        return name
    }

    static func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    /// Mirrors (the same number again) keep only the first place: editing one is not repeated in the others.
    mutating func addStop(_ index: Int, _ range: Range<Int>) {
        if stops[index] == nil {
            stops[index] = Snippet.TabStop(index: index, range: range)
        }
    }
}
