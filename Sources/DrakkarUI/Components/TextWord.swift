import Foundation

/// Words of text as a double-click picks them.
nonisolated enum TextWord {
    /// The word at UTF-16 `offset` in `text`, `nil` when there is none (a word is letters, digits, `_`).
    static func range(in text: [UInt16], at offset: Int) -> Range<Int>? {
        func isWord(_ unit: UInt16) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
        }
        var lower = min(offset, text.count)
        var upper = lower
        if upper < text.count, !isWord(text[upper]), lower > 0, isWord(text[lower - 1]) {
            lower -= 1
            upper -= 1
        }
        guard upper < text.count, isWord(text[upper]) else { return nil }
        while lower > 0, isWord(text[lower - 1]) { lower -= 1 }
        while upper < text.count, isWord(text[upper]) { upper += 1 }
        return lower..<upper
    }
}
