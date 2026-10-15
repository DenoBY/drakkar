import Foundation

/// Where the signature hint of a call belongs: the argument list opened by one `(`.
///
/// The hint stays while the caret is inside that list and closes once it leaves: past the
/// matching `)`, before the `(`, or past the end of the statement in code that never closed the
/// call. Quoted strings are skipped, so a `)` or `;` inside `'…'` does not end the list.
/// Offsets are UTF-16, as `NSString` counts.
package enum SignatureScope {
    /// The longest stretch of text scanned; a caret further from the `(` counts as outside.
    package static let scanLimit = 20_000

    /// The `(` of the innermost argument list still open at `caret`, looking from the start of
    /// the caret's line; `nil` when the line has none.
    package static func openParen(at caret: Int, in text: NSString) -> Int? {
        guard caret >= 0, caret <= text.length else { return nil }
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let scanner = Scanner(text: text)
        var open: [Int] = []
        var offset = lineStart
        while offset < caret {
            switch scanner.step(at: &offset, end: caret) {
            case .open(let at): open.append(at)
            case .close: _ = open.popLast()
            case .statementEnd, .blockClose, .other: break
            }
        }
        return open.last
    }

    /// Whether `caret` is still inside the argument list opened at `paren`.
    package static func contains(caret: Int, paren: Int, in text: NSString) -> Bool {
        guard paren >= 0, paren < caret, caret <= text.length, caret - paren <= scanLimit,
            text.character(at: paren) == Scanner.openParen
        else { return false }
        let scanner = Scanner(text: text)
        var nesting = Nesting()
        var offset = paren + 1
        while offset < caret {
            guard nesting.take(scanner.step(at: &offset, end: caret)) else { return false }
        }
        return true
    }
}

/// How deep the scan is inside the argument list it started in.
private struct Nesting {
    private var parens = 1
    private var braces = 0

    /// Takes the next token; false once it ends the argument list.
    mutating func take(_ token: Scanner.Token) -> Bool {
        switch token {
        case .open:
            parens += 1
        case .close:
            parens -= 1
        case .statementEnd:
            // A closure in the arguments has its own statements; outside one, `;` ends the call.
            return braces > 0
        case .blockClose:
            braces -= 1
        case .other(let character):
            if character == Scanner.openBrace { braces += 1 }
        }
        return parens > 0 && braces >= 0
    }
}

/// Walks code one token at a time, stepping over quoted strings whole.
private struct Scanner {
    enum Token {
        case open(Int)
        case close
        case statementEnd
        case blockClose
        case other(unichar)
    }

    static let openParen = unichar(UInt8(ascii: "("))
    static let closeParen = unichar(UInt8(ascii: ")"))
    static let openBrace = unichar(UInt8(ascii: "{"))
    static let closeBrace = unichar(UInt8(ascii: "}"))
    static let semicolon = unichar(UInt8(ascii: ";"))
    static let backslash = unichar(UInt8(ascii: "\\"))
    static let newline = unichar(UInt8(ascii: "\n"))
    static let backtick = unichar(UInt8(ascii: "`"))
    static let quotes = Set("'\"`".utf16)

    let text: NSString

    /// Reads the token at `offset` and moves past it; a string ends at its closing quote, at
    /// `end`, or at the end of its line when it is not a template string.
    func step(at offset: inout Int, end: Int) -> Token {
        let character = text.character(at: offset)
        let start = offset
        offset += 1
        if Self.quotes.contains(character) {
            let multiline = character == Self.backtick
            while offset < end {
                let next = text.character(at: offset)
                if next == Self.backslash {
                    offset += 2
                    continue
                }
                if next == Self.newline, !multiline { break }
                offset += 1
                if next == character { break }
            }
            offset = min(offset, end)
            return .other(character)
        }
        switch character {
        case Self.openParen: return .open(start)
        case Self.closeParen: return .close
        case Self.semicolon: return .statementEnd
        case Self.closeBrace: return .blockClose
        default: return .other(character)
        }
    }
}
