import Testing

@testable import DrakkarState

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

    @Test("The replacement turns the old text into the new one; the same texts need none")
    func replacement() throws {
        #expect(SharedEnds.replacement(from: "abc", to: "abc") == nil)
        let change = try #require(SharedEnds.replacement(from: "let a = 1\nb", to: "let ab = 2\nb"))
        #expect(change == SharedEnds.Replacement(range: 5..<9, text: "b = 2"))
        let emoji = try #require(SharedEnds.replacement(from: "a\u{1F600}b", to: "a\u{1F603}b"))
        #expect(emoji == SharedEnds.Replacement(range: 1..<3, text: "\u{1F603}"))
        #expect(SharedEnds.replacement(from: "", to: "x") == SharedEnds.Replacement(range: 0..<0, text: "x"))
        #expect(SharedEnds.replacement(from: "xy", to: "") == SharedEnds.Replacement(range: 0..<2, text: ""))
    }
}
