import Foundation

/// How well a typed word matches a candidate.
package struct FuzzyMatch: Sendable, Hashable {
    /// Match quality class; a lower tier always ranks above a higher one.
    package enum Tier: Int, Sendable, Hashable, Comparable {
        /// The candidate is the query, case included.
        case exact
        /// The candidate starts with the query, ignoring case.
        case prefix
        /// Every query fragment starts a word of the candidate: `gFN` in `getFileName`.
        case camelHump
        /// The query is a subsequence whose first letter starts a word.
        case fuzzy

        package static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    package var tier: Tier
    /// Higher is better; compares matches within a tier.
    package var score: Int
    /// UTF-16 offsets of the matched characters in the candidate, for bold rendering.
    package var positions: [Int]
}

/// Matches a typed word against completion candidates.
///
/// Scoring is fzf v1 (junegunn/fzf, `src/algo/algo.go`): a greedy match window and bonuses for
/// word starts. On top of it is VS Code's `matchOnWordStartOnly`: the first query letter must
/// start a word of the candidate, otherwise `ab` would rank `grab` above `aBc`.
package enum FuzzyMatcher {
    static let scoreMatch = 16
    static let gapStart = -3
    static let gapExtension = -1
    static let bonusBoundary = 8
    static let bonusCamel = 7
    static let bonusConsecutive = 4
    /// Word starts tried for the first letter: beyond the first few the cost grows, not the quality.
    static let maximumStarts = 3
    private static let separators: Set<Unicode.Scalar> = ["_", "-", ".", ":", "/", "\\", "$", " "]

    /// Matches `query` against `candidate`; `nil` when it does not match.
    package static func match(_ query: String, _ candidate: String) -> FuzzyMatch? {
        if query.isEmpty {
            return FuzzyMatch(tier: .fuzzy, score: 0, positions: [])
        }
        guard containsSubsequence(query, in: candidate) else { return nil }
        let typed = Array(query.unicodeScalars)
        let text = Array(candidate.unicodeScalars)
        let typedLower = typed.map(lowercase)
        let textLower = text.map(lowercase)
        guard typedLower.count <= textLower.count, isSubsequence(typedLower, of: textLower) else { return nil }

        if textLower.starts(with: typedLower) {
            // Exact is case-sensitive: `Use` must not rank the keyword `use` above the class `User`.
            let tier: FuzzyMatch.Tier = typed == text ? .exact : .prefix
            let scored = score(typed, typedLower, text, start: 0, end: typed.count - 1)
            return FuzzyMatch(tier: tier, score: scored.score, positions: utf16Offsets(scored.positions, in: text))
        }
        var best: (score: Int, positions: [Int])?
        for start in wordStarts(text, first: typedLower[0]) {
            guard let end = windowEnd(typedLower, textLower, start: start) else { continue }
            let tightened = tighten(typedLower, textLower, start: start, end: end)
            let scored = score(typed, typedLower, text, start: tightened, end: end)
            if best == nil || scored.score > best?.score ?? .min {
                best = scored
            }
        }
        guard let best else { return nil }
        let tier: FuzzyMatch.Tier = isCamelHump(best.positions, in: text) ? .camelHump : .fuzzy
        return FuzzyMatch(tier: tier, score: best.score, positions: utf16Offsets(best.positions, in: text))
    }

    /// Whether the letters of `query` appear in `candidate` in order, ignoring case.
    ///
    /// Every match needs it; it allocates nothing, so a long list rejects most candidates
    /// before ``match(_:_:)`` builds its arrays.
    package static func containsSubsequence(_ query: String, in candidate: String) -> Bool {
        var text = candidate.unicodeScalars.makeIterator()
        for scalar in query.unicodeScalars {
            let wanted = lowercase(scalar)
            var found = false
            while !found, let next = text.next() {
                found = lowercase(next) == wanted
            }
            if !found { return false }
        }
        return true
    }

    // MARK: - Scoring

    private enum CharacterClass { case lower, upper, digit, other }

    private static func characterClass(_ scalar: Unicode.Scalar) -> CharacterClass {
        if scalar.properties.isLowercase { return .lower }
        if scalar.properties.isUppercase { return .upper }
        if scalar.properties.numericType == .decimal { return .digit }
        return .other
    }

    private static func bonus(previous: CharacterClass, current: CharacterClass) -> Int {
        if current == .other || previous == .other { return bonusBoundary }
        if (previous == .lower && current == .upper) || (previous != .digit && current == .digit) {
            return bonusCamel
        }
        return 0
    }

    private static func lowercase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.isASCII {
            return ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32) ?? scalar : scalar
        }
        let mapped = scalar.properties.lowercaseMapping.unicodeScalars
        return mapped.count == 1 ? mapped.first ?? scalar : scalar
    }

    private static func isSubsequence(_ query: [Unicode.Scalar], of text: [Unicode.Scalar]) -> Bool {
        var index = 0
        for scalar in text where index < query.count && scalar == query[index] {
            index += 1
        }
        return index == query.count
    }

    private static func isBoundary(_ text: [Unicode.Scalar], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = text[index - 1]
        let current = text[index]
        return separators.contains(previous) || separators.contains(current)
            || (previous.properties.isLowercase && current.properties.isUppercase)
            || (characterClass(previous) != .digit && characterClass(current) == .digit)
    }

    /// Word starts in the candidate holding the first query letter.
    private static func wordStarts(_ text: [Unicode.Scalar], first: Unicode.Scalar) -> [Int] {
        var starts: [Int] = []
        for index in text.indices where isBoundary(text, at: index) && lowercase(text[index]) == first {
            starts.append(index)
            if starts.count == maximumStarts { break }
        }
        return starts
    }

    private static func windowEnd(_ query: [Unicode.Scalar], _ text: [Unicode.Scalar], start: Int) -> Int? {
        var position = start
        for scalar in query.dropFirst() {
            guard let found = text[(position + 1)...].firstIndex(of: scalar) else { return nil }
            position = found
        }
        return position
    }

    /// The rightmost window start that still fits the whole query (fzf v1's backward pass),
    /// never left of the word start, or the first letter would slide off it.
    private static func tighten(_ query: [Unicode.Scalar], _ text: [Unicode.Scalar], start: Int, end: Int) -> Int {
        var queryIndex = query.count - 1
        for index in stride(from: end, through: start, by: -1) where text[index] == query[queryIndex] {
            queryIndex -= 1
            if queryIndex < 0 { return index }
        }
        return start
    }

    private static func score(
        _ query: [Unicode.Scalar],
        _ queryLower: [Unicode.Scalar],
        _ text: [Unicode.Scalar],
        start: Int,
        end: Int
    ) -> (score: Int, positions: [Int]) {
        var total = 0
        var consecutive = 0
        var firstBonus = 0
        var inGap = false
        var queryIndex = 0
        var positions: [Int] = []
        var previous = start > 0 ? characterClass(text[start - 1]) : .other
        for index in start...end {
            let scalar = text[index]
            let current = characterClass(scalar)
            if queryIndex < query.count, lowercase(scalar) == queryLower[queryIndex] {
                var gained = bonus(previous: previous, current: current)
                if consecutive == 0 {
                    firstBonus = gained
                } else {
                    if gained >= bonusBoundary, gained > firstBonus { firstBonus = gained }
                    gained = max(gained, firstBonus, bonusConsecutive)
                }
                total += scoreMatch + (queryIndex == 0 ? gained * 2 : gained)
                // Case only breaks ties between otherwise equal matches.
                if scalar == query[queryIndex] { total += 1 }
                positions.append(index)
                consecutive += 1
                inGap = false
                queryIndex += 1
            } else {
                total += inGap ? gapExtension : gapStart
                inGap = true
                consecutive = 0
                firstBonus = 0
            }
            previous = current
        }
        return (total, positions)
    }

    /// Whether every matched run begins at a word start.
    private static func isCamelHump(_ positions: [Int], in text: [Unicode.Scalar]) -> Bool {
        for (offset, index) in positions.enumerated() {
            let continuesRun = offset > 0 && positions[offset - 1] == index - 1
            if !continuesRun, !isBoundary(text, at: index) { return false }
        }
        return true
    }

    private static func utf16Offsets(_ positions: [Int], in text: [Unicode.Scalar]) -> [Int] {
        guard !text.allSatisfy(\.isASCII) else { return positions }
        var offsets: [Int] = []
        var units = 0
        var next = 0
        for (index, scalar) in text.enumerated() {
            if next < positions.count, positions[next] == index {
                offsets.append(units)
                next += 1
            }
            units += scalar.utf16.count
        }
        return offsets
    }
}
