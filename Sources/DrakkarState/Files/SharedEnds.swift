/// What two texts share at their start and at their end, so only the middle is replaced.
package enum SharedEnds {
    /// The middle of one text and what takes its place to make another.
    package struct Replacement: Sendable, Hashable {
        /// UTF-16 offsets of the old text's middle.
        package var range: Range<Int>
        /// The new text's middle.
        package var text: String
    }

    /// Counts the UTF-16 units `old` and `new` share at their start and at their end, never splitting a surrogate
    /// pair: half an emoji would go into the text as U+FFFD.
    package static func of(_ old: [UInt16], _ new: [UInt16]) -> (prefix: Int, suffix: Int) {
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(new[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0, UTF16.isTrailSurrogate(new[new.count - suffix]) { suffix -= 1 }
        return (prefix, suffix)
    }

    /// What of `old` to replace, and with what, to make it `new`; `nil` when they are the same.
    package static func replacement(from old: String, to new: String) -> Replacement? {
        let old = Array(old.utf16)
        let new = Array(new.utf16)
        let (prefix, suffix) = of(old, new)
        guard prefix + suffix < max(old.count, new.count) else { return nil }
        return Replacement(
            range: prefix..<(old.count - suffix),
            text: String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        )
    }
}
