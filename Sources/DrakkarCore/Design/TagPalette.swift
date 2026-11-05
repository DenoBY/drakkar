/// The colour of a chip, picked by its text alone: the same text has the same colour on every run.
package enum TagPalette {
    /// The colours a text is picked from, in the order ``index(of:)`` counts them.
    package static let colors: [RGBA] = [
        DesignTokens.Color.tagTeal,
        DesignTokens.Color.tagViolet,
        DesignTokens.Color.tagPink,
        DesignTokens.Color.tagSand,
        DesignTokens.Color.tagMist,
    ]

    /// Returns the place in ``colors`` of the colour of `text`.
    ///
    /// It is FNV-1a over the text's UTF-8 bytes, 64 bits: `String.hashValue` changes between runs.
    ///
    /// - Parameter text: The chip's text.
    /// - Returns: An index of ``colors``.
    package static func index(of text: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(colors.count))
    }

    /// Returns the colour of a chip that says `text`.
    package static func color(of text: String) -> RGBA {
        colors[index(of: text)]
    }
}
