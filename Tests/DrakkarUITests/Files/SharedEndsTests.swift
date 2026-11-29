import Testing

@testable import DrakkarUI

@Suite("The ends two texts share")
struct SharedEndsTests {
    private func piece(from old: String, to new: String) -> (replaced: String, with: String) {
        let old = Array(old.utf16)
        let new = Array(new.utf16)
        let (prefix, suffix) = SharedEnds.of(old, new)
        return (
            String(decoding: old[prefix..<(old.count - suffix)], as: UTF16.self),
            String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        )
    }

    @Test("Emoji that share their first half are replaced whole, with no U+FFFD")
    func surrogatePairs() {
        #expect(piece(from: "a\u{1F600}b", to: "a\u{1F603}b") == ("\u{1F600}", "\u{1F603}"))
        #expect(piece(from: "\u{1F600}", to: "\u{1F603}") == ("\u{1F600}", "\u{1F603}"))
        #expect(piece(from: "x\u{1F600}", to: "x\u{1F603}") == ("\u{1F600}", "\u{1F603}"))
    }

    @Test("Plain text is cut down to the units that differ")
    func plainText() {
        #expect(piece(from: "let a = 1", to: "let ab = 1") == ("", "b"))
        #expect(piece(from: "abc", to: "abc") == ("", ""))
        #expect(piece(from: "a\u{1F600}b", to: "a\u{1F600}cb") == ("", "c"))
    }
}
