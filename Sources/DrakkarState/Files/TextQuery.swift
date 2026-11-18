import Foundation

/// What the find bar and Find in files look for: text and how it matches.
package nonisolated struct TextQuery: Sendable, Hashable {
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

    /// What a search with a time limit found.
    package enum Outcome: Sendable, Hashable {
        case found([NSRange])
        /// The text is a regular expression that does not compile.
        case broken
        /// The expression ran past the limit, as `(a+)+$` does on a long line; also what a search whose
        /// task was cancelled ends with.
        case tooSlow
    }

    /// Time a find in one text may take before it gives up.
    package static let timeLimit = Duration.seconds(1)

    /// UTF-16 ranges of every non-empty match in `string`; empty when it runs past `limit`.
    package func matches(in string: String, within limit: Duration = Self.timeLimit) -> [NSRange] {
        if case .found(let ranges) = search(in: string, until: .now + limit) { return ranges }
        return []
    }

    /// Finds every non-empty match in `string`, giving up at `deadline` or when its task is cancelled.
    ///
    /// The expression reports progress inside a long match too, so a catastrophic pattern
    /// stops on time instead of hanging the caller, and a search the next keystroke replaced
    /// does not run on to its limit.
    package func search(in string: String, until deadline: ContinuousClock.Instant) -> Outcome {
        guard !text.isEmpty else { return .found([]) }
        guard let expression else { return .broken }
        return Self.search(in: string, with: expression, watchingProgress: true, until: deadline)
    }

    /// Finds every non-empty match of an expression made once for many texts, as ``search(in:until:)`` does.
    ///
    /// - Parameters:
    ///   - string: The text.
    ///   - expression: The query's expression.
    ///   - watchingProgress: Checks the deadline and the cancel inside a match as well as after each. Plain text in
    ///     lines of a few megabytes at most matches in one quick pass without: there, on a minified line, the checks
    ///     took ten times longer than the matching.
    ///   - deadline: When the search gives up.
    /// - Returns: The matches, or ``Outcome/tooSlow`` past the deadline or once the task is cancelled.
    package static func search(
        in string: String,
        with expression: NSRegularExpression,
        watchingProgress: Bool,
        until deadline: ContinuousClock.Instant
    ) -> Outcome {
        var ranges: [NSRange] = []
        var timedOut = false
        let whole = NSRange(location: 0, length: (string as NSString).length)
        let options: NSRegularExpression.MatchingOptions = watchingProgress ? [.reportProgress] : []
        expression.enumerateMatches(in: string, options: options, range: whole) { match, _, stop in
            if Task.isCancelled || ContinuousClock.now > deadline {
                timedOut = true
                stop.pointee = true
                return
            }
            if let match, match.range.length > 0 { ranges.append(match.range) }
        }
        return timedOut ? .tooSlow : .found(ranges)
    }

    /// Finds the matches off the main actor, within `limit` from the start of the work.
    @concurrent
    package func search(in string: String, within limit: Duration = Self.timeLimit) async -> Outcome {
        search(in: string, until: .now + limit)
    }

    /// The text that replaces `match` in `string`: the template with `$1` groups for a regular
    /// expression, the plain text otherwise.
    package func replacement(for match: NSRange, in string: String, with template: String) -> String {
        // The text around the match stays visible, so lookbehind, lookahead, `\b` and `^` see what
        // the search saw.
        let options: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]
        guard isRegex, let expression,
            let result = expression.firstMatch(in: string, options: options, range: match), result.range == match
        else { return template }
        return expression.replacementString(for: result, in: string, offset: 0, template: template)
    }
}
