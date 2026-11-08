#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Highlights the changed words inside a removed line and the added line paired with it.
package enum WordDiff {
    /// Below this similarity the lines are different code and highlighting words in them is noise.
    static let minimumSimilarity = 0.3
    /// Lines in a block are paired by position, so a pair can be unrelated code that still passes
    /// `minimumSimilarity` on shared spaces and commas; highlighting more than this share of
    /// a line marks nothing useful, so it is dropped.
    static let maximumCoverage = 0.6
    /// Matching is quadratic in tokens; minified lines longer than this are left without highlights.
    package static let maximumLineLength = 4_000

    /// Splits a text into the words, runs of whitespace and single punctuation marks it is matched by.
    ///
    /// - Parameter text: The text; a line feed is whitespace and joins the run around it.
    /// - Returns: The tokens in order; joined, they give `text` back.
    package static func words(_ text: String) -> [String] {
        tokens(text).map { String($0.text) }
    }

    /// Returns the changed parts of a pair of lines in UTF-16 offsets.
    ///
    /// Lines are split into words, runs of whitespace and single punctuation marks, and
    /// matched as token sequences.
    ///
    /// - Parameters:
    ///   - old: The removed line.
    ///   - new: The added line.
    /// - Returns: Merged ranges for each side; both are empty when the highlight of either side is not
    ///   worth showing, so a pair is never marked on one side only.
    package static func changedRanges(old: String, new: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        guard old.utf16.count <= maximumLineLength, new.utf16.count <= maximumLineLength else {
            return ([], [])
        }
        let oldTokens = tokens(old)
        let newTokens = tokens(new)
        let matcher = SequenceMatcher(oldTokens.map(\.text), newTokens.map(\.text))
        let similarity = matcher.ratio()
        var oldRanges: [Range<Int>] = []
        var newRanges: [Range<Int>] = []
        for opcode in matcher.opcodes() where opcode.tag != .equal {
            if !opcode.aRange.isEmpty {
                append(span(oldTokens, opcode.aRange), to: &oldRanges)
            }
            if !opcode.bRange.isEmpty {
                append(span(newTokens, opcode.bRange), to: &newRanges)
            }
        }
        guard worthShowing(oldRanges, in: old, similarity: similarity),
            worthShowing(newRanges, in: new, similarity: similarity)
        else { return ([], []) }
        return (oldRanges, newRanges)
    }

    /// Returns the changed parts of each line of an edited block, its lines paired by position.
    ///
    /// - Parameters:
    ///   - old: The block's lines before the edit.
    ///   - new: The block's lines after it.
    /// - Returns: Ranges per line of each side, as `changedRanges(old:new:)` gives them for a pair;
    ///   lines left without a pair on the longer side have none.
    package static func changedRanges(old: [String], new: [String]) -> (old: [[Range<Int>]], new: [[Range<Int>]]) {
        var oldRanges = [[Range<Int>]](repeating: [], count: old.count)
        var newRanges = [[Range<Int>]](repeating: [], count: new.count)
        for offset in 0..<min(old.count, new.count) {
            (oldRanges[offset], newRanges[offset]) = changedRanges(old: old[offset], new: new[offset])
        }
        return (oldRanges, newRanges)
    }

    /// Fills `changedRanges` for each removed line followed by an added line in the hunk.
    ///
    /// A run of removed lines followed by a run of added lines is one edited block;
    /// its lines are paired by position, extra lines on either side stay unhighlighted.
    package static func apply(to hunk: inout Hunk) {
        var index = 0
        let lines = hunk.lines
        while index < lines.count {
            guard lines[index].kind == .removed else {
                index += 1
                continue
            }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            let ranges = changedRanges(
                old: lines[removedStart..<addedStart].map(\.text),
                new: lines[addedStart..<index].map(\.text)
            )
            for (offset, old) in ranges.old.enumerated() {
                hunk.lines[removedStart + offset].changedRanges = old
            }
            for (offset, new) in ranges.new.enumerated() {
                hunk.lines[addedStart + offset].changedRanges = new
            }
        }
    }

    private struct Token {
        var text: Substring
        var offset: Int
        var length: Int
    }

    private enum TokenClass {
        case word
        case space
        case mark
    }

    /// Splits like familiar's `\w+|\s+|[^\w\s]`, with offsets in UTF-16 units.
    private static func tokens(_ line: String) -> [Token] {
        var result: [Token] = []
        var start = line.startIndex
        var startOffset = 0
        var offset = 0
        var currentClass: TokenClass?
        for index in line.indices {
            let character = line[index]
            let characterClass: TokenClass =
                if character.isLetter || character.isNumber || character == "_" {
                    .word
                } else if character.isWhitespace {
                    .space
                } else {
                    .mark
                }
            if let currentClass, currentClass != characterClass || characterClass == .mark {
                result.append(Token(text: line[start..<index], offset: startOffset, length: offset - startOffset))
                start = index
                startOffset = offset
            }
            currentClass = characterClass
            offset += character.utf16.count
        }
        if currentClass != nil {
            result.append(Token(text: line[start...], offset: startOffset, length: offset - startOffset))
        }
        return result
    }

    private static func span(_ tokens: [Token], _ range: Range<Int>) -> Range<Int> {
        let first = tokens[range.lowerBound]
        let last = tokens[range.upperBound - 1]
        return first.offset..<(last.offset + last.length)
    }

    private static func append(_ range: Range<Int>, to ranges: inout [Range<Int>]) {
        if let last = ranges.last, last.upperBound == range.lowerBound {
            ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
        } else {
            ranges.append(range)
        }
    }

    private static func worthShowing(_ ranges: [Range<Int>], in line: String, similarity: Double) -> Bool {
        // Measured against the code without indentation: deep indentation would otherwise let
        // a line with nearly all of its code marked pass the coverage limit.
        let codeLength = line.trimming(.whitespacesAndNewlines).utf16.count
        guard codeLength > 0, similarity >= minimumSimilarity else { return false }
        let marked = ranges.reduce(0) { $0 + $1.count }
        return Double(marked) <= maximumCoverage * Double(codeLength)
    }
}
