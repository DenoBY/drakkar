import Foundation

/// A completion item that passed the filter, with how it matched.
package struct RankedCompletion: Sendable, Hashable {
    /// Index of the item in the list given to the ranker.
    package var index: Int
    package var item: CompletionItem
    package var match: FuzzyMatch
    /// The typed text the item was matched with.
    package var query: String
}

/// Filters and orders completion items by how well they match the typed word.
///
/// Order with a typed word: match tier (exact, prefix, camel hump, fuzzy), then whether the first
/// letter's case matches, then names already in scope above auto-imports, recently accepted
/// items, match score, names that appear in the open file, and finally the server's `sortText`.
package struct CompletionRanker: Sendable {
    /// Identifiers of the open file: a name already used here is likelier than a stranger.
    package var fileWords: Set<String>
    /// Label to a counter that grows with every accepted item: recent picks rank higher.
    package var recentPicks: [String: Int]
    /// How many items the list keeps.
    package var limit: Int

    package init(fileWords: Set<String> = [], recentPicks: [String: Int] = [:], limit: Int = 200) {
        self.fileWords = fileWords
        self.recentPicks = recentPicks
        self.limit = limit
    }

    /// Filters and orders items for one typed word shared by all of them.
    package func rank(_ items: [CompletionItem], query: String) -> [RankedCompletion] {
        rank(items) { _ in query }
    }

    /// Filters and orders items whose typed word differs per item.
    ///
    /// Servers start the replaced range in different places (intelephense includes `$`,
    /// typescript the dot), so the text matched against each item starts where its edit does.
    ///
    /// - Parameters:
    ///   - items: The server's items in its order.
    ///   - query: The typed text for the item at an index.
    /// - Returns: Matching items, best first, at most `limit`.
    package func rank(_ items: [CompletionItem], query: (Int) -> String) -> [RankedCompletion] {
        var found: [RankedCompletion] = []
        for (index, item) in items.enumerated() {
            let typed = query(index)
            guard let match = FuzzyMatcher.match(typed, item.filterText) else { continue }
            found.append(RankedCompletion(index: index, item: item, match: match, query: typed))
        }
        let typedAnything = found.contains { !$0.query.isEmpty }
        let sorted = found.sorted(by: typedAnything ? isRankedBefore : isRankedBeforeWithoutQuery)
        return Array(sorted.prefix(limit))
    }

    /// Records an accepted item so it ranks higher next time.
    package mutating func recordPick(_ label: String) {
        recentPicks[label] = (recentPicks.values.max() ?? 0) + 1
    }

    private func isRankedBefore(_ lhs: RankedCompletion, _ rhs: RankedCompletion) -> Bool {
        let left = scores(lhs)
        let right = scores(rhs)
        if left != right { return left.lexicographicallyPrecedes(right) }
        if lhs.item.sortText != rhs.item.sortText { return lhs.item.sortText < rhs.item.sortText }
        return (lhs.item.label.utf16.count, lhs.index) < (rhs.item.label.utf16.count, rhs.index)
    }

    /// Integer ranking keys, smaller first.
    ///
    /// Auto-imports are recognised by their additional edits: without that pyright put
    /// `_ReturnT_co` from typing above a constant of the current module.
    private func scores(_ ranked: RankedCompletion) -> [Int] {
        let item = ranked.item
        return [
            ranked.match.tier.rawValue,
            Self.firstLetterCaseMatches(ranked.query, item.filterText, ranked.match) ? 0 : 1,
            item.additionalTextEdits.isEmpty ? 0 : 1,
            -(recentPicks[item.label] ?? 0),
            -(ranked.match.score / 8),
            fileWords.contains(item.label) ? 0 : 1,
        ]
    }

    private func isRankedBeforeWithoutQuery(_ lhs: RankedCompletion, _ rhs: RankedCompletion) -> Bool {
        let left = emptyQueryScores(lhs)
        let right = emptyQueryScores(rhs)
        if left != right { return left.lexicographicallyPrecedes(right) }
        if lhs.item.sortText != rhs.item.sortText { return lhs.item.sortText < rhs.item.sortText }
        return (lhs.item.label, lhs.index) < (rhs.item.label, rhs.index)
    }

    private func emptyQueryScores(_ ranked: RankedCompletion) -> [Int] {
        let item = ranked.item
        return [
            item.isPreselected ? 0 : 1,
            item.additionalTextEdits.isEmpty ? 0 : 1,
            -(recentPicks[item.label] ?? 0),
        ]
    }

    /// Whether the first letter of the query has the case of the candidate letter it matched:
    /// `Use` means the class `User`, not `use_soap_error_handler`. `$` and `_` are not letters.
    static func firstLetterCaseMatches(_ query: String, _ candidate: String, _ match: FuzzyMatch) -> Bool {
        let typed = Array(query.unicodeScalars)
        guard let letter = typed.firstIndex(where: \.properties.isAlphabetic), letter < match.positions.count,
            match.positions[letter] < candidate.utf16.count
        else { return true }
        let index = candidate.utf16.index(candidate.utf16.startIndex, offsetBy: match.positions[letter])
        return candidate.unicodeScalars[index] == typed[letter]
    }
}

/// Identifiers of the open file, the fallback list while no server answers.
package enum BufferWords {
    /// Returns identifiers of at least `minimumLength` characters, closest to `caretLine` first.
    ///
    /// Identifiers are ASCII `[A-Za-z_$][A-Za-z0-9_$]*`, shared by the languages Drakkar edits;
    /// `$` covers PHP and JavaScript.
    package static func collect(lines: [String], caretLine: Int, minimumLength: Int = 3) -> [String] {
        var distance: [String: Int] = [:]
        for (index, line) in lines.enumerated() {
            let gap = abs(index - caretLine)
            for word in identifiers(in: line) where word.count >= minimumLength {
                if let known = distance[word], known <= gap { continue }
                distance[word] = gap
            }
        }
        return distance.keys.sorted { (distance[$0] ?? 0, $0) < (distance[$1] ?? 0, $1) }
    }

    private static func identifiers(in line: String) -> [String] {
        var words: [String] = []
        var start: String.Index?
        for index in line.utf8.indices {
            let byte = line.utf8[index]
            let isLetter = byte == UInt8(ascii: "_") || byte == UInt8(ascii: "$") || (0x61...0x7A).contains(byte | 0x20)
            let isDigit = (0x30...0x39).contains(byte)
            if isLetter || (isDigit && start != nil) {
                if start == nil { start = index }
            } else if let wordStart = start {
                // ASCII bytes are character boundaries, so the UTF-8 indices slice the string safely.
                words.append(String(line[wordStart..<index]))
                start = nil
            }
        }
        if let wordStart = start { words.append(String(line[wordStart...])) }
        return words
    }

    /// UTF-16 column where the identifier ending at `caret` starts.
    package static func wordStart(in line: String, caret: Int) -> Int {
        let units = Array(line.utf16.prefix(caret))
        var start = units.count
        while start > 0, isWordUnit(units[start - 1]) { start -= 1 }
        return start
    }

    static func isWordUnit(_ unit: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        return scalar == "_" || scalar == "$" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
}
