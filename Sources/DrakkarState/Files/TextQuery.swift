import Foundation

/// What the find bar and Find in files look for: text and how it matches.
package struct TextQuery: Sendable, Hashable {
    package var text: String
    /// `Aa`: upper and lower case differ.
    package var matchCase: Bool
    /// `W`: only whole words.
    package var wholeWords: Bool
    /// `.*`: the text is a regular expression.
    package var isRegex: Bool

    package init(_ text: String = "", matchCase: Bool = false, wholeWords: Bool = false, isRegex: Bool = false) {
        self.text = text
        self.matchCase = matchCase
        self.wholeWords = wholeWords
        self.isRegex = isRegex
    }

    /// The query as a regular expression; `nil` for empty text or a broken expression.
    package var expression: NSRegularExpression? {
        guard !text.isEmpty else { return nil }
        let body = isRegex ? text : NSRegularExpression.escapedPattern(for: text)
        let pattern = wholeWords ? "\\b(?:\(body))\\b" : body
        return try? NSRegularExpression(pattern: pattern, options: matchCase ? [] : [.caseInsensitive])
    }

    /// True when the text is a regular expression that does not compile.
    package var isBroken: Bool {
        !text.isEmpty && expression == nil
    }

    /// UTF-16 ranges of every non-empty match in `string`.
    package func matches(in string: String) -> [NSRange] {
        guard let expression else { return [] }
        let whole = NSRange(location: 0, length: (string as NSString).length)
        return expression.matches(in: string, options: [], range: whole).map(\.range).filter { $0.length > 0 }
    }

    /// The text that replaces `match` in `string`: the template with `$1` groups for a regular
    /// expression, the plain text otherwise.
    package func replacement(for match: NSRange, in string: String, with template: String) -> String {
        guard isRegex, let expression,
            let result = expression.firstMatch(in: string, options: [], range: match), result.range == match
        else { return template }
        return expression.replacementString(for: result, in: string, offset: 0, template: template)
    }
}
