import Foundation

/// What a piece of code is, as far as colouring goes; plain text has no role.
///
/// The roles are exactly the `syntax-*` tokens of the design system.
package enum SyntaxRole: Sendable, Hashable, CaseIterable {
    /// Keywords, built-in types and constants (`def`, `None`, `str`).
    case keyword
    /// A function name where it is defined.
    case function
    case string
    case number
    /// `self`, `this`, `$this`.
    case selfReference
    /// A named argument in a call: `version=` in Python.
    case parameter
    /// Dunder names such as `__init__`, PHP magic methods.
    case magic
    case comment

    /// The design-system colour of the role.
    package var color: RGBA {
        switch self {
        case .keyword: DesignTokens.Color.syntaxKeyword
        case .function: DesignTokens.Color.syntaxFunction
        case .string: DesignTokens.Color.syntaxString
        case .number: DesignTokens.Color.syntaxNumber
        case .selfReference: DesignTokens.Color.syntaxSelf
        case .parameter: DesignTokens.Color.syntaxParam
        case .magic: DesignTokens.Color.syntaxMagic
        case .comment: DesignTokens.Color.syntaxComment
        }
    }
}

/// A coloured span of a text.
package struct SyntaxToken: Sendable, Hashable {
    /// UTF-16 range in the whole text, as `NSString` and `NSTextStorage` count.
    package var range: Range<Int>
    package var role: SyntaxRole

    package init(range: Range<Int>, role: SyntaxRole) {
        self.range = range
        self.role = role
    }
}

/// A one-pass lexer that colours code by the rules of a `SyntaxLanguage`.
///
/// It reads the whole text, not line by line: block comments and multi-line strings need the
/// context of earlier lines. It is linear in the text, so re-running it after an edit is cheap.
package enum SyntaxHighlighter {
    /// Texts longer than this (UTF-16 units) stay plain: they are generated or minified, not read.
    package static let maximumLength = 2_000_000

    /// Returns the coloured spans of `text` in order; plain text between them has no token.
    package static func tokens(in text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        // Counted before the copy: a text left plain is not copied at all.
        guard text.utf16.count <= maximumLength else { return [] }
        var scanner = Scanner(units: Array(text.utf16), language: language)
        scanner.run()
        return scanner.tokens
    }
}

private struct Scanner {
    let units: [UInt16]
    let language: SyntaxLanguage
    var tokens: [SyntaxToken] = []
    var index = 0
    /// One entry per open parenthesis: whether it holds a function's parameter list (a definition)
    /// rather than call arguments.
    var parentheses: [Bool] = []
    /// Paren depth at which a function name is expected after `def`, `func` or `fn`.
    var functionNameDepth: Int?
    /// The next `(` opens the parameters of a function just named.
    var nextParenIsDefinition = false
    /// Open `<` between a function keyword and the function name.
    var genericDepth = 0
    /// Last unit that was not whitespace or a comment, for named-argument detection.
    var lastSignificant: UInt16 = 0

    init(units: [UInt16], language: SyntaxLanguage) {
        self.units = units
        self.language = language
    }

    mutating func run() {
        while index < units.count {
            let unit = units[index]
            if Ascii.isSpace(unit) {
                index += 1
                continue
            }
            if scanComment() || scanString(from: index) || scanCharacterLiteral() || scanNumber() {
                continue
            }
            if Ascii.isIdentifierStart(unit) || language.identifierPrefixes.contains(unit), scanWord() {
                continue
            }
            punctuation(unit)
            index += 1
        }
    }

    // MARK: - Comments and strings

    mutating func scanComment() -> Bool {
        for (open, close) in language.blockComments where matches(open, at: index) {
            let end = blockCommentEnd(open: open, close: close)
            emit(index..<end, .comment)
            index = end
            return true
        }
        for prefix in language.lineComments where matches(prefix, at: index) {
            // In shell and YAML `#` starts a comment only after a space: `$#` and `a#b` are code.
            if prefix == [Ascii.hash], language.hashCommentNeedsSpace, index > 0, !Ascii.isSpace(units[index - 1]) {
                continue
            }
            if prefix == [Ascii.hash], language.hashBracketIsAttribute, matches([Ascii.openBracket], at: index + 1) {
                continue
            }
            var end = index
            while end < units.count, units[end] != Ascii.newline { end += 1 }
            emit(index..<end, .comment)
            index = end
            return true
        }
        return false
    }

    func blockCommentEnd(open: [UInt16], close: [UInt16]) -> Int {
        var depth = 1
        var position = index + open.count
        while position < units.count {
            if language.nestedBlockComments, matches(open, at: position) {
                depth += 1
                position += open.count
            } else if matches(close, at: position) {
                depth -= 1
                position += close.count
                if depth == 0 { return position }
            } else {
                position += 1
            }
        }
        return units.count
    }

    /// Scans a string starting at `start`; the token begins at `index`, which is earlier when a
    /// prefix such as Python's `f` or `rb` was already read.
    mutating func scanString(from start: Int) -> Bool {
        guard let rule = language.strings.first(where: { matches($0.open, at: start) }) else { return false }
        var position = start + rule.open.count
        var end = units.count
        while position < units.count {
            let unit = units[position]
            if let interpolation = rule.interpolation, matches(interpolation, at: position) {
                position = interpolationEnd(from: position + interpolation.count)
                continue
            }
            if rule.escapes, unit == Ascii.backslash {
                position += 2
                continue
            }
            if matches(rule.close, at: position) {
                end = position + rule.close.count
                break
            }
            if unit == Ascii.newline, !rule.multiline {
                end = position
                break
            }
            position += 1
        }
        end = min(end, units.count)
        emit(index..<end, .string)
        index = end
        lastSignificant = Ascii.quote
        return true
    }

    /// The position after the `)` that closes an interpolation whose code starts at `start`, skipping
    /// nested parentheses and strings; a line break ends it early, as it ends the string around it.
    func interpolationEnd(from start: Int) -> Int {
        var depth = 1
        var position = start
        var quoted = false
        while position < units.count, units[position] != Ascii.newline {
            let unit = units[position]
            if quoted {
                if unit == Ascii.backslash {
                    position += 1
                } else if unit == Ascii.quote {
                    quoted = false
                }
            } else if unit == Ascii.quote {
                quoted = true
            } else if unit == Ascii.openParen {
                depth += 1
            } else if unit == Ascii.closeParen {
                depth -= 1
                if depth == 0 { return position + 1 }
            }
            position += 1
        }
        return min(position, units.count)
    }

    /// Rust's `'a'` is a character, `'a` alone a lifetime that stays plain.
    mutating func scanCharacterLiteral() -> Bool {
        guard language.singleQuoteCharacters, units[index] == Ascii.apostrophe else { return false }
        var position = index + 1
        if position < units.count, units[position] == Ascii.backslash {
            position += 2
            while position < units.count, position - index < 12, units[position] != Ascii.apostrophe,
                units[position] != Ascii.newline
            {
                position += 1
            }
        } else if position < units.count, UTF16.isLeadSurrogate(units[position]) {
            position += 2
        } else {
            position += 1
        }
        if position < units.count, units[position] == Ascii.apostrophe {
            emit(index..<(position + 1), .string)
            index = position + 1
            return true
        }
        // A lifetime: skip the apostrophe and the name so the name is not read as a keyword.
        index += 1
        while index < units.count, Ascii.isIdentifierPart(units[index]) { index += 1 }
        return true
    }

    mutating func scanNumber() -> Bool {
        let unit = units[index]
        let startsWithDot = unit == Ascii.dot && index + 1 < units.count && Ascii.isDigit(units[index + 1])
        guard Ascii.isDigit(unit) || startsWithDot else { return false }
        if index > 0, Ascii.isIdentifierPart(units[index - 1]) || units[index - 1] == Ascii.dot { return false }
        var position = index
        let next = position + 1 < units.count ? units[position + 1] | 0x20 : 0
        if unit == Ascii.zero, next == UInt16(ascii: "x") || next == UInt16(ascii: "b") || next == UInt16(ascii: "o") {
            position = skip(from: position + 2) { Ascii.isHexDigit($0) || $0 == Ascii.underscore }
        } else {
            position = decimalEnd(from: position)
        }
        // Type suffixes: `10u32`, `1.0f`, `100L`, `1n`.
        while position < units.count, Ascii.isIdentifierPart(units[position]) { position += 1 }
        emit(index..<position, .number)
        index = position
        lastSignificant = Ascii.zero
        return true
    }

    /// End of a decimal literal: digits, a fraction and an exponent.
    func decimalEnd(from start: Int) -> Int {
        let isDigitPart = { (unit: UInt16) in Ascii.isDigit(unit) || unit == Ascii.underscore }
        var position = skip(from: start, while: isDigitPart)
        // `1..10` is a range in Swift, Rust and Kotlin: a dot counts only before a digit.
        if position + 1 < units.count, units[position] == Ascii.dot, Ascii.isDigit(units[position + 1]) {
            position = skip(from: position + 1, while: isDigitPart)
        }
        guard position < units.count, units[position] | 0x20 == UInt16(ascii: "e") else { return position }
        var exponent = position + 1
        if exponent < units.count, units[exponent] == UInt16(ascii: "+") || units[exponent] == UInt16(ascii: "-") {
            exponent += 1
        }
        guard exponent < units.count, Ascii.isDigit(units[exponent]) else { return position }
        return skip(from: exponent, while: Ascii.isDigit)
    }

    func skip(from start: Int, while predicate: (UInt16) -> Bool) -> Int {
        var position = start
        while position < units.count, predicate(units[position]) { position += 1 }
        return position
    }

    // MARK: - Words

    mutating func scanWord() -> Bool {
        let start = index
        var end = index + 1
        while end < units.count, Ascii.isIdentifierPart(units[end]) { end += 1 }
        // A lone `$` or `@` is an operator, not a word.
        if end == start + 1, language.identifierPrefixes.contains(units[start]) { return false }
        let word = String(decoding: units[start..<end], as: UTF16.self)
        if language.stringPrefixes.contains(word.lowercased()), scanString(from: end) {
            return true
        }
        index = end
        let role = classify(word, start: start, end: end)
        if let role { emit(start..<end, role) }
        lastSignificant = Ascii.letter
        return true
    }

    mutating func classify(_ word: String, start: Int, end: Int) -> SyntaxRole? {
        let next = nextSignificant(after: end)
        if let depth = functionNameDepth, depth == parentheses.count, genericDepth == 0 {
            // `fun String.foo()` in Kotlin, `def self.foo` in Ruby: the name comes after the dot.
            if next != Ascii.dot {
                functionNameDepth = nil
                if !language.keywords.contains(word) {
                    nextParenIsDefinition = true
                    return isMagic(word) ? .magic : .function
                }
            }
        }
        if language.selfWords.contains(word) { return .selfReference }
        if isMagic(word) { return .magic }
        let keyword = language.caseInsensitiveKeywords ? word.lowercased() : word
        if language.keywords.contains(keyword) {
            if language.functionKeywords.contains(keyword) {
                functionNameDepth = parentheses.count
                genericDepth = 0
            }
            return .keyword
        }
        if let first = word.utf16.first, language.attributePrefixes.contains(first) { return .keyword }
        if language.namedArguments, parentheses.last == false, isNamedArgument(next: next, end: end) {
            return .parameter
        }
        return nil
    }

    func isMagic(_ word: String) -> Bool {
        switch language.magic {
        case .none: false
        case .dunder: word.count > 4 && word.hasPrefix("__") && word.hasSuffix("__")
        case .doubleUnderscorePrefix: word.count > 2 && word.hasPrefix("__")
        }
    }

    /// `name=value` right after `(` or `,` of a call; `==` is a comparison, not an argument.
    func isNamedArgument(next: UInt16, end: Int) -> Bool {
        guard next == Ascii.equals, lastSignificant == Ascii.openParen || lastSignificant == Ascii.comma else {
            return false
        }
        var position = end
        while position < units.count, Ascii.isSpace(units[position]) { position += 1 }
        return position + 1 >= units.count || units[position + 1] != Ascii.equals
    }

    func nextSignificant(after position: Int) -> UInt16 {
        var position = position
        while position < units.count, Ascii.isSpace(units[position]), units[position] != Ascii.newline {
            position += 1
        }
        return position < units.count ? units[position] : 0
    }

    // MARK: - Punctuation

    mutating func punctuation(_ unit: UInt16) {
        let expectingName = functionNameDepth == parentheses.count
        switch unit {
        case Ascii.openParen:
            // Go puts the receiver before the name: `func (s *Server) Start()`.
            let isReceiver = expectingName && genericDepth == 0 && language.receiverBeforeFunctionName
            if expectingName, !isReceiver, genericDepth == 0 { functionNameDepth = nil }
            parentheses.append(nextParenIsDefinition || isReceiver)
            nextParenIsDefinition = false
        case Ascii.closeParen:
            _ = parentheses.popLast()
        case Ascii.less where expectingName:
            genericDepth += 1
        case Ascii.greater where expectingName:
            genericDepth = max(0, genericDepth - 1)
        default:
            // Generic parameters and pointers may sit between `fn` and the name or the name and
            // `(`: `fun <T> name(`, `fn parse<T: Clone>(`, `function* gen(`.
            if !Ascii.keepsPendingName.contains(unit) {
                if expectingName { functionNameDepth = nil }
                nextParenIsDefinition = false
            }
        }
        lastSignificant = unit
    }

    // MARK: - Helpers

    func matches(_ pattern: [UInt16], at position: Int) -> Bool {
        guard !pattern.isEmpty, position + pattern.count <= units.count else { return false }
        for offset in pattern.indices where units[position + offset] != pattern[offset] {
            return false
        }
        return true
    }

    mutating func emit(_ range: Range<Int>, _ role: SyntaxRole) {
        guard !range.isEmpty else { return }
        tokens.append(SyntaxToken(range: range, role: role))
    }
}

private enum Ascii {
    static let newline = UInt16(ascii: "\n")
    static let backslash = UInt16(ascii: "\\")
    static let quote = UInt16(ascii: "\"")
    static let apostrophe = UInt16(ascii: "'")
    static let dot = UInt16(ascii: ".")
    static let comma = UInt16(ascii: ",")
    static let equals = UInt16(ascii: "=")
    static let openParen = UInt16(ascii: "(")
    static let closeParen = UInt16(ascii: ")")
    static let openBracket = UInt16(ascii: "[")
    static let less = UInt16(ascii: "<")
    static let greater = UInt16(ascii: ">")
    static let underscore = UInt16(ascii: "_")
    static let zero = UInt16(ascii: "0")
    static let letter = UInt16(ascii: "a")
    static let hash = UInt16(ascii: "#")
    static let keepsPendingName: Set<UInt16> = [
        less, greater, comma, dot, UInt16(ascii: "*"), UInt16(ascii: "&"), UInt16(ascii: ":"),
    ]

    static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0C || unit == 0x0B
    }

    static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }

    static func isHexDigit(_ unit: UInt16) -> Bool {
        isDigit(unit) || (unit | 0x20 >= 0x61 && unit | 0x20 <= 0x66)
    }

    /// Letters, `_`, and anything outside ASCII, so identifiers in other scripts stay one word.
    static func isIdentifierStart(_ unit: UInt16) -> Bool {
        (unit | 0x20 >= 0x61 && unit | 0x20 <= 0x7A) || unit == underscore || unit >= 0x80
    }

    static func isIdentifierPart(_ unit: UInt16) -> Bool {
        isIdentifierStart(unit) || isDigit(unit)
    }
}

extension UInt16 {
    /// The UTF-16 code unit of an ASCII character, like `UInt8(ascii:)`.
    init(ascii scalar: Unicode.Scalar) {
        self = UInt16(truncatingIfNeeded: scalar.value)
    }
}
